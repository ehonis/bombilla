import EditorCore
import EditorKit
import Foundation

public enum Privacy: String, Codable, CaseIterable, Sendable {
    case `private`, unlisted, `public`
}

/// A finished video and where it goes: a draft until the person sends it,
/// then the record of what became of it.
public struct Post: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// The name of the post, and the title on YouTube.
    public var title: String
    /// Used wherever a part has none of its own.
    public var caption: String
    public var parts: [Part]
    public var created: Date
    /// The agent that prepared it; nil: the person.
    public var by: String?
    /// What the agent wants the person to know before sending.
    public var note: String?
    /// Its place in the queue: a draft that is looked over and sent together with the others there.
    public var queue: Int?
    /// The agent that posted it, and what the person had said to it; nil: the person's own click.
    public var sentBy: String?
    public var asked: String?

    public init(id: String = Post.newID(), title: String = "", caption: String = "", parts: [Part] = [], created: Date = Date(), by: String? = nil, note: String? = nil) {
        (self.id, self.title, self.caption, self.parts, self.by, self.note) = (id, title, caption, parts, by, note)
        // In whole seconds, as the file has it, so a draft read back is equal to the one written.
        self.created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded(.down))
    }

    public static func newID() -> String { "post_" + IDGenerator.newSeed() }
    public var isDraft: Bool { parts.allSatisfy { $0.state == .draft } }
    /// The order in which posts were sent: by the click, and by their place in the queue.
    public static func earlier(_ a: Post, _ b: Post) -> Bool {
        let x = a.parts.compactMap(\.sent).min() ?? a.created, y = b.parts.compactMap(\.sent).min() ?? b.created
        return x == y ? (a.queue ?? 0) < (b.queue ?? 0) : x < y
    }
    public var isQueued: Bool { isDraft && queue != nil }
    public func caption(_ p: Part) -> String { p.caption ?? caption }
    public func title(_ p: Part) -> String { p.title ?? title }

    /// Who can see one part, and from when. One change, so that no half of it is ever kept.
    public mutating func show(_ part: String, to privacy: Privacy?, from at: Date?) {
        guard let i = parts.firstIndex(where: { $0.id == part }) else { return }
        (parts[i].privacy, parts[i].publishAt) = (privacy, at)
    }

    /// The account that another post sends the same file to as well.
    public func twice(in others: [Post]) -> Part? {
        let there = Set(others.filter { $0.id != id }.flatMap(\.parts).compactMap(\.target))
        return parts.first { $0.target.map(there.contains) == true }
    }

    /// What one writer's changes met in the draft as it is now.
    public enum Met: Sendable { case nothing, another }

    /// Puts on what one writer changed since the draft was as in `known`. All else stays as it is
    /// here, whoever wrote it, and what both changed is the writer's (`another`). Nil, with nothing
    /// put on, where nobody can say what they meant: a part they changed is not here any more, one they
    /// took out is gone here too and there is a new one, or one they added is here as well and says something else.
    /// A mark is no change of theirs, nor is the video an empty part gets from another one, unless they chose it (`chosen`).
    public mutating func take(_ mine: Post, since known: Post, chosen: Set<String> = []) -> Met? {
        let before = Set(known.parts.map(\.id)), there = parts, new = there.filter { !before.contains($0.id) }
        func theyChose(_ p: Part) -> Bool { chosen.contains(p.id) || !known.parts.contains { $0.file == p.file } }
        for var was in known.parts where !there.contains(where: { $0.id == was.id }) {
            guard let p = mine.parts.first(where: { $0.id == was.id }) else {
                if new.isEmpty { continue }
                return nil
            }
            was.fingerprint = p.fingerprint
            if was.file.isEmpty, !theyChose(p) { was.file = p.file }
            if p != was { return nil }
        }
        var added = mine.parts.filter { !before.contains($0.id) }
        for p in added {
            // Somebody else added the same meanwhile.
            let same = new.filter { $0.platform == p.platform && $0.account == p.account && ($0.platform != .youtube || $0.file == p.file) }
            guard !same.isEmpty else { continue }
            let anyFile = p.file.isEmpty || !theyChose(p)
            let equal = same.contains { o in
                guard o.title == p.title, o.caption == p.caption, o.audience == p.audience else { return false }
                return anyFile || o.file == p.file
            }
            if !equal { return nil }
            added.removeAll { $0.id == p.id }
        }
        var met = Met.nothing
        func put<R, V: Equatable>(_ key: WritableKeyPath<R, V>, on now: inout R, _ mine: R, _ known: R) {
            let new = mine[keyPath: key], was = known[keyPath: key], there = now[keyPath: key]
            guard new != was, new != there else { return }
            if there != was { met = .another }
            now[keyPath: key] = new
        }
        put(\.title, on: &self, mine, known)
        put(\.caption, on: &self, mine, known)
        put(\.queue, on: &self, mine, known)
        for was in known.parts {
            guard let at = parts.firstIndex(where: { $0.id == was.id }) else { continue }
            guard let p = mine.parts.first(where: { $0.id == was.id }) else { parts.remove(at: at); continue }
            for key in [\Part.account, \Part.title, \Part.caption] { put(key, on: &parts[at], p, was) }
            put(\.audience, on: &parts[at], p, was)
            if p.file != was.file { put(\.video, on: &parts[at], p, was) }
            // The mark is the video's: of another one by now it says nothing.
            else if p.fingerprint != was.fingerprint, parts[at].file == p.file { parts[at].fingerprint = p.fingerprint }
        }
        parts += added
        return met
    }

    /// Everything the person approves, as one digest.
    var content: String {
        var all = [title]
        for p in parts {
            let what: [String?] = [p.id, p.platform.rawValue, p.account, p.accountName, p.file, p.fingerprint, caption(p), p.privacy?.rawValue, p.bytes.map(String.init)]
            all += what.map { $0 ?? "" }
        }
        // As a list, so no text can pass for two.
        func digest(_ list: [String]) -> String { Nonce.sha256((try? JSONEncoder().encode(list)).map { String(decoding: $0, as: UTF8.self) } ?? "").map { String(format: "%02x", $0) }.joined() }
        // What came later is added only where it is used, so posts approved before it still go on.
        guard parts.contains(where: { $0.title != nil || $0.publishAt != nil }) else { return digest(all) }
        var more = [digest(all)]
        for p in parts {
            more.append(p.title.map { "=" + $0 } ?? "")
            more.append(p.publishAt.map { String(Int($0.timeIntervalSince1970)) } ?? "")
        }
        return digest(more)
    }
}

