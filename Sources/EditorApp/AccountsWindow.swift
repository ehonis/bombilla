import EditorKit
import Posting
import SwiftUI

/// What Share › Accounts shows and does.
@MainActor @Observable
final class AccountsModel {
    let accounts: Accounts
    /// Shows a page in the person's browser.
    @ObservationIgnored let browse: @Sendable (URL) async -> Bool

    private(set) var list: [Account] = []
    /// What agents may do with each account, as the Keychain has it.
    private(set) var rules: [String: AgentRule] = [:]
    /// Platforms whose developer app is set up, with its public id.
    private(set) var apps: [Platform: String] = [:]
    private(set) var signingIn: Platform?
    private(set) var said: [Platform: ShareProblem] = [:]
    private(set) var trouble: ShareProblem?
    private(set) var waitingSince = Date()
    /// Signed in to on this visit, one of each platform, for the way back to what they were for.
    private(set) var connected: [Platform: Account] = [:]
    /// The draft this page was opened from.
    private(set) var visitor: String?
    /// A sign-in that is answered after the page was left is for none of the next ones.
    @ObservationIgnored private var visits = 0
    func visit(from draft: String?) { (connected, visitor, visits) = ([:], draft, visits + 1) }
    private var task: Task<Void, Never>?

    init(_ accounts: Accounts, browse: @escaping @Sendable (URL) async -> Bool) {
        (self.accounts, self.browse) = (accounts, browse)
        reload()
    }

    func reload() {
        do {
            list = try accounts.book.accounts()
            rules = try Dictionary(uniqueKeysWithValues: list.map { ($0.id, try accounts.agentRule($0.id)) })
            apps = Dictionary(uniqueKeysWithValues: try Platform.allCases.compactMap { p in try accounts.book.app(p).map { (p, $0) } })
            trouble = nil
        } catch { trouble = ShareProblem("Can’t read your accounts. Check access to the settings folder and reopen Accounts.", error) }
    }

    /// Asks the platforms whether every sign-in still holds.
    func check() {
        reload()
        guard !list.isEmpty else { return }
        Task { await accounts.check(); reload() }
    }

    func connect(_ p: Platform) {
        task?.cancel()
        (signingIn, said[p], waitingSince) = (p, nil, Date())
        let visit = visits
        task = Task {
            do {
                let new = try await accounts.connect(p, open: browse).first
                if visit == visits { connected[p] = new }
                NSApp.activate()
            } catch is CancellationError {
            } catch let problem as PostProblem where problem.kind == .cancelled && problem.message == "You did not allow it on \(p.name)'s page, so nothing changed" {
                // The person declined in the browser.
            } catch {
                if !Task.isCancelled { said[p] = ShareProblem("Couldn’t connect to \(p.name).", error) }
            }
            // Cancelled at the last moment, the account may be there all the same.
            reload()
            if !Task.isCancelled { signingIn = nil }
        }
    }

    func cancel() {
        task?.cancel()
        (task, signingIn) = (nil, nil)
    }

    func save(_ p: Platform, id: String, secret: String) async -> Bool {
        do {
            try await accounts.setApp(p, id: id, secret: secret)
            said[p] = nil
            check()
            return true
        } catch { said[p] = ShareProblem("Couldn’t save the app. Check both fields and try again.", error); return false }
    }

    func forget(_ p: Platform) async {
        do { try await accounts.forgetApp(p); said[p] = nil } catch { said[p] = ShareProblem("Couldn’t remove the app. Sign out of its accounts first.", error) }
        reload()
    }

    /// The person's choice, and only here: no tool changes it.
    func letAgents(_ a: Account, _ rule: AgentRule) {
        rules[a.id] = rule
        if rule.posts != .never { Notices.ask() }
        Task {
            do { try await accounts.setAgentRule(a.id, rule) } catch { said[a.platform] = ShareProblem("Couldn’t save this permission. Check your Keychain and try again.", error) }
            reload()
        }
    }

    /// Whether agents may post a draft once the person has seen it.
    func letsAgents(_ p: Post) -> Bool { !p.parts.isEmpty && p.parts.allSatisfy { p in rules[p.account ?? ""].map { $0.posts != .never && $0.reaches(p) } == true } }

    /// Whether they may post it without that, when told to.
    func letsUnseen(_ p: Post) -> Bool { p.parts.allSatisfy { rules[$0.account ?? ""]?.posts == .whenAsked } }

