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
    public static let spec = CommandSpec(short: "add comment", badge: "Comment", "Comment on a plan card, or pin a comment to a moment or a stretch of the cut, such as a question for the person or something you want them to look at. It stays on what is shown there when the cut changes. comment_list shows all of them.", [
        Parameter("text", .string, "What to say", required: true),
        Parameter("time", .seconds, "Timeline time, required unless card is given"),
        Parameter("card", .id, "A plan card instead of a moment of the cut"),
        Parameter("to", .seconds, "End of the stretch it is about; default a single moment"),
        Parameter("clip", .id, "The clip it is about, when several are on screen; default the main track's"),
        byParameter,
        Parameter("id", .id, "Id for the comment; one is made if omitted"),
    ])

    public var text: String
    public var card: EntityID?
    public var time: Time?
    public var to: Time?
    public var clip: EntityID?
    public var by: String?
    public var id: EntityID?

    public init(text: String, card: EntityID? = nil, time: Time? = nil, to: Time? = nil, clip: EntityID? = nil, by: String? = nil, id: EntityID? = nil) {
        self.card = card
        (self.text, self.time, self.to, self.clip, self.by, self.id) = (text, time, to, clip, by, id)
    }

    public mutating func prepare(in p: Project) throws {
        time = try time.map { try p.snap($0, "time") }
        to = try to.map { try p.snap($0, "to") }
        if let id { try requireUnusedID(id, in: p) } else { id = .random("comment") }
    }

    public func apply(to p: inout Project) throws {
        try requireText(text, "text")
        if let card {
            guard time == nil, to == nil, clip == nil else { throw EditorError.invalid("give card without time, to or clip", parameter: "card") }
            let i = try p.cardIndex(card)
            p.plan[i].comments.append(Comment(id: id!, time: .zero, text: text, by: by))
            return
        }
        guard let time else { throw EditorError.invalid("give time on the cut or a plan card", parameter: "time") }
        if let to, to < time { throw EditorError.invalid("to is before time", parameter: "to") }
        if let clip { _ = try p.locate(clip: clip) }
        var c = Comment(id: id!, time: time, duration: (to ?? time) - time, text: text, by: by)
        c.pin = p.pin(at: time, clip: clip)
        if let clip, c.pin == nil { throw EditorError.invalid("clip \(clip) is not on the timeline at \(time.seconds) s", parameter: "clip") }
        p.comments.append(c)
    }
}

extension Project {
    /// Card discussions travel with the plan across versions. Cut comments stay
    /// in their own version and are the only ones with timeline positions.
    fileprivate func commentPath(_ id: EntityID) throws -> WritableKeyPath<Project, Comment> {
        for i in plan.indices {
            if let j = plan[i].comments.firstIndex(where: { $0.id == id }) { return \Project.plan[i].comments[j] }
        }
        let i = try commentIndex(id)
        return \Project.comments[i]
    }
}

public struct ReplyToComment: SignedCommand {
    public static let name = "comment.reply"
    public static let spec = CommandSpec(short: "reply to comment", badge: "Reply", "Answer a comment.", [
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
        let path = try p.commentPath(id)
        p[keyPath: path].replies.append(.init(text: text, by: by))
        if resolve == true { p[keyPath: path].resolved = true }
    }
}

public struct UpdateComment: EditorCommand {
    public static let name = "comment.update"
    public static let spec = CommandSpec(short: "update comment", badge: "Comment", "Resolve or reopen a comment, change its text, or pin it to another moment.", [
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
        let path = try p.commentPath(id)
        if time != nil || duration != nil { _ = try p.commentIndex(id) }
        if let resolved { p[keyPath: path].resolved = resolved }
        if let text { try requireText(text, "text"); p[keyPath: path].text = text }
        if let duration { p[keyPath: path].duration = duration }
        if let time {
            p[keyPath: path].time = time
            p[keyPath: path].pin = p.pin(at: time)
        }
    }
}

public struct RemoveComments: EditorCommand {
    public static let name = "comment.remove"
    public static let spec = CommandSpec(short: "delete comment", badge: "Comment", "Delete comments with their answers. To close one and keep it, resolve it.", [
        Parameter("ids", .array(.id), "Comment ids", required: true),
    ])

    public var ids: [EntityID]

    public init(ids: [EntityID]) { self.ids = ids }

    public func apply(to p: inout Project) throws {
        for id in ids { _ = try p.commentPath(id) }
        for i in p.plan.indices { p.plan[i].comments.removeAll { ids.contains($0.id) } }
        p.comments.removeAll { ids.contains($0.id) }
    }
}
