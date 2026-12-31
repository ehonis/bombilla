import EditorCore
import EditorKit
import Foundation

/// One signed-in account, as everyone may see it. Its tokens are in the Keychain.
public struct Account: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case connected
        /// The platform ended the sign-in: connect again.
        case expired
        /// A permission it needs to post was not given: connect again and allow it.
        case missingPermission
    }

    public var id: String
    public var platform: Platform
    /// The platform's own id for the account.
    public var remote: String
    public var name: String
    /// The @name, where the platform tells it.
    public var handle: String?
    public var state = State.connected
    /// Why it cannot post, and what to do.
    public var problem: String?
    public var connected: Date

    public var label: String { handle.map { "\(name) (\($0))" } ?? name }
}

/// The accounts and which developer apps are set up, without a single secret:
/// `accounts.json` in the settings folder.
public final class AccountBook: @unchecked Sendable {
    struct File: Codable {
        var accounts: [Account] = []
        /// Platforms whose developer app's key is in the Keychain, with its public half.
        var apps: [String: String] = [:]

        init() {}
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            accounts = try c.decodeIfPresent([Account].self, forKey: .accounts) ?? []
            apps = try c.decodeIfPresent([String: String].self, forKey: .apps) ?? [:]
        }
    }

    let url: URL
    private let lock = NSLock()

    public init(directory: URL) { url = directory.appendingPathComponent("accounts.json") }

    private func read() throws -> File {
        guard FileManager.default.fileExists(atPath: url.path) else { return File() }
        do { return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)) } catch {
            throw EditorError(.io, "the list of accounts cannot be read: \(url.path) is damaged. Move it away and connect again")
        }
    }

    public func accounts() throws -> [Account] { try lock.withLock { try read().accounts } }
    public func account(_ id: String) throws -> Account? { try accounts().first { $0.id == id } }

    /// The public half of the platform's developer app key; nil when there is none yet.
    public func app(_ p: Platform) throws -> String? { try lock.withLock { try read().apps[p.rawValue] } }

    func change(_ edit: (inout File) -> Void) throws {
        try lock.withLock {
            var f = try read()
            edit(&f)
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .prettyPrinted]
            try e.encode(f).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    func update(_ id: String, _ edit: (inout Account) -> Void) throws {
        try change { f in if let i = f.accounts.firstIndex(where: { $0.id == id }) { edit(&f.accounts[i]) } }
    }
}

/// How one platform signs in. The parts they share are in `Accounts`.
protocol SignIn: Sendable {
    func page(_ app: AppKeys, redirect: String, state: String, verifier: String) -> URL
    /// Trades the code for tokens; says which permissions were given, if the platform tells.
    func exchange(_ code: String, _ app: AppKeys, redirect: String, verifier: String, _ web: any Transport) async throws -> (Tokens, granted: Set<String>?)
    /// Who that is. Instagram: one for each linked account.
    func who(_ t: Tokens, _ web: any Transport) async throws -> [(remote: String, name: String, handle: String?, tokens: Tokens)]
    func refresh(_ t: Tokens, _ app: AppKeys, _ web: any Transport) async throws -> Tokens
    func revoke(_ t: Tokens, _ app: AppKeys?, _ web: any Transport) async throws
}

extension Platform {
    var signIn: any SignIn {
        switch self {
        case .youtube: YouTubeSignIn()
        case .instagram: InstagramSignIn()
        case .tiktok: TikTokSignIn()
        }
    }
}