    func signOut(_ a: Account) {
        if signingIn == a.platform { cancel() }
        if connected[a.platform]?.id == a.id { connected[a.platform] = nil }
        list.removeAll { $0.id == a.id }
        Task {
            do {
                said[a.platform] = try await accounts.signOut(a.id).map {
                    ShareProblem("Signed out here. Check access on \(a.platform.name).", $0)
                }
            } catch { said[a.platform] = ShareProblem("Couldn’t sign out. Reopen Accounts and try again.", error) }
            reload()
        }
    }
}

/// Bombilla › Accounts: where the person signs in, and sees whether each
/// account can still post.
struct AccountsView: View {
    var model: AccountsModel
    var posting: PostModel
    let showPost: () -> Void

    private var needed: Part? {
        model.visitor == nil || model.visitor != posting.draft?.id ? nil : posting.draft?.parts.first { posting.account($0)?.state != .connected }
    }

    /// The draft to go back to, while it is one.
    private var draft: String? { model.visitor.flatMap { id in posting.posts.contains { $0.id == id && $0.isDraft } ? id : nil } }

    private func goOn(with new: [Account]) {
        if let draft {
            posting.open(draft)
            if posting.draft?.id == draft { new.forEach(posting.take) }
        } else { posting.new() }
        showPost()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Set up a free developer app once for each platform, then connect your account. By default, agents can prepare drafts. Only you can send them.")
                    .quiet().fixedSize(horizontal: false, vertical: true)
                if let t = model.trouble { ShareFailure(problem: t) }
                let new = Platform.allCases.compactMap { model.connected[$0] }
                if !new.isEmpty {
                    HStack(spacing: 10) {
                        Text("\(new.map(\.name).formatted(.list(type: .and))) \(new.count == 1 ? "is" : "are") connected.")
                        Button(draft == nil ? "Start a draft" : "Back to draft") { goOn(with: new) }.soft(.main)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(Platform.allCases) { p in
                        if p != Platform.allCases.first { Color(Theme.line).frame(height: 1) }
                        PlatformCard(model: model, platform: p, needed: needed?.platform == p ? needed : nil)
                    }
                }
                .background(Color(Theme.pane), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
                Text("Sign-ins stay in this Mac’s Keychain. Only you can change what agents may post.").quiet(11)
            }
            .padding(16)
        }
        .background(Color(Theme.ground))
        .font(.system(size: 12))
        .foregroundStyle(Color(Theme.text))
    }
}

private struct PlatformCard: View {
    var model: AccountsModel
    let platform: Platform
    let needed: Part?
    @State private var settingUp = false

    private var offer: String {
        switch platform {
        case .youtube: "Videos and Shorts, now or scheduled"
        case .instagram: "Reels, public as soon as they’re posted"
        case .tiktok: "Drafts to finish and post on your phone"
        }
    }

    private var accounts: [Account] { model.list.filter { $0.platform == platform } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(platform.name).font(.system(size: 15, weight: .semibold))
                    Text(offer).quiet()
                }
                Spacer()
                if model.apps[platform] != nil || settingUp {
                    Button(settingUp ? "Done" : "Developer app") { settingUp.toggle() }.soft()
                }
                if model.signingIn == platform {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your browser").quiet()
                    Button("Cancel") { model.cancel() }.soft()
                } else if model.apps[platform] == nil {
                    if !settingUp { Button("Set up") { settingUp = true }.soft(needed == nil ? .plain : .main) }
                } else if accounts.isEmpty {
                    Button("Connect") { model.connect(platform) }.soft(needed == nil ? .plain : .main).disabled(model.signingIn != nil)
                } else {
                    Button("Add account") { model.connect(platform) }.soft().disabled(model.signingIn != nil)
                }
            }
            if model.signingIn == platform {
                SwiftUI.TimelineView(.periodic(from: model.waitingSince, by: 10)) { time in
                    if time.date.timeIntervalSince(model.waitingSince) >= 120 {
                        Text("Still waiting? Cancel, check your default browser in System Settings and connect again.").quiet()
                    }
                }
            }
            ForEach(accounts) { a in
                AccountRow(model: model, account: a, needed: needed?.account == a.id)
                AgentRow(model: model, account: a)
            }
            if accounts.isEmpty, model.apps[platform] != nil, !settingUp {
                Text("No account connected.").quiet()
            }
            if let s = model.said[platform] { ShareFailure(problem: s) }
            if settingUp { SetupSteps(model: model, platform: platform) { settingUp = false } }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AccountRow: View {
    var model: AccountsModel
    let account: Account
    let needed: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if account.state == .connected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(Theme.soundLight)) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(account.name).fontWeight(.medium)
                    if let h = account.handle { Text(h).quiet() }
                }
                switch account.state {
                case .connected: Text("Signed in, ready to post").quiet(11)
                case .expired: ShareFailure(problem: ShareProblem("Sign-in expired. Reconnect to post.", account.problem ?? ""))
                case .missingPermission: ShareFailure(problem: ShareProblem("A permission is missing. Reconnect and allow posting.", account.problem ?? ""))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if account.state != .connected { Button("Reconnect") { model.connect(account.platform) }.soft(needed ? .main : .plain).disabled(model.signingIn != nil) }
            Button("Sign out") { model.signOut(account) }.soft()
        }
    }
}

