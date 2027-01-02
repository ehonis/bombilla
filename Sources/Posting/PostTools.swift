import EditorCore
import EditorKit
import Foundation

/// What an agent may do with accounts and posts. These tools get the files
/// that hold no secret and nothing that could send; `post.send` is apart, in `Agents.swift`.
public enum PostTools {
    public static func make(settings: URL) -> [Tool] {
        let book = AccountBook(directory: settings), posts = PostBook(directory: settings)
        return [
            Tool("account.list", .read, "The person's YouTube, Instagram and TikTok accounts: who is signed in, and whether each can post. `agents` is what the person lets you do there with post_send: never, afterLook (only what they have looked at) or whenAsked (also unseen, when they say so), up to which privacy, and how many in 24 hours. Only the person signs in and changes that, in the app under Bombilla › Accounts (ui.window accounts opens it). Never returns a key or token.") { _, _ in
                let all = try book.accounts()
                return .object(["platforms": .array(try Platform.allCases.map { p in
                    .object([
                        "platform": .string(p.rawValue),
                        "appSetUp": .bool(try book.app(p) != nil),
                        "accounts": .array(all.filter { $0.platform == p }.map { a in
                            var o: [String: JSONValue] = ["id": .string(a.id), "name": .string(a.name), "state": .string(a.state.rawValue)]
                            if let h = a.handle { o["handle"] = .string(h) }
                            if let w = a.problem { o["problem"] = .string(w) }
                            let r = a.agents ?? AgentRule()
                            var may: [String: JSONValue] = ["posts": .string(r.posts.rawValue)]
                            if r.posts != .never {
                                may["perDay"] = .number(Double(r.perDay))
                                if !p.privacies.isEmpty { may["upTo"] = .string(r.upTo.rawValue) }
                            }
                            o["agents"] = .object(may)
                            return .object(o)
                        }),
                    ])
                })])
            },
            Tool("post.prepare", .manage, "Stage a post of finished exports. It stays a draft: this never sends anything. ui.post shows it to the person, who looks it over and sends it, or tells you to (post_send, where they allow it). Returns what would stop it on each platform and what to change. With id, replaces a draft that was not sent.", [
                Parameter("title", .string, "Name of the post, and the title on YouTube (at most 100 characters)", required: true),
                Parameter("caption", .string, "Caption for every platform that has none of its own; the description on YouTube"),
                Parameter("platforms", .array(.object), "One for each platform: {\"platform\": \"\(ready)\", \"file\": path of a finished export (each can take another version: tall for Instagram, TikTok and Shorts, wide for a regular YouTube video), \"account\": id from account_list when there are several, \"caption\": its own caption, \"privacy\": YouTube only, private (default), unlisted or public, \"publishAt\": YouTube only, when it goes public, such as 2027-01-31T18:00:00Z (private until then; YouTube does it, also while this Mac is off), \"title\": YouTube only, its own title}. A Short and a long video are two entries for youtube with a file each: a tall or square video of up to 3 minutes becomes a Short", required: true),
                Parameter("note", .string, "What the person should know before sending, for example a choice you made"),
                Parameter("queue", .boolean, "Put it in the person's queue, which they look over and send with one click. For several videos at once, prepare each with this"),
                Parameter("id", .string, "A draft to replace"),
            ]) { _, args in
                let accounts = try book.accounts(), old = try args.string("id").map { try posts.post($0) }
                guard let list = args.values["platforms"]?.arrayValue, !list.isEmpty else { throw EditorError.invalid("platforms must be a list with at least one {platform, file}", parameter: "platforms") }
                var post = Post(title: try args.requiredString("title"), caption: try args.string("caption") ?? "", by: EditContext.current.author.kind == .agent ? EditContext.current.author.name ?? "an agent" : nil, note: try args.string("note"))
                if let old { (post.id, post.created, post.queue) = (old.id, old.created, old.queue) }
                if let q = try args.bool("queue") { post.queue = q ? post.queue ?? posts.end : nil }
                var said: [JSONValue] = []
                for (i, v) in list.enumerated() {
                    let (part, file) = try await part(v, "platforms[\(i)]", accounts)
                    guard !post.parts.contains(where: { $0.platform == part.platform && $0.account == part.account && (part.platform != .youtube || $0.file == part.file) }) else { throw EditorError.invalid("platforms[\(i)]: \(part.platform.name) is there twice for one account\(part.platform == .youtube ? " with the same file" : "")", parameter: "platforms") }
                    post.parts.append(part)
                    said.append(show(part, post, checks: part.platform.checks(part, of: post, file: file, account: accounts.first { $0.id == part.account })))
                }
                // One that was discarded meanwhile does not come back, and what was written in it while the files were read stays.
                if let old {
                    try posts.edit(draft: old.id) { now in
                        guard now == old else { throw EditorError(.conflict, "\(old.id) changed while its files were checked, so nothing was replaced. Read it with post_get and prepare it again") }
                        now = post
                    }
                } else { try posts.save(draft: post) }
                return .object(["id": .string(post.id), "state": .string(state(post)), "platforms": .array(said),
                                "next": .string(post.isQueued ? "Not sent. Fix what stops it. When all are in, show the queue with ui_post and queue true: the person looks them over and sends them" : "Not sent. Fix what stops it, then show it with ui_post: the person looks at it and sends it, or tells you to")])
            },
            Tool("post.get", .read, "One post: a draft with what would stop it, or what became of each platform, with links.", [
                Parameter("id", .string, "Post id", required: true),
            ]) { _, args in
                let p = try posts.post(try args.requiredString("id")), accounts = try book.accounts()
                var parts: [JSONValue] = []
                for part in p.parts {
                    let file = part.state == .draft ? try? await VideoFile.read(part.file) : nil
                    parts.append(show(part, p, checks: part.state == .draft ? part.platform.checks(part, of: p, file: file, account: accounts.first { $0.id == part.account }) : nil))
                }
                return .object(head(p).merging(["platforms": .array(parts)]) { $1 })
            },
            Tool("post.list", .read, "Drafts and what was posted where, with links, newest first.", [
                Parameter("limit", .integer, "How many; default 20"),
            ]) { _, args in
                let n = try args.int("limit") ?? 20
                guard n > 0 else { throw EditorError.invalid("limit must be positive", parameter: "limit") }
                return .object(["posts": .array(posts.all().prefix(n).map { p in .object(head(p).merging(["platforms": .array(p.parts.map { show($0, p, checks: nil) })]) { $1 }) })])
            },
            Tool("post.discard", .manage, "Throw away a draft that was not sent. What was sent stays in the history.", [
                Parameter("id", .string, "Post id", required: true),
            ]) { _, args in
                let id = try args.requiredString("id")
                try posts.discard(id)
                return .object(["discarded": .string(id)])
            },
        ]
    }

