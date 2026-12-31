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

    public init(id: String = Post.newID(), title: String = "", caption: String = "", parts: [Part] = [], created: Date = Date(), by: String? = nil, note: String? = nil) {
        (self.id, self.title, self.caption, self.parts, self.by, self.note) = (id, title, caption, parts, by, note)
        // In whole seconds, as the file has it, so a draft read back is equal to the one written.
        self.created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded(.down))
    }

    public static func newID() -> String { "post_" + IDGenerator.newSeed() }
    public var isDraft: Bool { parts.allSatisfy { $0.state == .draft } }
    public func caption(_ p: Part) -> String { p.caption ?? caption }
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
    public var caption: String?
    public var privacy: Privacy?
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
    public var finished: Date?

    public init(id: String = "part_" + IDGenerator.newSeed(), platform: Platform, account: String? = nil, file: String, caption: String? = nil, privacy: Privacy? = nil) {
        (self.id, self.platform, self.account, self.file, self.caption, self.privacy) = (id, platform, account, file, caption, privacy ?? platform.privacies.first)
    }
}

extension Platform {
    /// What can be chosen, the careful one first. Empty: the platform decides.
    public var privacies: [Privacy] { self == .youtube ? [.private, .unlisted, .public] : [] }
}

/// Drafts and the history of posts: one file each in `posts` in the settings
/// folder, so the app and a `bombilla stdio` never write over each other's.
public final class PostBook: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()

    public init(directory: URL) { folder = directory.appendingPathComponent("posts", isDirectory: true) }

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
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return lock.withLock { files.filter { $0.pathExtension == "json" }.compactMap { try? Self.decoder.decode(Post.self, from: Data(contentsOf: $0)) } }
            .sorted { ($0.created, $0.id) > ($1.created, $1.id) }
    }

    public func post(_ id: String) throws -> Post {
        let u = try url(id)
        return try lock.withLock {
            guard FileManager.default.fileExists(atPath: u.path) else { throw EditorError(.notFound, "no post \(id); post.list shows them") }
            return try Self.decoder.decode(Post.self, from: Data(contentsOf: u))
        }
    }

    /// Writes a draft. A post that was sent is history and stays as it is.
    public func save(draft: Post) throws {
        guard draft.isDraft else { throw EditorError(.conflict, "only a draft can be changed") }
        if let there = try? post(draft.id), !there.isDraft { throw EditorError(.conflict, "\(draft.id) was sent already; prepare a new post") }
        try write(draft)
    }

    public func discard(_ id: String) throws {
        guard try post(id).isDraft else { throw EditorError(.conflict, "\(id) was sent; the history keeps it") }
        try FileManager.default.removeItem(at: url(id))
    }

    func write(_ p: Post) throws {
        let u = try url(p.id)
        try lock.withLock {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Self.encoder.encode(p).write(to: u, options: .atomic)
        }
    }

    /// Changes one part of a post that was sent.
    func update(_ post: String, _ part: String, _ edit: (inout Part) -> Void) throws {
        let u = try url(post)
        try lock.withLock {
            var p = try Self.decoder.decode(Post.self, from: Data(contentsOf: u))
            guard let i = p.parts.firstIndex(where: { $0.id == part }) else { return }
            edit(&p.parts[i])
            try Self.encoder.encode(p).write(to: u, options: .atomic)
        }
    }

    /// Moves whenever a post is written or thrown away, by any program.
    public var stamp: Date? { (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date }
}