/// One platform of a post.
public struct Part: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case draft
        /// On its way. Nothing is out yet.
        case sending
        /// The platform has all of it and is working on it.
        case processing
        /// TikTok: in the person's inbox, for them to post on the phone.
        case waiting
        case posted
        case failed
        /// It may be there: the last answer was lost and the platform does not say.
        case unsure
        /// Stopped by the person, or the app closed.
        case stopped

        /// Whether it can be sent (again) by a click.
        public var canRetry: Bool { self == .failed || self == .stopped || self == .unsure }
        public var isOpen: Bool { self == .sending || self == .processing || self == .waiting }
    }

    public var id: String
    public var platform: Platform
    public var account: String?
    /// The account's name when it was sent, for the history.
    public var accountName: String?
    public var file: String
    /// Size and time of the file as it was checked: another file under the same name is not sent.
    public var fingerprint: String?
    /// Its size when it was sent.
    public var bytes: Int64?
    /// YouTube: its own title, such as a Short's beside the long video.
    public var title: String?
    public var caption: String?
    public var privacy: Privacy?
    /// YouTube: private until then, and public from then on. YouTube does it, not this Mac.
    public var publishAt: Date?
    public var state = State.draft
    public var progress: Double?
    /// What went wrong, or what the person has to do.
    public var message: String?
    public var link: String?
    /// The platform's id for it: a video, a container or a draft.
    public var remote: String?
    /// The step after which it can be out has been taken: find out before sending again.
    public var committed = false
    public var sent: Date?
    /// When the platform had all of it.
    public var arrived: Date?
    public var finished: Date?

    public init(id: String = "part_" + IDGenerator.newSeed(), platform: Platform, account: String? = nil, file: String, caption: String? = nil, privacy: Privacy? = nil) {
        (self.id, self.platform, self.account, self.file, self.caption, self.privacy) = (id, platform, account, file, caption, privacy ?? platform.privacies.first)
    }

    fileprivate struct Video: Equatable { var file: String, mark: String? }
    fileprivate var video: Video { get { Video(file: file, mark: fingerprint) } set { (file, fingerprint) = (newValue.file, newValue.mark) } }
    fileprivate struct Audience: Equatable { var privacy: Privacy?, at: Date? }
    fileprivate var audience: Audience { get { Audience(privacy: privacy, at: publishAt) } set { (privacy, publishAt) = (newValue.privacy, newValue.at) } }

    /// It failed for a reason that passes, such as no connection: it can go again as it is.
    public var passes: Bool?
    /// Approved, and waiting until the uploads before it are through.
    public var isInLine: Bool { state == .sending && progress == nil }
    /// This file to this account.
    var target: String? { account.flatMap { a in fingerprint.map { "\(platform.rawValue) \(a) \($0)" } } }
}

