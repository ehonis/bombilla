import UniformTypeIdentifiers

private let cardFields = [
    Parameter("shot", .string, "Shot type, for example wide, medium, close-up, detail, overhead; any words"),
    Parameter("camera", .string, "Angle, movement, lens, frame rate; any words"),
    Parameter("length", .seconds, "Target length in the cut; 0 leaves it open"),
    Parameter("feel", .string, "How it should feel"),
    Parameter("notes", .string, "Anything else worth knowing on the day"),
    Parameter("mustHave", .boolean, "Whether the film does not work without it"),
]

public struct AddCard: SignedCommand {
    public static let name = "plan.add"
    public static let spec = CommandSpec(short: "add plan card", badge: "Plan", "Add a card to the plan: one shot the film needs. A project can start as a plan with no footage; use batch_apply for a whole plan at once. Give suggest to propose a card the person has not asked for, such as a good clip nobody planned: it waits in the plan until they take it (attach the clip with plan_attach).", [
        Parameter("what", .string, "What happens in the shot", required: true),
    ] + cardFields + [
        Parameter("index", .integer, "Place in the plan, 0 is first; default the end"),
        Parameter("suggest", .string, "Only propose it: why it should be in the film"),
        byParameter,
        Parameter("id", .id, "Id for the card; one is made if omitted"),
    ])

    public var what: String
    public var shot: String?
    public var camera: String?
    public var length: Time?
    public var feel: String?
    public var notes: String?
    public var mustHave: Bool?
    public var index: Int?
    public var suggest: String?
    public var by: String?
    public var id: EntityID?

    public init(what: String, shot: String? = nil, camera: String? = nil, length: Time? = nil, feel: String? = nil, notes: String? = nil,
                mustHave: Bool? = nil, index: Int? = nil, suggest: String? = nil, by: String? = nil, id: EntityID? = nil) {
        (self.what, self.shot, self.camera, self.length, self.feel, self.notes) = (what, shot, camera, length, feel, notes)
        (self.mustHave, self.index, self.suggest, self.by, self.id) = (mustHave, index, suggest, by, id)
    }

    public mutating func prepare(in p: Project) throws {
        if let id { try requireUnusedID(id, in: p) } else { id = .random("card") }
    }

    public func apply(to p: inout Project) throws {
        let i = index ?? p.plan.count
        guard (0...p.plan.count).contains(i) else { throw EditorError.invalid("index is 0 to \(p.plan.count)", parameter: "index") }
        var card = PlanCard(id: id!, what: what)
        (card.suggested, card.by) = (suggest, by)
        p.plan.insert(card, at: i)
        try UpdateCard(id: id!, shot: shot, camera: camera, length: length, feel: feel, notes: notes, mustHave: mustHave).apply(to: &p)
    }
}

public struct SetPlanTarget: EditorCommand {
    public static let name = "plan.target"
    public static let spec = CommandSpec(short: "set plan target", badge: "Plan", "Set the target duration for the whole film. The cut and card lengths stay as they are.", [
        Parameter("length", .seconds, "Target in seconds, or 0 to clear it", required: true),
    ])

    public var length: Time
    public init(length: Time) { self.length = length }

    public func apply(to p: inout Project) throws {
        guard length >= .zero, length.seconds <= Time.maxTimelineSeconds else {
            throw EditorError.invalid("give a positive film length in seconds or 0 to clear it", parameter: "length")
        }
        p.planTarget = length == .zero ? nil : length
    }
}

public struct UpdateCard: EditorCommand {
    public static let name = "plan.update"
    public static let spec = CommandSpec(short: "update plan card", badge: "Plan", "Change a card of the plan. Only the given fields change.", [
        Parameter("id", .id, "Card id", required: true),
        Parameter("what", .string, "What happens in the shot"),
        Parameter("shotOnDay", .boolean, "Tick or untick this shot on the filming checklist, independently of footage"),
        Parameter("reference", .string, "Absolute path to a storyboard picture, or an empty string to clear it"),
    ] + cardFields)

    public var id: EntityID
    public var what: String?
    public var shot: String?
    public var camera: String?
    public var length: Time?
    public var feel: String?
    public var notes: String?
    public var mustHave: Bool?

    public var shotOnDay: Bool?
    public var reference: String?

    public init(id: EntityID, what: String? = nil, shot: String? = nil, camera: String? = nil, length: Time? = nil, feel: String? = nil,
                notes: String? = nil, mustHave: Bool? = nil, shotOnDay: Bool? = nil, reference: String? = nil) {
        (self.shotOnDay, self.reference) = (shotOnDay, reference)
        (self.id, self.what, self.shot, self.camera) = (id, what, shot, camera)
        (self.length, self.feel, self.notes, self.mustHave) = (length, feel, notes, mustHave)
    }