    private static var ready: String { Platform.allCases.filter(\.canPost).map(\.rawValue).joined(separator: " | ") }

    private static func part(_ v: JSONValue, _ at: String, _ accounts: [Account]) async throws -> (Part, VideoFile) {
        func bad(_ s: String) -> EditorError { .invalid("\(at): \(s)", parameter: "platforms") }
        let known = ["platform", "file", "account", "title", "caption", "privacy", "publishAt"]
        guard case .object(let o) = v else { throw bad("must be an object") }
        if let k = o.keys.sorted().first(where: { !known.contains($0) }) { throw bad("no field \"\(k)\"; fields are \(known.joined(separator: ", "))") }
        let a = Args(o)
        guard let p = Platform(rawValue: try a.requiredString("platform")), p.canPost else { throw bad("platform is one of \(ready)") }
        let file = try await VideoFile.read(try a.requiredString("file"))
        var account = try a.string("account")
        let there = accounts.filter { $0.platform == p }
        if let account, !there.contains(where: { $0.id == account }) { throw bad("no \(p.name) account \(account); see account_list") }
        if account == nil, there.count > 1 { throw bad("\(p.name) has \(there.count) accounts; say which with account: \(there.map { "\($0.id) (\($0.name))" }.joined(separator: ", "))") }
        account = account ?? there.first?.id
        var privacy: Privacy?
        if let s = try a.string("privacy") {
            guard let x = Privacy(rawValue: s), p.privacies.contains(x) else { throw bad(p.privacies.isEmpty ? "\(p.name) has no privacy to choose here" : "privacy is \(p.privacies.map(\.rawValue).joined(separator: ", "))") }
            privacy = x
        }
        let title = try a.string("title")
        if title != nil, p != .youtube { throw bad("only YouTube has a title") }
        var at: Date?
        if let s = try a.string("publishAt") {
            guard p == .youtube else { throw bad("only YouTube takes a time to go public") }
            guard let d = YouTubeSender.time(s) else { throw bad("publishAt is a time with its zone, such as 2027-01-31T18:00:00Z or 2027-01-31T10:00:00-08:00") }
            guard privacy == nil || privacy == .public else { throw bad("a video with publishAt is private until then and public from then on; leave privacy out") }
            (at, privacy) = (d, .public)
        }
        var part = Part(platform: p, account: account, file: file.path, caption: try a.string("caption"), privacy: privacy)
        (part.title, part.publishAt) = (title, at)
        part.fingerprint = file.fingerprint
        return (part, file)
    }

    private static func state(_ p: Post) -> String { p.isQueued ? "queued" : p.isDraft ? "draft" : "sent" }

    private static func head(_ p: Post) -> [String: JSONValue] {
        var o: [String: JSONValue] = ["id": .string(p.id), "title": .string(p.title), "caption": .string(p.caption), "created": .string(p.created.ISO8601Format()), "state": .string(state(p))]
        if let b = p.by { o["preparedBy"] = .string(b) }
        if let n = p.note { o["note"] = .string(n) }
        if let s = p.sentBy { o["postedBy"] = .string(s) }
        if let a = p.asked { o["asked"] = .string(a) }
        return o
    }

    private static func show(_ p: Part, _ post: Post, checks: [Check]?) -> JSONValue {
        var o: [String: JSONValue] = ["platform": .string(p.platform.rawValue), "state": .string(p.state.rawValue), "file": .string(p.file)]
        for (k, v) in [("account", p.account), ("accountName", p.accountName), ("title", p.title), ("caption", p.caption), ("privacy", p.privacy?.rawValue), ("publishAt", p.publishAt?.ISO8601Format()), ("message", p.message), ("link", p.link), ("finished", p.finished?.ISO8601Format())] { if let v { o[k] = .string(v) } }
        if let n = p.progress { o["progress"] = .number(n) }
        if p.isInLine { o["message"] = .string("Waiting for the uploads before it") }
        if let checks {
            o["stops"] = .array(checks.filter(\.stops).map { .string($0.text) })
            o["notes"] = .array(checks.filter { !$0.stops }.map { .string($0.text) })
        }
        return .object(o)
    }
}