extension [Post] {
    /// What one click may go on with, of what was sent since `then`: what was stopped, and what failed for
    /// a reason that passes. Not what a platform turned down or the person deleted
    /// there, nor what has gone out from another post since.
    public func goOn(since then: Date) -> [(post: Post, part: Part)] {
        let sent = filter { !$0.isDraft }
        var all: [(post: Post, part: Part)] = []
        for p in sent {
            let others = sent.filter { $0.id != p.id }.flatMap(\.parts)
            let elsewhere = Set(others.filter { $0.state != .failed && $0.state != .stopped }.compactMap(\.target))
            for part in p.parts where part.state == .stopped || (part.state == .failed && part.passes == true) {
                guard let at = part.sent, at > then else { continue }
                if let t = part.target, elsewhere.contains(t) { continue }
                all.append((p, part))
            }
        }
        return all.sorted { Post.earlier($0.post, $1.post) }
    }
}

extension Platform {
    /// What can be chosen, the careful one first. Empty: the platform decides.
    public var privacies: [Privacy] { self == .youtube ? [.private, .unlisted, .public] : [] }
}

/// Drafts and the history of posts: one file each in `posts` in the settings
/// folder, so the app and a `bombilla stdio` never write over each other's.
public final class PostBook: Sendable {
    let folder: URL

    public init(directory: URL) { folder = directory.appendingPathComponent("posts", isDirectory: true) }

    /// One change at a time, whoever makes it: the window, a tool of the app, or another program's.
    private func locked<T>(_ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX) == 0 else { if fd >= 0 { close(fd) }; throw EditorError(.io, "the posts in \(folder.path) cannot be changed") }
        defer { close(fd) }
        return try work()
    }

    private func url(_ id: String) throws -> URL {
        // The id comes from a tool's arguments and becomes a file's name.
        guard id.range(of: "^post_[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { throw EditorError(.notFound, "no post \(id)") }
        return folder.appendingPathComponent(id + ".json")
    }

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        (e.dateEncodingStrategy, e.outputFormatting) = (.iso8601, [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return e
    }()

    /// Newest first. A file that cannot be read is left out.
    public func all() -> [Post] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.compactMap { try? Self.decoder.decode(Post.self, from: Data(contentsOf: $0)) }
            .sorted { ($0.created, $0.id) > ($1.created, $1.id) }
    }

    public func post(_ id: String) throws -> Post {
        let u = try url(id)
        guard FileManager.default.fileExists(atPath: u.path) else { throw EditorError(.notFound, "no post \(id); post.list shows them") }
        return try Self.decoder.decode(Post.self, from: Data(contentsOf: u))
    }

    /// Writes a new draft, or a whole one in its place. A post that was sent is history and stays as it is.
    public func save(draft: Post) throws {
        guard draft.isDraft else { throw EditorError(.conflict, "only a draft can be changed") }
        try locked {
            if let there = try? post(draft.id), !there.isDraft { throw EditorError(.conflict, "\(draft.id) was sent already; prepare a new post") }
            try write(draft)
        }
    }

    /// The drafts in the queue, in its order.
    public func queue() -> [Post] { all().filter(\.isQueued).sorted { ($0.queue ?? 0, $0.created, $0.id) < ($1.queue ?? 0, $1.created, $1.id) } }
    /// The place after the last one.
    public var end: Int { (queue().last?.queue ?? 0) + 1 }

    /// Changes a draft as it is on disk now, and returns it as it is there then. One that was
    /// discarded stays so, and when `edit` throws nothing is written.
    @discardableResult
    public func edit(draft id: String, _ edit: (inout Post) throws -> Void) throws -> Post {
        try locked {
            var p = try post(id)
            guard p.isDraft else { throw EditorError(.conflict, "\(id) was sent already; prepare a new post") }
            let was = p
            try edit(&p)
            if p != was { try write(p) }
            return p
        }
    }

    public func discard(_ id: String) throws {
        try locked {
            guard try post(id).isDraft else { throw EditorError(.conflict, "\(id) was sent; the history keeps it") }
            try FileManager.default.removeItem(at: url(id))
        }
    }

    /// The draft becomes history. Works once.
    func send(_ p: Post) throws {
        try locked {
            if let there = try? post(p.id), !there.isDraft { throw EditorError(.conflict, "this post was sent already") }
            try write(p)
        }
    }

    func write(_ p: Post) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.encoder.encode(p).write(to: url(p.id), options: .atomic)
    }

    /// Changes one part of a post that was sent.
    func update(_ id: String, _ part: String, _ edit: (inout Part) -> Void) throws {
        try locked {
            var p = try post(id)
            guard let i = p.parts.firstIndex(where: { $0.id == part }) else { throw EditorError(.notFound, "\(id) has no part \(part) any more") }
            edit(&p.parts[i])
            try write(p)
        }
    }

    /// The right to send, held until the returned file is closed; nil while another app has it.
    func hold() -> Int32? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(folder.appendingPathComponent(".sender").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd >= 0, flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
        return fd >= 0 ? fd : nil
    }

    /// Moves whenever a post is written or thrown away, by any program.
    public var stamp: Date? { (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date }
}
