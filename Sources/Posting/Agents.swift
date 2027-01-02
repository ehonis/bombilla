import EditorCore
import EditorKit
import Foundation

/// What the person lets agents do with one account. They choose it in the
/// accounts under Share. What counts is in the Keychain, out of reach of every tool;
/// `accounts.json` has a copy, so agents know where they stand.
public struct AgentRule: Codable, Equatable, Sendable {
    public enum Posts: String, Codable, CaseIterable, Sendable {
        /// Agents prepare, the person sends.
        case never
        /// Only what the person has had before their eyes, exactly as it is.
        case afterLook
        /// Also unseen, when the person said to stage and post in one go.
        case whenAsked
    }

    public var posts: Posts
    /// The most people an agent may show a video to, where the platform has a choice.
    public var upTo: Privacy
    /// How many in 24 hours.
    public var perDay: Int

    public init(posts: Posts = .never, upTo: Privacy = .private, perDay: Int = 5) { (self.posts, self.upTo, self.perDay) = (posts, upTo, perDay) }

    /// Whether no more people would see it than allowed. One that goes public later is public.
    public func reaches(_ p: Part) -> Bool { p.platform.privacies.isEmpty || p.audienceAtLast.isWithin(upTo) }
}

extension Privacy {
    /// Whether no more people see it than with `most`.
    func isWithin(_ most: Privacy) -> Bool { Self.allCases.firstIndex(of: self)! <= Self.allCases.firstIndex(of: most)! }
}

extension Part {
    /// How large the file is now.
    var size: Int64? { (try? FileManager.default.attributesOfItem(atPath: file)[.size] as? NSNumber)?.int64Value }
    var audienceAtLast: Privacy { publishAt == nil ? privacy ?? .public : .public }
}

extension Accounts {
    private static func rule(_ account: String) -> String { "agent.\(account)" }
    private static func log(_ account: String) -> String { "agentlog.\(account)" }
    private static func seen(_ post: String) -> String { "seen.\(post)" }

    public nonisolated func agentRule(_ account: String) throws -> AgentRule { try secrets.value(Self.rule(account)) ?? AgentRule() }

    /// Only Share › Accounts calls this.
    public func setAgentRule(_ account: String, _ rule: AgentRule) throws {
        guard try book.account(account) != nil else { return }
        try secrets.set(Self.rule(account), rule)
        try book.update(account) { $0.agents = rule }
    }

    func forgetAgents(_ account: String) throws {
        try secrets.remove(Self.rule(account))
        try secrets.remove(Self.log(account))
    }

    /// When agents posted there in the last 24 hours.
    nonisolated func agentPosts(_ account: String, now: Date = Date()) throws -> [Date] {
        try (secrets.value(Self.log(account), [Date].self) ?? []).filter { $0 > now.addingTimeInterval(-86_400) }
    }

    nonisolated func noteAgentPost(_ account: String) throws { try secrets.set(Self.log(account), agentPosts(account) + [Date()]) }

    nonisolated func note(seen p: Post) throws { try secrets.set(Self.seen(p.id), p.content) }
    nonisolated func hasSeen(_ p: Post) throws -> Bool { try secrets.value(Self.seen(p.id), String.self) == p.content }
    public nonisolated func forgetSeen(_ post: String) { try? secrets.remove(Self.seen(post)) }
}

/// Notices when a draft has been before the person's eyes: in the front window
/// for two seconds, all of it, with somebody at the mouse or keyboard since it
/// came up. An agent can open the window, so that alone is not a look.
@MainActor public final class Onlooker {
    private let accounts: Accounts
    private var shown: [String] = [], since = Date.distantPast
    private var noted: [String: String] = [:], asked: [String: String] = [:]
    #if DEBUG
    /// The self-test has no hand to move the mouse with. Not in a build that people use.
    public var pretendedInput: Date?
    #endif

    public init(_ accounts: Accounts) { self.accounts = accounts }

    /// To be called again and again. `inFront`: see `Sight`. `inFull`: its beginning and its end
    /// were in sight. `changed`: when a tool last changed what is shown or how large it is; what
    /// was touched before that says nothing about what is seen since.
    /// `input`: when the mouse or keyboard was last used.
    public func look(at posts: [Post], inFront: Bool, inFull: Bool, changed: Date, input: Date, now: Date = Date()) {
        #if DEBUG
        let input = pretendedInput ?? input
        #endif
        let all = inFront ? posts.map(\.content) : []
        if all != shown { (shown, since) = (all, now) }
        // A second before counts too: a change typed there is saved a moment later.
        guard !all.isEmpty, inFull, now.timeIntervalSince(max(since, changed)) >= 2, input > since.addingTimeInterval(-1), input > changed else { return }
        for p in posts where noted[p.id] != p.content {
            if (try? accounts.note(seen: p)) != nil { noted[p.id] = p.content }
        }
    }

    /// The person is having its film made again: what they saw is not what will go out.
    public func forget(_ id: String) {
        (noted[id], asked[id]) = (nil, nil)
        accounts.forgetSeen(id)
    }

    /// Also when it was before the app started again.
    public func has(_ p: Post) -> Bool {
        let c = p.content
        if noted[p.id] == c { return true }
        guard asked[p.id] != c else { return false }
        asked[p.id] = c
        guard (try? accounts.hasSeen(p)) == true else { return false }
        noted[p.id] = c
        return true
    }
}

extension [Post] {
    /// Whether the account was sent this video before, whatever became of it. A copy has the same size.
    public func sent(_ p: Part) -> Bool {
        let size = p.size
        return contains { !$0.isDraft && $0.parts.contains { $0.platform == p.platform && $0.account == p.account && ((size != nil && $0.bytes == size) || ($0.target != nil && $0.target == p.target)) } }
    }
}

