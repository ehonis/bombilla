import EditorCore
import Foundation

/// Who makes a change: the person at the window, or an agent over MCP.
public struct Author: Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case person, agent }

    public var kind: Kind
    /// What the agent calls itself, for example "claude-code".
    public var name: String?
    /// Tells two connections of the same agent apart. Not saved.
    public var id: String

    public init(kind: Kind, name: String? = nil, id: String) {
        self.kind = kind
        self.name = name
        self.id = id
    }

    public static let person = Author(kind: .person, id: "person")
}

/// Who is calling, and which state of the project they know. Everything a
/// tool does runs inside it, so no tool has to pass it on.
public struct EditContext: Sendable {
    public var author: Author
    /// The last revision this caller has seen. A change by someone else after
    /// it makes the caller's edits stale. Nil: not checked (the person sees
    /// the window).
    public var seen: Int?
    /// The project a person acted in. A tool that finds another one open by then changes nothing.
    /// Nil: whichever is open.
    public var session: EditorSession?
    /// What lies on a shot goes with it, without the command asking for it:
    /// the switch on the timeline's bar, for edits by hand in the window.
    public var follows = false
    /// The film the person saw when they made the edit. Nil: whichever is open.
    public var film: Film?
    /// What has to hold for the cut and the preset that a tool is about to work with, as it takes them.
    public var check: (@Sendable (Project, ExportPreset?) throws -> Void)?

    /// A film as it stands in the window: which project, and which version of
    /// it. Two versions, or two copies of a project, have clips of the same ids.
    public struct Film: Sendable, Equatable {
        /// `EditorSession.instanceID`.
        public var session: UUID
        public var version: EntityID

        public init(_ session: EditorSession, _ p: Project) { (self.session, version) = (session.instanceID, p.version ?? p.id) }
    }

    public init(author: Author, seen: Int? = nil, follows: Bool = false) {
        self.author = author
        self.seen = seen
        self.follows = follows
    }

    @TaskLocal public static var current = EditContext(author: .person)

    /// Runs `body` as the same author without the check for unseen changes:
    /// for an edit that only records what already happened on disk.
    public static func recording<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        try await $current.withValue(EditContext(author: current.author), operation: body)
    }
}

/// What an agent did in one go: its steps on top of the undo history, which
/// the person sees highlighted and takes back together.
public struct AgentRun: Sendable, Equatable {
    /// The revision of its first step; names the run.
    public var id: Int
    public var agent: String?
    /// What the agent said it was doing (edit.begin).
    public var title: String?
    public var steps: Int
    /// Clips it added or changed. Clips that only slid along are not in it.
    public var clips: Set<EntityID>
    public var removed: Int
}
