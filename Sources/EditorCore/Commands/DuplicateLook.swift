/// A way out of a shared look: the copy has every value of the first one, and
/// changing it leaves the clips that keep the first one alone.
public struct DuplicateLook: EditorCommand {
    public static let name = "look.duplicate"
    public static let spec = CommandSpec(short: "separate look", badge: "Grade",
        "Copy a whole look, its LUT and picked colors included, and use the copy on the given clips. For a clip that shares its look with others and is to change alone.", [
            Parameter("look", .id, "Look id", required: true),
            Parameter("clips", .array(.id), "Clips that use the copy; omit to only make it"),
            Parameter("name", .string, "Name of the copy; default the look's name"),
            Parameter("id", .id, "Id for the copy; one is made if omitted"),
        ])

    public var look: EntityID
    public var clips: [EntityID]?
    public var name: String?
    public var id: EntityID?

    public init(look: EntityID, clips: [EntityID]? = nil, name: String? = nil, id: EntityID? = nil) {
        self.look = look
        self.clips = clips
        self.name = name
        self.id = id
    }

    public mutating func prepare(in p: Project) throws {
        if let id { try requireUnusedID(id, in: p) } else { id = .random("look") }
        try p.ensureUnlocked(clips: clips ?? [])
    }

    public func apply(to p: inout Project) throws {
        guard let id else { throw EditorError.invalid("look.duplicate needs an id for the copy", parameter: "id") }
        let now = p
        try p.addLook(p.looks[try p.lookIndex(look)].copy(id, name: name), taken: now.containsID)
        if let clips, !clips.isEmpty { try AssignLook(look: id, clips: clips).apply(to: &p) }
    }
}

extension Look {
    /// The same look under another id. Ids are unique in a project, so its
    /// picked colors get new ones too: made from the copy's, so that a replay
    /// makes the same ones.
    public func copy(_ id: EntityID, name: String? = nil) -> Look {
        var l = self
        l.id = id
        if let name { l.name = name }
        for i in l.picked.indices { l.picked[i].id = EntityID("\(id.raw)_color\(i + 1)") }
        return l
    }
}
