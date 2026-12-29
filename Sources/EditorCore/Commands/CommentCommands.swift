/// A command that keeps who made it. The session fills `by` in, so nobody can
/// sign as someone else.
public protocol SignedCommand: EditorCommand {
    /// The agent's name; nil for the person at the window.
    var by: String? { get set }
}

func requireText(_ s: String, _ parameter: String) throws {
    guard s.contains(where: { !$0.isWhitespace }) else { throw EditorError.invalid("\(parameter) is empty", parameter: parameter) }
}

let byParameter = Parameter("by", .string, "Filled in for you: the name of the agent")

public struct AddComment: SignedCommand {
    public static let name = "comment.add"
    public static let spec = CommandSpec("Pin a comment to a moment or a stretch of the cut, such as a question for the person or something you want them to look at. It stays on what is shown there when the cut changes. comment_list shows all of them.", [
        Parameter("text", .string, "What to say", required: true),
        Parameter("time", .seconds, "Timeline time", required: true),
        Parameter("to", .seconds, "End of the stretch it is about; default a single moment"),
        Parameter("clip", .id, "The clip it is about, when several are on screen; default the main track's"),
        byParameter,
        Parameter("id", .id, "Id for the comment; one is made if omitted"),
    ])

    public var text: String
    public var time: Time
    public var to: Time?
    public var clip: EntityID?
    public var by: String?
    public var id: EntityID?

    public init(text: String, time: Time, to: Time? = nil, clip: EntityID? = nil, by: String? = nil, id: EntityID? = nil) {
        (self.text, self.time, self.to, self.clip, self.by, self.id) = (text, time, to, clip, by, id)
    }

    public mutating func prepare(in p: Project) throws {
        time = try p.snap(time, "time")
        to = try to.map { try p.snap($0, "to") }
        if let id { try requireUnusedID(id, in: p) } else { id = .random("comment") }
    }

    public func apply(to p: inout Project) throws {
        try requireText(text, "text")
        if let to, to < time { throw EditorError.invalid("to is before time", parameter: "to") }
        if let clip { _ = try p.locate(clip: clip) }
        var c = Comment(id: id!, time: time, duration: (to ?? time) - time, text: text, by: by)
        c.pin = p.pin(at: time, clip: clip)
        if let clip, c.pin == nil { throw EditorError.invalid("clip \(clip) is not on the timeline at \(time.seconds) s", parameter: "clip") }
        p.comments.append(c)
    }
}

public struct ReplyToComment: SignedCommand {
    public static let name = "comment.reply"
    public static let spec = CommandSpec("Answer a comment.", [
        Parameter("id", .id, "Comment id", required: true),
        Parameter("text", .string, "The answer", required: true),
        Parameter("resolve", .boolean, "Also mark it resolved; default no"),
        byParameter,
    ])

    public var id: EntityID
    public var text: String
    public var resolve: Bool?
    public var by: String?

    public init(id: EntityID, text: String, resolve: Bool? = nil, by: String? = nil) {
        (self.id, self.text, self.resolve, self.by) = (id, text, resolve, by)
    }

    public func apply(to p: inout Project) throws {
        try requireText(text, "text")
        let i = try p.commentIndex(id)
        p.comments[i].replies.append(.init(text: text, by: by))
        if resolve == true { p.comments[i].resolved = true }
    }
}

public struct UpdateComment: EditorCommand {
    public static let name = "comment.update"
    public static let spec = CommandSpec("Resolve or reopen a comment, change its text, or pin it to another moment.", [
        Parameter("id", .id, "Comment id", required: true),
        Parameter("resolved", .boolean, "true when it is dealt with, false to open it again"),
        Parameter("text", .string, "New text"),
        Parameter("time", .seconds, "New timeline time"),
        Parameter("duration", .seconds, "Length of the stretch it is about; 0 is a single moment"),
    ])

    public var id: EntityID
    public var resolved: Bool?
    public var text: String?
    public var time: Time?
    public var duration: Time?

    public init(id: EntityID, resolved: Bool? = nil, text: String? = nil, time: Time? = nil, duration: Time? = nil) {
        (self.id, self.resolved, self.text, self.time, self.duration) = (id, resolved, text, time, duration)
    }

    public mutating func prepare(in p: Project) throws {
        time = try time.map { try p.snap($0, "time") }
        duration = try duration.map { try p.snap($0, "duration") }
    }

    public func apply(to p: inout Project) throws {
        let i = try p.commentIndex(id)
        if let resolved { p.comments[i].resolved = resolved }
        if let text { try requireText(text, "text"); p.comments[i].text = text }
        if let duration { p.comments[i].duration = duration }
        if let time {
            p.comments[i].time = time
            p.comments[i].pin = p.pin(at: time)
        }
    }
}

public struct RemoveComments: EditorCommand {
    public static let name = "comment.remove"
    public static let spec = CommandSpec("Delete comments with their answers. To close one and keep it, resolve it.", [
        Parameter("ids", .array(.id), "Comment ids", required: true),
    ])

    public var ids: [EntityID]

    public init(ids: [EntityID]) { self.ids = ids }

    public func apply(to p: inout Project) throws {
        for id in ids { _ = try p.commentIndex(id) }
        p.comments.removeAll { ids.contains($0.id) }
    }
}