/// What agents may do with one account.
private struct AgentRow: View {
    var model: AccountsModel
    let account: Account

    private var rule: AgentRule { model.rules[account.id] ?? AgentRule() }
    private func choice<T>(_ path: WritableKeyPath<AgentRule, T>) -> Binding<T> {
        Binding { rule[keyPath: path] } set: { var r = rule; r[keyPath: path] = $0; model.letAgents(account, r) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Agents").foregroundStyle(Color(rule.posts == .never ? Theme.quiet : Theme.agent))
                ShareChoice("What agents may do", choice(\.posts), AgentRule.Posts.allCases) {
                    switch $0 {
                    case .never: "Draft only"
                    case .afterLook: "Post after my review"
                    case .whenAsked: "Post when I ask, even unseen"
                    }
                }
                if rule.posts != .never {
                    if !account.platform.privacies.isEmpty {
                        ShareChoice("Who may see it", choice(\.upTo), Privacy.allCases) {
                            switch $0 {
                            case .private: "Private only"
                            case .unlisted: "Up to unlisted"
                            case .public: "Also public"
                            }
                        }
                    }
                    ShareChoice("Limit", choice(\.perDay), [1, 3, 5, 10, 20]) { "\($0) per 24 hours" }
                }
                Spacer(minLength: 0)
            }
            .labelsHidden()
            .fixedSize(horizontal: false, vertical: true)
            if rule.posts != .never { Text(words).quiet(11).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.leading, 22)
    }

    private var words: String {
        let out = switch account.platform {
        case .youtube: ""
        case .instagram: " On Instagram everything is public at once."
        case .tiktok: " It lands in your TikTok inbox, and you post it on your phone."
        }
        return switch rule.posts {
        case .never: ""
        case .afterLook: "Agents can post on request after you read the whole draft. Changes require another review." + out
        case .whenAsked: "When you ask, agents can post without showing you the draft first." + out
        }
    }
}

/// Making the developer app, with its key's two fields at the end.
private struct SetupSteps: View {
    var model: AccountsModel
    let platform: Platform
    let done: () -> Void
    @State private var id = ""
    @State private var secret = ""
    @State private var copied: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(platform.setup.why).quiet().fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(platform.setup.steps.enumerated()), id: \.offset) { i, step in
                    GridRow {
                        Text("\(i + 1)").font(Font(Theme.digits(12))).foregroundStyle(Color(Theme.quiet))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(step.text).fixedSize(horizontal: false, vertical: true)
                            if let p = step.paste { Text(p).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(Theme.quiet)).textSelection(.enabled) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 6) {
                            if let p = step.paste {
                                Button(copied == i ? "Copied" : "Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(p, forType: .string)
                                    copied = i
                                }.soft()
                            }
                            if let l = step.link, let u = URL(string: l) { Button("Open") { NSWorkspace.shared.open(u) }.soft() }
                        }
                        .gridColumnAlignment(.trailing)
                    }
                }
            }
            HStack(spacing: 8) {
                TextField(platform.keyNames.id, text: $id).softInput()
                SecureField(platform.keyNames.secret, text: $secret).softInput()
                Button("Save") {
                    Task { if await model.save(platform, id: id, secret: secret) { secret = ""; done() } }
                }.soft(.main).disabled(id.isEmpty || secret.isEmpty)
                if model.apps[platform] != nil { Button("Remove") { Task { await model.forget(platform); id = "" } }.soft() }
            }
        }
        .onAppear { id = model.apps[platform] ?? "" }
    }
}