    public mutating func prepare(in p: Project) throws {
        if let reference, !reference.isEmpty {
            let ext = reference.split(separator: ".").last.map(String.init) ?? ""
            guard UTType(filenameExtension: ext)?.conforms(to: .image) == true else {
                throw EditorError.invalid("give a picture such as a JPEG, PNG or HEIC file, or an empty string to clear it", parameter: "reference")
            }
        }
    }

    public func apply(to p: inout Project) throws {
        let i = try p.cardIndex(id)
        var c = p.plan[i]
        if let what { c.what = what }
        if let shot { c.shot = shot }
        if let camera { c.camera = camera }
        if let length { c.length = length == .zero ? nil : length }
        if let feel { c.feel = feel }
        if let notes { c.notes = notes }
        if let mustHave { c.mustHave = mustHave }
        if let shotOnDay { c.shotOnDay = shotOnDay }
        if let reference {
            guard reference.isEmpty || reference.hasPrefix("/") else {
                throw EditorError.invalid("give the full path to a picture or an empty string", parameter: "reference")
            }
            c.reference = reference.isEmpty ? nil : reference
        }
        try c.validate()
        p.plan[i] = c
    }
}

public struct MoveCard: EditorCommand {
    public static let name = "plan.move"
    public static let spec = CommandSpec(short: "move plan card", badge: "Plan", "Move a card to another place in the plan. The cut does not change.", [
        Parameter("id", .id, "Card id", required: true),
        Parameter("index", .integer, "Its new place, 0 is first", required: true),
    ])

    public var id: EntityID
    public var index: Int

    public init(id: EntityID, index: Int) { (self.id, self.index) = (id, index) }

    public func apply(to p: inout Project) throws {
        let i = try p.cardIndex(id)
        guard p.plan.indices.contains(index) else { throw EditorError.invalid("index is 0 to \(p.plan.count - 1)", parameter: "index") }
        p.plan.insert(p.plan.remove(at: i), at: index)
    }
}

public struct RemoveCards: EditorCommand {
    public static let name = "plan.remove"
    public static let spec = CommandSpec(short: "remove plan card", badge: "Plan", "Remove cards from the plan, also to turn down a suggested one. Their clips stay in the cut.", [
        Parameter("ids", .array(.id), "Card ids", required: true),
    ])

    public var ids: [EntityID]

    public init(ids: [EntityID]) { self.ids = ids }

    public func apply(to p: inout Project) throws {
        for id in ids { _ = try p.cardIndex(id) }
        let gone = Set(ids)
        p.plan.removeAll { gone.contains($0.id) }
        func clear(_ tracks: inout [Track]) {
            for t in tracks.indices {
                for c in tracks[t].clips.indices where tracks[t].clips[c].card.map(gone.contains) == true { tracks[t].clips[c].card = nil }
            }
        }
        clear(&p.tracks)
        for v in p.versions.indices { clear(&p.versions[v].state.tracks) }
    }
}

public struct AttachToCard: SignedCommand {
    public static let name = "plan.attach"
    public static let spec = CommandSpec(short: "attach footage", badge: "Plan", "Attach footage to a card: clips of the timeline, or part of a media file that is not in the cut yet. A clip cut from attached footage belongs to the card by itself. Give suggest when you think it fits but the person should decide: it then waits on the card with your reason.", [
        Parameter("card", .id, "Card id", required: true),
        Parameter("clips", .array(.id), "Timeline clips"),
        Parameter("media", .id, "A media file"),
        Parameter("take", .id, "Change the range of an existing take instead of attaching new footage. Give from and/or to."),
        Parameter("from", .seconds, "Where the part of the media file starts, in file time; default its start"),
        Parameter("to", .seconds, "Where it ends; default its end"),
        Parameter("suggest", .string, "Only propose it: why it fits"),
        byParameter,
    ])

    public var card: EntityID
    public var clips: [EntityID]?
    public var media: EntityID?
    public var take: EntityID?
    public var from: Time?
    public var to: Time?
    public var suggest: String?
    public var by: String?
    public var idSeed: String?

    public init(card: EntityID, clips: [EntityID]? = nil, media: EntityID? = nil, take: EntityID? = nil, from: Time? = nil, to: Time? = nil, suggest: String? = nil, by: String? = nil) {
        self.take = take
        (self.card, self.clips, self.media, self.from, self.to, self.suggest, self.by) = (card, clips, media, from, to, suggest, by)
    }

    public mutating func prepare(in p: Project) throws { idSeed = idSeed ?? IDGenerator.newSeed() }