/// Signing in, keeping it alive and signing out. Only the app makes one: it is
/// the only thing that reads the Keychain, and no tool has it.
public actor Accounts {
    public nonisolated let book: AccountBook
    nonisolated let secrets: any SecretStore
    nonisolated let web: any Transport
    private var refreshing: [String: Task<Tokens, Error>] = [:]

    init(book: AccountBook, secrets: any SecretStore, web: any Transport) {
        (self.book, self.secrets, self.web) = (book, secrets, web)
    }

    public init(book: AccountBook, secrets: any SecretStore) { self.init(book: book, secrets: secrets, web: Network()) }

    private static func key(_ p: Platform) -> String { "app.\(p.rawValue)" }
    private static func key(_ account: String) -> String { "account.\(account)" }

    // MARK: the developer app

    public func setApp(_ p: Platform, id: String, secret: String) throws {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines), secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !secret.isEmpty else { throw PostProblem(.refused, "Fill in both: \(p.keyNames.id) and \(p.keyNames.secret)") }
        try secrets.set(Self.key(p), AppKeys(id: id, secret: secret))
        try book.change { $0.apps[p.rawValue] = id }
    }

    public func forgetApp(_ p: Platform) throws {
        try secrets.remove(Self.key(p))
        try book.change { $0.apps[p.rawValue] = nil }
    }

    func app(_ p: Platform) throws -> AppKeys {
        guard let k = try secrets.value(Self.key(p), AppKeys.self) else { throw PostProblem(.signIn, "\(p.name) is not set up: put in the \(p.keyNames.id) and \(p.keyNames.secret) of your developer app under Accounts") }
        return k
    }

    // MARK: signing in and out

    /// Opens the platform's own page in the browser and waits for the answer.
    /// Signing in to an account that is there already renews it.
    @discardableResult
    public func connect(_ p: Platform, timeout: Double = 300, open: @Sendable (URL) async -> Void) async throws -> [Account] {
        let app = try app(p), state = Nonce.make(), verifier = Nonce.make()
        let browser = try Loopback(state: state)
        let redirect = p.redirect(port: try await browser.start())
        defer { browser.stop() }
        await open(p.signIn.page(app, redirect: redirect, state: state, verifier: verifier))
        let answer = try await browser.answer(timeout: timeout)
        guard let code = answer["code"], !code.isEmpty else {
            let why = answer["error_description"] ?? answer["error_message"] ?? answer["error"] ?? ""
            if ["access_denied", "user_cancelled_authorize"].contains(answer["error"]) { throw PostProblem(.cancelled, "You did not allow it on \(p.name)'s page, so nothing changed") }
            throw PostProblem(.refused, "\(p.name) did not sign you in" + (why.isEmpty ? "" : ": \(why)"))
        }
        let (tokens, granted) = try await p.signIn.exchange(code, app, redirect: redirect, verifier: verifier, web)
        return try await add(p, tokens, granted: granted)
    }

    private func add(_ p: Platform, _ tokens: Tokens, granted: Set<String>?) async throws -> [Account] {
        let missing = granted.map { g in p.scopes.filter { !g.contains($0) } } ?? []
        // Without the permission to see who it is there is nobody to list.
        let people: [(remote: String, name: String, handle: String?, tokens: Tokens)]
        do { people = try await p.signIn.who(tokens, web) } catch let e as PostProblem where !missing.isEmpty && e.kind != .network {
            throw PostProblem(.permission, "\(p.name) signed you in without all permissions. Connect again and leave every box ticked. Missing: \(Self.short(missing))")
        }
        var out: [Account] = []
        for who in people {
            let old = try book.accounts().first { $0.platform == p && $0.remote == who.remote }
            var a = Account(id: old?.id ?? "\(p.rawValue)_\(Nonce.make().prefix(8))", platform: p, remote: who.remote, name: who.name, handle: who.handle, connected: Date())
            if !missing.isEmpty { (a.state, a.problem) = (.missingPermission, "Connect again and leave every box ticked. Missing: \(Self.short(missing))") }
            try secrets.set(Self.key(a.id), who.tokens)
            try book.change { f in
                if let i = f.accounts.firstIndex(where: { $0.id == a.id }) { f.accounts[i] = a } else { f.accounts.append(a) }
            }
            out.append(a)
        }
        return out
    }

    private static func short(_ scopes: [String]) -> String { scopes.map { $0.split(separator: "/").last.map(String.init) ?? $0 }.joined(separator: ", ") }

    /// Takes the sign-in off this Mac, and ends it at the platform when that answers.
    /// Returns what is left for the person to do there, if it did not.
    @discardableResult
    public func signOut(_ id: String) async throws -> String? {
        guard let a = try book.account(id) else { return nil }
        let tokens = try secrets.value(Self.key(id), Tokens.self)
        try secrets.remove(Self.key(id))
        try book.change { $0.accounts.removeAll { $0.id == id } }
        // One Facebook login serves every linked Instagram account.
        if a.platform == .instagram, try book.accounts().contains(where: { $0.platform == .instagram }) { return nil }
        guard let tokens else { return nil }
        do { try await a.platform.signIn.revoke(tokens, try? app(a.platform), web); return nil } catch {
            return "Signed out here. \(a.platform.name) did not answer, so Bombilla may still be listed among the apps in your \(a.platform.name) settings"
        }
    }

    // MARK: tokens

    /// Tokens good for the next few minutes. Several uploads at once share one
    /// renewal, since TikTok's renewal ends the token it was made with.
    func tokens(_ id: String) async throws -> Tokens {
        guard let a = try book.account(id), let t = try secrets.value(Self.key(id), Tokens.self) else { throw PostProblem(.signIn, "this account is signed out: connect it under Accounts") }
        if a.state == .missingPermission { throw PostProblem(.permission, a.problem ?? "a permission is missing") }
        guard let e = t.expires, e.timeIntervalSinceNow < 300 else { return t }
        if let r = refreshing[id] { return try await r.value }
        let task = Task { [secrets, web] in
            let app = try app(a.platform)
            let new = try await a.platform.signIn.refresh(t, app, web)
            // Kept only while the account is still there: it may have been signed out meanwhile.
            guard try book.account(id) != nil else { throw PostProblem(.signIn, "this account was signed out") }
            try secrets.set(Self.key(id), new)
            return new
        }
        refreshing[id] = task
        defer { refreshing[id] = nil }
        do { return try await task.value } catch let e as PostProblem {
            if e.kind == .signIn { try? ended(id, e.message) }
            throw e
        }
    }

    /// The platform refused the sign-in: say so wherever the account is shown.
    func ended(_ id: String, _ why: String) throws {
        try book.update(id) { ($0.state, $0.problem) = (.expired, why) }
    }

    /// Asks each platform who is signed in, so the list tells the truth: names
    /// are renewed, ended sign-ins are marked. An unreachable platform changes nothing.
    public func check() async {
        for a in (try? book.accounts()) ?? [] where a.state != .missingPermission {
            do {
                let t = try await tokens(a.id)
                let people = try await a.platform.signIn.who(t, web)
                let me = people.first { $0.remote == a.remote }
                try book.update(a.id) {
                    if let me { ($0.name, $0.handle) = (me.name, me.handle) }
                    ($0.state, $0.problem) = (.connected, nil)
                }
            } catch let e as PostProblem where e.kind == .signIn {
                try? ended(a.id, e.message)
            } catch {}
        }
    }
}
