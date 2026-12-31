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
public struct PasteClips: EditorCommand {
    public static let name = "clip.paste"
    public static let spec = CommandSpec("Put copied clips on the timeline with everything set on them: part of the file, sound, place, look, effects, keyframes and mask. They need not be there anymore, so this works after a cut and in another version of the edit. To copy clips that are there, clip.duplicate and clip.copyTo take ids.", [
        Parameter("clips", .array(.object), "[{\"track\", \"clip\"}] as ui.copy returns them: the track each goes on, and the whole clip. A clip whose id is taken gets a new one", required: true),
        Parameter("start", .seconds, "Where the earliest starts, the others keep their distance; default the starts the clips have"),
        Parameter("mode", .oneOf(PlacementMode.allCases.map(\.rawValue)), PlacementMode.explained),
        Parameter("looks", .array(.object), "Whole color looks the clips use, for a version that does not have them. One that is there stays as it is"),
    ])

    public var clips: [CopiedClip]
    public var start: Time?
    public var mode: PlacementMode?
    public var looks: [Look]?
    public var idSeed: String?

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
    }

    public func apply(to p: inout Project) throws {
        guard !clips.isEmpty else { throw EditorError.invalid("no clips to paste", parameter: "clips") }
        var q = p, ids = IDGenerator(seed: idSeed!), fx = IDGenerator(seed: idSeed! + "f")
        for l in looks ?? [] where !q.looks.contains(where: { $0.id == l.id }) && clips.contains(where: { $0.clip.look == l.id }) {
            let taken = q.allIDs
            guard !taken.contains(l.id), !l.picked.contains(where: { taken.contains($0.id) }) else { throw EditorError(.conflict, "look \(l.id) uses an id that is already taken", parameter: "looks") }
            try l.checkWhole()
            q.looks.append(l)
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
            try q.checkWhole(c, on: q.tracks[t].kind)
            placed[t, default: []].append(c)
        }
        for (t, some) in placed.sorted(by: { $0.key < $1.key }) { try q.tracks[t].put(some, mode ?? .place, ids: &ids) }
        p = q
    }
}

extension Project {
    /// A clip that comes in whole follows the same rules as one made step by
    /// step: whoever sends it may have written it by hand.
    func checkWhole(_ c: Clip, on kind: TrackKind) throws {
        func check(_ ok: Bool, _ what: String) throws { if !ok { throw EditorError.invalid("clip \(c.id): \(what)", parameter: "clips") } }
        let a = try asset(c.asset), frame = settings.frameRate.frameDuration
        try checkAsset(a, fits: kind)
        try check(c.start >= .zero, "it would start before 0 s")
        try check(c.duration >= frame, "it is shorter than one frame")
        // A clip may show the last frame of a file a little longer than it is.
        try check(c.sourceStart >= .zero && c.sourceDuration > .zero && c.sourceEnd <= a.info.duration + frame, "\(c.sourceStart.seconds)-\(c.sourceEnd.seconds) s is not inside \(a.name), which is \(a.info.duration.seconds) s long")
        try check((-60...24).contains(c.gainDB), "gainDB must be between -60 and 24")
        try check(c.fadeIn >= .zero && c.fadeOut >= .zero && c.fadeIn + c.fadeOut <= c.duration, "the fades are negative or longer than the clip")
        try check((0...1).contains(c.opacity), "opacity must be between 0 and 1")
        let t = c.transform
        try check((0.01...100).contains(t.scale) && t.x.isFinite && t.y.isFinite && t.rotation.isFinite, "scale must be between 0.01 and 100, and x, y and rotation numbers")
        try check([t.cropLeft, t.cropTop, t.cropRight, t.cropBottom].allSatisfy { (0..<1).contains($0) } && t.cropLeft + t.cropRight < 1 && t.cropTop + t.cropBottom < 1, "the crop leaves nothing of it")
        if let m = c.mask {
            try check((-4...5).contains(m.x) && (-4...5).contains(m.y) && (0.001...8).contains(m.width) && (0.001...8).contains(m.height) && (0...0.5).contains(m.radius) && (0...1).contains(m.feather), "the mask is outside what clip.setMask takes")
        }
        for e in c.effects {
            try check(e.kind == .filter || (e.duration ?? .zero) > .zero, "\(e.kind.rawValue) effects need a duration")
            try check(e.params.values.allSatisfy(\.isFinite), "effect values must be numbers")
        }
        for (name, ks) in c.keyframes {
            guard let property = KeyframeProperty(rawValue: name) else { throw EditorError.invalid("clip \(c.id): no property \(name) to animate", parameter: "clips") }
            try check(!ks.isEmpty && zip(ks, ks.dropFirst()).allSatisfy { $0.time < $1.time }, "keyframes of \(name) must be in order, each at its own time")
            try check(ks.allSatisfy { $0.value.isFinite && (property != .scale || $0.value > 0) && (property != .opacity || (0...1).contains($0.value)) }, "a keyframe of \(name) has a value it cannot hold")
        }
    }
}