extension Poster {
    /// Posts drafts for an agent, within what the person allows it. `asked` are
    /// the person's words; `withoutLook`, that they were to go out unseen.
    public func send(_ ids: [String], by who: String, asked: String, withoutLook: Bool, before: @Sendable () async throws -> Void = {}) async throws -> [Post] {
        let asked = asked.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { throw EditorError.invalid("asked is what the person said when they told you to post this. If they did not, show it with ui_post and wait", parameter: "asked") }
        try await before()
        let drafts = try ids.map { id in
            var p = try book.post(id)
            guard p.isDraft else { throw EditorError(.conflict, "\(id) was sent already") }
            (p.sentBy, p.asked) = (who, String(asked.prefix(500)))
            return p
        }
        try allow(drafts, withoutLook: withoutLook)
        try await send(drafts, before: before) { ready in
            // Asked again: the person can have changed the rule or the draft, or thrown it away, while the files were read.
            try self.allow(drafts, withoutLook: withoutLook)
            // Counted first, so one that breaks off counts too.
            for a in ready.flatMap(\.parts).compactMap(\.account) { try self.accounts.noteAgentPost(a) }
        }
        return try ids.map { try book.post($0) }
    }

    func allow(_ drafts: [Post], withoutLook: Bool) throws {
        let all = book.all()
        var count: [String: Int] = [:], going: Set<String> = []
        for post in drafts {
            func no(_ code: EditorError.Code, _ s: String) -> EditorError { EditorError(code, drafts.count > 1 ? "\(post.title): \(s)" : s) }
            guard let now = try? book.post(post.id), now.isDraft, now.content == post.content else {
                throw no(.conflict, "this draft was changed, sent or thrown away just now. Look at it with post_get")
            }
            for p in post.parts {
                guard let account = try p.account.flatMap({ try accounts.book.account($0) }) else { throw no(.invalid, "\(p.platform.name): no account is chosen. Prepare it again with one from account_list") }
                let rule = try accounts.agentRule(account.id), place = "\(p.platform.name) (\(account.name))"
                guard rule.posts != .never else {
                    throw no(.conflict, "the person does not let agents post to \(place). Only they can change that, under Bombilla › Accounts. Show it with ui_post, and they send it")
                }
                guard rule.reaches(p) else {
                    throw no(.conflict, "agents may post to \(place) as \(rule.upTo.rawValue) at most, and this would be \(p.audienceAtLast.rawValue). Prepare it with privacy \(rule.upTo.rawValue), or show it with ui_post and they send it")
                }
                // What failed or was stopped is for the person to go on with.
                if all.sent(p) {
                    throw no(.conflict, "this video was sent to \(place) before, and only the person can send it there again: with Try again on that post, or as a new one")
                }
                if let size = p.size, !going.insert("\(account.id) \(size)").inserted {
                    throw no(.conflict, "\(place) would get the same video twice")
                }
                if try !accounts.hasSeen(post) {
                    guard rule.posts == .whenAsked else {
                        throw no(.conflict, "the person has not looked at this version yet, and \(place) takes from agents only what they have seen. Show it with ui_post and its id (the list of the queue is not a look), and post it when they say so. They have to see it to its end, and a change after that needs another look")
                    }
                    guard withoutLook else {
                        throw no(.conflict, "the person has not looked at this version yet. Show it with ui_post and its id first. Only if they told you to stage and post in one go, call again with withoutLook true")
                    }
                }
                count[account.id, default: 0] += 1
                let before = try accounts.agentPosts(account.id).count
                guard before + count[account.id]! <= rule.perDay else {
                    throw no(.conflict, "agents may post \(rule.perDay) in 24 hours to \(place), and \(before) went out. Show it with ui_post, and the person sends it")
                }
            }
        }
    }
}

extension PostTools {
    /// The one tool that sends. The app adds it to its own, since only the app
    /// has a `Poster`. `before` writes what the window has not written yet, and refuses a draft in
    /// which the person has something to decide.
    public static func send(_ poster: Poster, before: @escaping @Sendable ([String]) async throws -> Void = { _ in }, after: @escaping @Sendable ([Post], String) async -> Void = { _, _ in }) -> Tool {
        Tool("post.send", .manage, "Post drafts from post_prepare, when the person told you to post them. Being told to prepare or stage one is not that: stage it, show it with ui_post, and wait until they say to post it. Works only for accounts where they let agents post (agents in account_list), and only for the exact version they looked at. It is out in public at once on Instagram, and nothing takes it back from here.", [
            Parameter("ids", .array(.string), "Drafts to post, in this order. When one cannot go, none does", required: true),
            Parameter("asked", .string, "What the person said that asks you to post this, in their words. It is kept with the post and shown to them", required: true),
            Parameter("withoutLook", .boolean, "True only when the person said to stage and post in one go, without looking at it first. Works only where they allow that"),
        ]) { _, args in
            guard let list = args.values["ids"]?.arrayValue, !list.isEmpty, case let ids = list.compactMap(\.stringValue), ids.count == list.count else { throw EditorError.invalid("ids is a list of post ids", parameter: "ids") }
            let who = EditContext.current.author.name ?? "an agent"
            let posts = try await poster.send(ids, by: who, asked: try args.requiredString("asked"), withoutLook: try args.bool("withoutLook") ?? false) { try await before(ids) }
            await after(posts, who)
            return .object(["posts": .array(posts.map { p in .object(["id": .string(p.id), "title": .string(p.title), "state": .string("sent")]) }),
                            "next": .string("On its way, not posted yet. post_get tells what became of it, with links. If something fails, the person goes on with it under Share")])
        }
    }
}