    public func apply(to p: inout Project) throws {
        let i = try p.cardIndex(card)
        if let id = self.take {
            guard clips == nil, media == nil, suggest == nil, from != nil || to != nil else {
                throw EditorError.invalid("give take with from or to alone to change its range", parameter: "take")
            }
            guard let j = p.plan[i].takes.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("take on card \(card)", id) }
            var t = p.plan[i].takes[j]
            t.from = from ?? t.from
            t.to = to ?? t.to
            let length = try p.asset(t.asset).info.duration
            guard t.from >= .zero, t.from < t.to, t.to <= length + Time(ticks: 1) else {
                throw EditorError.invalid("give an in before the out, between 0 and \(length.seconds) s", parameter: "to")
            }
            p.plan[i].takes[j] = t
            return
        }
        guard clips?.isEmpty == false || media != nil else { throw EditorError.invalid("give clips, media or take", parameter: "clips") }
        var gen = IDGenerator(seed: idSeed!)
        func take(_ asset: EntityID, _ from: Time, _ to: Time) {
            var takes = p.plan[i].takes
            let same = { (t: PlanCard.Take) in t.asset == asset && t.from <= from && to <= t.to }
            if suggest == nil {
                // Taking part of what was suggested settles the suggestion.
                takes.removeAll { $0.suggested != nil && $0.asset == asset && $0.from < to && from < $0.to }
                if takes.contains(where: same) { p.plan[i].takes = takes; return }
            }
            takes.append(.init(id: gen.next("take"), asset: asset, from: from, to: to, suggested: suggest, by: suggest == nil ? nil : by))
            p.plan[i].takes = takes
        }
        for id in clips ?? [] {
            let (t, c) = try p.locate(clip: id)
            let clip = p.tracks[t].clips[c]
            if suggest == nil { p.tracks[t].clips[c].card = card }
            take(clip.asset, clip.sourceStart, clip.sourceEnd)
        }
        if let media {
            let length = try p.asset(media).info.duration
            let a = from ?? .zero, b = to ?? length
            guard a.ticks >= 0, a < b, b <= length + Time(ticks: 1) else {
                throw EditorError.invalid("from and to must be a part of the file, 0 to \(length.seconds) s", parameter: "to")
            }
            take(media, a, b)
        }
        try p.plan[i].validate()
    }
}

public struct DetachFromCard: EditorCommand {
    public static let name = "plan.detach"
    public static let spec = CommandSpec(short: "detach footage", badge: "Plan", "Take footage off a card, also to turn down a suggested take. The clips stay in the cut.", [
        Parameter("card", .id, "Card id", required: true),
        Parameter("clips", .array(.id), "Timeline clips to take off"),
        Parameter("takes", .array(.id), "Takes to take off"),
    ])

    public var card: EntityID
    public var clips: [EntityID]?
    public var takes: [EntityID]?

    public init(card: EntityID, clips: [EntityID]? = nil, takes: [EntityID]? = nil) { (self.card, self.clips, self.takes) = (card, clips, takes) }

    public func apply(to p: inout Project) throws {
        let i = try p.cardIndex(card)
        guard clips?.isEmpty == false || takes?.isEmpty == false else { throw EditorError.invalid("give clips or takes", parameter: "takes") }
        var files = Set<EntityID>()
        for id in takes ?? [] {
            guard let k = p.plan[i].takes.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("take on card \(card)", id) }
            files.insert(p.plan[i].takes.remove(at: k).asset)
        }
        for id in clips ?? [] {
            let (t, c) = try p.locate(clip: id)
            let clip = p.tracks[t].clips[c]
            if clip.card == card { p.tracks[t].clips[c].card = nil }
            // A take of the same moment would claim the clip again.
            p.plan[i].takes.removeAll {
                guard $0.asset == clip.asset, $0.from < clip.sourceEnd, clip.sourceStart < $0.to else { return false }
                files.insert($0.asset)
                return true
            }
        }
        guard !files.isEmpty else { return }
        // A take may have been remarked since it was attached. Only the
        // remaining takes can tell us which clips still belong to this card.
        let kept = p.plan[i].takes.filter { $0.suggested == nil }
        func clear(_ tracks: inout [Track]) {
            for t in tracks.indices {
                for c in tracks[t].clips.indices {
                    let clip = tracks[t].clips[c]
                    guard clip.card == card, files.contains(clip.asset) else { continue }
                    if !kept.contains(where: { $0.covers(clip) }) { tracks[t].clips[c].card = nil }
                }
            }
        }
        clear(&p.tracks)
        for v in p.versions.indices { clear(&p.versions[v].state.tracks) }
    }
}

public struct AcceptSuggestion: EditorCommand {
    public static let name = "plan.accept"
    public static let spec = CommandSpec(short: "accept suggestion", badge: "Plan", "Take a suggested card into the plan, or a suggested take onto its card. This is the person's decision; do it only when they said yes.", [
        Parameter("id", .id, "Id of the suggested card or take", required: true),
    ])

    public var id: EntityID

    public init(id: EntityID) { self.id = id }

    public func apply(to p: inout Project) throws {
        for i in p.plan.indices {
            if p.plan[i].id == id, p.plan[i].suggested != nil {
                p.plan[i].suggested = nil
                for t in p.plan[i].takes.indices { p.plan[i].takes[t].suggested = nil }
                return
            }
            if let t = p.plan[i].takes.firstIndex(where: { $0.id == id && $0.suggested != nil }) {
                p.plan[i].takes[t].suggested = nil
                return
            }
        }
        throw EditorError.notFound("suggested card or take", id)
    }
}
