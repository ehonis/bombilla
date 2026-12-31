import EditorCore
import EditorKit
import Foundation

/// What an agent may do with accounts and posts. These tools get the files
/// that hold no secret and nothing that could send.
public enum PostTools {
    public static func make(settings: URL) -> [Tool] {
        let book = AccountBook(directory: settings), posts = PostBook(directory: settings)
        return [
            Tool("account.list", .read, "The person's YouTube, Instagram and TikTok accounts: who is signed in, and whether each can post. Only the person signs in, in the app under Bombilla › Accounts (ui.window accounts opens it). Never returns a key or token.") { _, _ in
                let all = try book.accounts()
                return .object(["platforms": .array(try Platform.allCases.map { p in
                    .object([
                        "platform": .string(p.rawValue),
                        "appSetUp": .bool(try book.app(p) != nil),
                        "accounts": .array(all.filter { $0.platform == p }.map { a in
                            var o: [String: JSONValue] = ["id": .string(a.id), "name": .string(a.name), "state": .string(a.state.rawValue)]
                            if let h = a.handle { o["handle"] = .string(h) }
                            if let w = a.problem { o["problem"] = .string(w) }
                            return .object(o)
                        }),
                    ])
                })])
            },
            Tool("post.prepare", .manage, "Prepare a post of finished exports for the person to look at and send. It stays a draft: nothing you can call sends it, only the person's click in the Post window (ui.post shows it to them). Returns what would stop it on each platform and what to change. With id, replaces a draft that was not sent.", [
                Parameter("title", .string, "Name of the post, and the title on YouTube (at most 100 characters)", required: true),
                Parameter("caption", .string, "Caption for every platform that has none of its own; the description on YouTube"),
                Parameter("platforms", .array(.object), "One for each platform: {\"platform\": \"\(ready)\", \"file\": path of a finished export (each can take another version: tall for Instagram, TikTok and Shorts, wide for a regular YouTube video), \"account\": id from account_list when there are several, \"caption\": its own caption, \"privacy\": YouTube only, private (default), unlisted or public}", required: true),
                Parameter("note", .string, "What the person should know before sending, for example a choice you made"),
                Parameter("id", .string, "A draft to replace"),
            ]) { _, args in
                let accounts = try book.accounts(), old = try args.string("id").map { try posts.post($0) }
                guard let list = args.values["platforms"]?.arrayValue, !list.isEmpty else { throw EditorError.invalid("platforms must be a list with at least one {platform, file}", parameter: "platforms") }
                var post = Post(title: try args.requiredString("title"), caption: try args.string("caption") ?? "", by: EditContext.current.author.kind == .agent ? EditContext.current.author.name ?? "an agent" : nil, note: try args.string("note"))
                if let old { (post.id, post.created) = (old.id, old.created) }
                var said: [JSONValue] = []
                for (i, v) in list.enumerated() {
                    let (part, file) = try await part(v, "platforms[\(i)]", accounts)
                    guard !post.parts.contains(where: { $0.platform == part.platform && $0.account == part.account }) else { throw EditorError.invalid("platforms[\(i)]: \(part.platform.name) is there twice for one account", parameter: "platforms") }
                    post.parts.append(part)
                    said.append(show(part, post, checks: part.platform.checks(part, of: post, file: file, account: accounts.first { $0.id == part.account })))
                }
                try posts.save(draft: post)
                return .object(["id": .string(post.id), "state": .string("draft"), "platforms": .array(said),
                                "next": .string("Not sent. Fix what stops it, then show it with ui_post: the person looks at it and sends it")])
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
        let known = ["platform", "file", "account", "caption", "privacy"]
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
        var part = Part(platform: p, account: account, file: file.path, caption: try a.string("caption"), privacy: privacy)
        part.fingerprint = file.fingerprint
        return (part, file)
    }

    private static func head(_ p: Post) -> [String: JSONValue] {
        var o: [String: JSONValue] = ["id": .string(p.id), "title": .string(p.title), "caption": .string(p.caption), "created": .string(p.created.ISO8601Format()), "state": .string(p.isDraft ? "draft" : "sent")]
        if let b = p.by { o["preparedBy"] = .string(b) }
        if let n = p.note { o["note"] = .string(n) }
        return o
    }

    private static func show(_ p: Part, _ post: Post, checks: [Check]?) -> JSONValue {
        var o: [String: JSONValue] = ["platform": .string(p.platform.rawValue), "state": .string(p.state.rawValue), "file": .string(p.file)]
        for (k, v) in [("account", p.account), ("accountName", p.accountName), ("caption", p.caption), ("privacy", p.privacy?.rawValue), ("message", p.message), ("link", p.link), ("finished", p.finished?.ISO8601Format())] { if let v { o[k] = .string(v) } }
        if let n = p.progress { o["progress"] = .number(n) }
        if let checks {
            o["stops"] = .array(checks.filter(\.stops).map { .string($0.text) })
            o["notes"] = .array(checks.filter { !$0.stops }.map { .string($0.text) })
        }
        return .object(o)
    }
}
