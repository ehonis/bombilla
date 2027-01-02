/// A clip as it was copied, with the track it was on. It holds everything, so
/// it can be pasted after the original is gone, or in another version.
public struct CopiedClip: Codable, Equatable, Sendable {
    public var track: EntityID
    public var clip: Clip

    public init(track: EntityID, clip: Clip) { (self.track, self.clip) = (track, clip) }
}

/// Puts whole clips on the timeline: paste, duplicate and a drag that copies.
/// What each clip refers to and this version no longer has is left out (its
/// marker, its card) or brought along (`looks`).
public struct PasteClips: FollowsShots {
    public static let name = "clip.paste"
    public static let spec = CommandSpec(short: "paste clips", badge: "Paste", "Put copied clips on the timeline with everything set on them: part of the file, sound, place, look, effects, keyframes and mask. They need not be there anymore, so this works after a cut and in another version of the edit. To copy clips that are there, clip.duplicate and clip.copyTo take ids.", [
        Parameter("clips", .array(.object), "[{\"track\", \"clip\"}] as ui.copy returns them: the track each goes on, and the whole clip. A clip whose id is taken gets a new one", required: true),
        Parameter("start", .seconds, "Where the earliest starts, the others keep their distance; default the starts the clips have"),
        Parameter("mode", .oneOf(PlacementMode.allCases.map(\.rawValue)), PlacementMode.explained),
        Parameter("looks", .array(.object), "Whole color looks the clips use, for a version that does not have them. One that is there stays as it is, also when its values differ"),
        followParameter,
    ])

    public var clips: [CopiedClip]
    public var start: Time?
    public var mode: PlacementMode?
    public var looks: [Look]?
    public var idSeed: String?
    public var follow: Follow?

    public var own: Set<EntityID> { Set(clips.map(\.clip.id)) }
    public var lands: Bool { true }
    public var pushes: Bool { mode == .push }

    public init(clips: [CopiedClip], start: Time? = nil, mode: PlacementMode? = nil, looks: [Look]? = nil) {
        (self.clips, self.start, self.mode, self.looks) = (clips, start, mode, looks)
    }

    public mutating func prepare(in p: Project) throws {
        idSeed = idSeed ?? IDGenerator.newSeed()
        start = try start.map { try p.snap($0, "start") }
        // Not the seed the pieces of a cut are named from.
        var gen = IDGenerator(seed: idSeed! + "p"), taken = p.allIDs
        let by = start.flatMap { at in clips.map(\.clip.start).min().map { at - $0 } } ?? .zero
        for i in clips.indices {
            // Both ends on the frames of this version, so clips that touch still do.
            var c = clips[i].clip
            // Before the ends go to whole frames, which would hide it.
            guard c.duration > .zero else { throw EditorError.invalid("clip \(c.id): duration must be above 0", parameter: "clips") }
            // Twice what clip.setSpeed takes: at speed 100 a clip of a frame or
            // two reads up to that once its length is in whole frames. There is
            // no slowest: a freeze frame is one frame of the file, stretched.
            guard c.speed <= 200 else {
                throw EditorError.invalid("clip \(c.id): \(c.sourceDuration.seconds) s of the file in \(c.duration.seconds) s is a speed of \(c.speed.rounded()), and 100 is the most; make duration longer or sourceDuration shorter", parameter: "clips")
            }
            let from = try p.snap(c.start + by, "start"), to = try p.snap(c.end + by, "start")
            (c.start, c.duration) = (from, Time.max(to - from, p.settings.frameRate.frameDuration))
            if !taken.insert(c.id).inserted {
                c.id = gen.next("clip")
                taken.insert(c.id)
            }
            clips[i].clip = c
        }
        // The clips say it now.
        start = nil
        try takeAlong(in: p)
    }

    public func edit(_ p: inout Project) throws {
        guard !clips.isEmpty else { throw EditorError.invalid("no clips to paste", parameter: "clips") }
        var q = p, ids = IDGenerator(seed: idSeed!), fx = IDGenerator(seed: idSeed! + "f")
        for l in looks ?? [] where !q.looks.contains(where: { $0.id == l.id }) && clips.contains(where: { $0.clip.look == l.id }) {
            // Another version may well have it: that is where it comes from.
            let taken = q.allIDs
            do { try q.addLook(l, taken: taken.contains) } catch var e as EditorError {
                (e.message, e.parameter) = ("look \(l.id): \(e.message)", "looks")
                throw e
            }
        }
        let markers = Set(q.markers.map(\.id)), cards = Set(q.plan.map(\.id)), known = Set(q.looks.map(\.id))
        var placed: [Int: [Clip]] = [:], new = Set<EntityID>()
        let taken = q.allIDs
        for piece in clips {
            let t = try q.trackIndex(piece.track)
            try q.tracks[t].ensureUnlocked()
            var c = piece.clip
            guard !taken.contains(c.id), new.insert(c.id).inserted else { throw EditorError(.conflict, "id \(c.id) is already used", parameter: "clips") }
            try checkNewID(c.id)
            if let m = c.anchor, !markers.contains(m) { c.anchor = nil }
            if let k = c.card, !cards.contains(k) { c.card = nil }
            if let l = c.look, !known.contains(l) { c.look = nil }
            c.renewEffectIDs(&fx)
            c.fitFades()
            try q.checkWhole(c, on: q.tracks[t])
            placed[t, default: []].append(c)
        }
        for (t, some) in placed.sorted(by: { $0.key < $1.key }) { try q.tracks[t].put(some, mode ?? .place, ids: &ids) }
        p = q
    }
}
