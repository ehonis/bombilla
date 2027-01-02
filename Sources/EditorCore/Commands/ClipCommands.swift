public enum PlacementMode: String, Codable, Sendable, CaseIterable {
    /// Use free space only; fail if the clip would overlap another.
    case place
    /// Push later clips on the track to make room.
    case insert
    /// Make room with no cut: clips in the way move later whole, each only as
    /// far as it must, so a clip that is not in the way keeps its time.
    case push
    /// Cut away what lies under the clip. Nothing else moves.
    case overwrite

    /// What a tool says about it.
    static let explained = "place (default): free space only. push: clips in the way move later, whole, and only as far as needed. insert: split a clip at the start and push every later clip by the new clip's length. overwrite: cut away what lies underneath, nothing moves"
}

extension Project {
    /// Checks that an asset can be shown on a track of this kind.
    func checkAsset(_ a: MediaAsset, fits kind: TrackKind) throws {
        switch kind {
        case .main, .overlay:
            if a.info.video == nil { throw EditorError.invalid("media \(a.id) has no picture and cannot go on a \(kind.rawValue) track") }
        case .audio:
            if a.info.audio == nil { throw EditorError.invalid("media \(a.id) has no sound and cannot go on an audio track") }
        }
    }

    /// Checks that a source range lies inside an asset.
    func checkSource(_ start: Time, _ duration: Time, in a: MediaAsset) throws {
        guard start.ticks >= 0 else { throw EditorError.invalid("sourceStart must not be negative", parameter: "sourceStart") }
        guard duration.ticks > 0 else { throw EditorError.invalid("the source range is empty", parameter: "sourceDuration") }
        if start + duration > a.info.duration + Time(ticks: 1) {
            throw EditorError.invalid("source range \(start.seconds)-\((start + duration).seconds) s is past the end of media \(a.id) (\(a.info.duration.seconds) s)")
        }
    }
}

public struct AddClip: FollowsShots {
    public static let name = "clip.add"
    public static let spec = CommandSpec(short: "add clip", badge: "Place", "Place part of a media file on a track.", [
        Parameter("track", .id, "Track id", required: true),
        Parameter("asset", .id, "Media asset id", required: true),
        Parameter("start", .seconds, "Timeline time; default is the end of the track"),
        Parameter("sourceStart", .seconds, "Where in the file the clip begins; default 0"),
        Parameter("sourceDuration", .seconds, "How much of the file to use; default the rest of it"),
        Parameter("speed", .number, "Playback speed, 1 is normal; default 1"),
        Parameter("mode", .oneOf(PlacementMode.allCases.map(\.rawValue)), PlacementMode.explained),
        Parameter("id", .id, "Id for the new clip; one is made if omitted"),
        followParameter,
    ])

    public var track: EntityID
    public var asset: EntityID
    public var start: Time?
    public var sourceStart: Time?
    public var sourceDuration: Time?
    public var speed: Double?
    public var mode: PlacementMode?
    public var id: EntityID?
    public var idSeed: String?
    public var follow: Follow?

    public var own: Set<EntityID> { Set([id].compactMap { $0 }) }
    public var lands: Bool { true }
    public var pushes: Bool { mode == .push }

    public init(track: EntityID, asset: EntityID, start: Time? = nil, sourceStart: Time? = nil,
                sourceDuration: Time? = nil, speed: Double? = nil, mode: PlacementMode? = nil, id: EntityID? = nil) {
        self.track = track
        self.asset = asset
        self.start = start
        self.sourceStart = sourceStart
        self.sourceDuration = sourceDuration
        self.speed = speed
        self.mode = mode
        self.id = id
    }

    public mutating func prepare(in p: Project) throws {
        let t = p.tracks[try p.trackIndex(track)]
        start = try p.snap(start ?? t.end, "start")
        if let id { try requireUnusedID(id, in: p) } else { id = .random("clip") }
        idSeed = idSeed ?? IDGenerator.newSeed()
        try takeAlong(in: p)
    }

    public func edit(_ p: inout Project) throws {
        let ti = try p.trackIndex(track)
        try p.tracks[ti].ensureUnlocked()
        let a = try p.asset(asset)
        try p.checkAsset(a, fits: p.tracks[ti].kind)
        let s = speed ?? 1
        try ClipLimits.speed(s)
        let srcStart = sourceStart ?? .zero
        let srcDur = sourceDuration ?? (a.isImage ? Time(seconds: MediaAsset.stillDefaultSeconds) : a.info.duration - srcStart)
        try p.checkSource(srcStart, srcDur, in: a)
        let duration = Time(ticks: Int64((Double(srcDur.ticks) / s).rounded())).snapped(to: p.settings.frameRate)
        guard duration.ticks > 0 else { throw EditorError.invalid("the clip would be shorter than one frame") }
        let clip = Clip(id: id!, asset: asset, start: start!, duration: duration,
                        sourceStart: srcStart, sourceDuration: srcDur)
        var ids = IDGenerator(seed: idSeed!)
        try p.tracks[ti].put([clip], mode ?? .place, ids: &ids)
    }
}

public struct MoveClip: FollowsShots {
    public static let name = "clip.move"
    public static let spec = CommandSpec(short: "move clip", badge: "Move", "Move a clip, or several that keep their distances, to another time or track.", [
        Parameter("id", .id, "Clip id", required: true),
        Parameter("start", .seconds, "New timeline start", required: true),
        Parameter("track", .id, "Target track; default the clip's own track"),
        Parameter("mode", .oneOf(PlacementMode.allCases.map(\.rawValue)), PlacementMode.explained),
        Parameter("along", .array(.id), "More clips that keep their distance to it. In push mode the group takes the nearest common gap. On Main the clips go side by side at a cut, and other tracks make room if necessary. Those on its track go to the target track with it, the others stay on theirs"),
        Parameter("starts", .array(.seconds), "Starts of their own for the clips in along, in the same order, instead of keeping the distance"),
        Parameter("ripple", .boolean, "Close the gap the clip leaves behind; default true when it leaves the main track for another, else false. With along, only the main track closes. To change the order of clips use clip.reorder"),
        followParameter,
    ])

    public var id: EntityID
    public var start: Time
    public var track: EntityID?
    public var mode: PlacementMode?
    public var along: [EntityID]?
    public var starts: [Time]?
    public var ripple: Bool?
    public var idSeed: String?
    public var follow: Follow?

    public var own: Set<EntityID> { Set([id] + (along ?? [])) }
    public var lands: Bool { true }
    public var pushes: Bool { mode == .push }

    public init(id: EntityID, start: Time, track: EntityID? = nil, mode: PlacementMode? = nil, along: [EntityID]? = nil, starts: [Time]? = nil, ripple: Bool? = nil) {
        self.along = along
        self.starts = starts
        self.ripple = ripple
        self.id = id
        self.start = start
        self.track = track
        self.mode = mode
    }

    public mutating func prepare(in p: Project) throws {
        start = try p.snap(start, "start")
        starts = try starts?.map { try p.snap($0, "starts") }
        idSeed = idSeed ?? IDGenerator.newSeed()
        // Decided once and stored, so an older journal keeps its meaning.
        if ripple == nil, let (ti, _) = try? p.locate(clip: id), p.tracks[ti].kind == .main, let track, track != p.tracks[ti].id { ripple = true }
        try prepareGroup(in: p)
        try takeAlong(in: p)
    }

    public func edit(_ p: inout Project) throws {
        let (own, ci) = try p.locate(clip: id)
        let by = start - p.tracks[own].clips[ci].start
        let target = try track.map { try p.trackIndex($0) } ?? own
        let moving = Set([id] + (along ?? []))
        if let starts, starts.count != along?.count { throw EditorError.invalid("starts needs one time for each clip in along", parameter: "starts") }
        let set = Dictionary(zip(along ?? [], starts ?? []), uniquingKeysWith: { a, _ in a })
        // The track each clip goes to, and the clip as it will be there.
        var placed: [Int: [Clip]] = [:], left = Set<Int>()
        for m in moving {
            let (t, c) = try p.locate(clip: m)
            try p.tracks[t].ensureUnlocked()
            var clip = p.tracks[t].clips[c]
            clip.start = m == id ? start : set[m] ?? clip.start + by
            guard clip.start >= .zero else { throw EditorError.invalid("clip \(m) would start before 0 s", parameter: "start") }
            let to = t == own ? target : t
            try p.checkAsset(try p.asset(clip.asset), fits: p.tracks[to].kind)
            placed[to, default: []].append(clip)
            left.insert(t)
        }
        for t in left { p.tracks[t].remove(moving, ripple: ripple ?? false && (p.tracks[t].kind == .main || t == own && moving.count == 1)) }
        var ids = IDGenerator(seed: idSeed!)
        for (t, clips) in placed.sorted(by: { $0.key < $1.key }) {
            try p.tracks[t].ensureUnlocked()
            try p.tracks[t].put(clips, mode ?? .place, ids: &ids)
        }
    }
}

/// How a trim treats the other clips on the track.
public enum TrimMode: String, Codable, Sendable, CaseIterable {
    /// Nothing else moves; the trim fails when it would run into a neighbor.
    case place
    /// The rest of the track follows, so a clip grows or shrinks with no gap
    /// and no overlap. The clip keeps its start on the timeline.
    case ripple
    /// The cut between two clips that touch moves: one gets longer, the other shorter.
    case roll
}

public struct TrimClip: FollowsShots {
    public enum Edge: String, Codable, Sendable, CaseIterable { case start, end }

    public static let name = "clip.trim"
    public static let spec = CommandSpec(short: "trim clip", badge: "Trim", "Trim or extend a clip at its start or end, to a time or by an amount. Extending shows more of the file, when there is more. ripple pushes or pulls the later clips on the track, so use it to make a clip longer in a full track; roll moves the cut between two touching clips. Speed is kept.", [
        Parameter("id", .id, "Clip id", required: true),
        Parameter("edge", .oneOf(Edge.allCases.map(\.rawValue)), "start or end", required: true),
        Parameter("time", .seconds, "Timeline time for that edge (as the timeline is now). Give time or by"),
        Parameter("by", .seconds, "Move the edge by this much; negative is earlier. At the end positive makes the clip longer, at the start negative does"),
        Parameter("mode", .oneOf(TrimMode.allCases.map(\.rawValue)), "place (default): other clips stay. ripple: later clips follow. roll: the touching clip gives or takes"),
        followParameter,
    ])

    public var id: EntityID
    public var edge: Edge
    public var time: Time?
    public var by: Time?
    public var mode: TrimMode?
    public var follow: Follow?

    public init(id: EntityID, edge: Edge, time: Time? = nil, by: Time? = nil, mode: TrimMode? = nil) {
        self.id = id
        self.edge = edge
        self.time = time
        self.by = by
        self.mode = mode
    }

    public mutating func prepare(in p: Project) throws {
        guard (time == nil) != (by == nil) else { throw EditorError.invalid("give time or by, one of them", parameter: "time") }
        if let time { self.time = try p.snap(time, "time") }
        if let by { self.by = by.snapped(to: p.settings.frameRate) }
        try takeAlong(in: p)
    }

    public func edit(_ p: inout Project) throws {
        let (ti, ci) = try p.locate(clip: id)
        try p.tracks[ti].ensureUnlocked()
        let old = p.tracks[ti].clips[ci]
        let was = edge == .start ? old.start : old.end
        guard let delta = by ?? time.map({ $0 - was }) else { throw EditorError.invalid("give time or by", parameter: "time") }
        var c = try Self.trimmed(old, edge, by: delta, in: p)
        switch mode ?? .place {
        case .place:
            guard c.start.ticks >= 0 else { throw EditorError.invalid("the clip would start before 0 s; use mode \"ripple\" to extend it there", parameter: "time") }
            if let h = p.tracks[ti].overlapping(c.range, ignoring: [c.id]).first {
                throw EditorError(.conflict, "the trimmed clip would overlap clip \(h.id); use mode \"ripple\" to push it, or \"roll\" to move the cut")
            }
        case .ripple:
            let shift = c.duration - old.duration
            c.start = old.start
            for j in (ci + 1)..<p.tracks[ti].clips.count { p.tracks[ti].clips[j].start = p.tracks[ti].clips[j].start + shift }
        case .roll:
            let n = edge == .start ? ci - 1 : ci + 1
            guard p.tracks[ti].clips.indices.contains(n) else { throw EditorError.invalid("no clip touches that edge; use mode \"place\"", parameter: "mode") }
            let other = p.tracks[ti].clips[n]
            guard (edge == .start ? other.end : other.start) == was else {
                throw EditorError.invalid("clip \(other.id) does not touch that edge; use mode \"place\"", parameter: "mode")
            }
            p.tracks[ti].clips[n] = try Self.trimmed(other, edge == .start ? .end : .start, by: delta, in: p)
        }
        p.tracks[ti].clips[ci] = c
    }

    /// A clip with one edge moved, its other edge and speed kept.
    public static func trimmed(_ clip: Clip, _ edge: Edge, by delta: Time, in p: Project) throws -> Clip {
        var c = clip
        let speed = c.speed
        guard (edge == .start ? c.duration - delta : c.duration + delta).ticks > 0 else {
            throw EditorError.invalid("nothing would be left of clip \(c.id) (\(c.start.seconds)-\(c.end.seconds) s)", parameter: "time")
        }
        switch edge {
        case .start:
            // At least one tick of the file stays, even on a very slow clip.
            let moved = Int64((Double(delta.ticks) * speed).rounded())
            let newSourceStart = c.sourceStart + Time(ticks: Swift.min(moved, c.sourceDuration.ticks - 1))
            c.sourceDuration = c.sourceEnd - newSourceStart
            c.sourceStart = newSourceStart
            c.duration = c.duration - delta
            c.start = c.start + delta
            // A still picture has no beginning to run out of: move its place in
            // the (endless) source on, and its keyframes with it.
            if c.sourceStart < .zero, try p.asset(c.asset).isImage {
                let on = Time.zero - c.sourceStart
                c.sourceStart = .zero
                c.keyframes = c.keyframes.mapValues { $0.map { k in var k = k; k.time = k.time + on; return k } }
            }
        case .end:
            c.duration = c.duration + delta
            c.sourceDuration = Time(ticks: Swift.max(1, Int64((Double(c.duration.ticks) * speed).rounded())))
        }
        let room = try p.room(clip)
        let most = edge == .start ? room.start : room.end
        let asked = edge == .start ? Time.zero - delta : delta
        if asked > .zero, asked > most {
            throw EditorError.invalid("the file has only \(most.seconds) s more \(edge == .start ? "before" : "after") clip \(c.id)", parameter: "time")
        }
        try p.checkSource(c.sourceStart, c.sourceDuration, in: try p.asset(c.asset))
        c.fitFades()
        return c
    }
}

extension Project {
    /// How much longer a clip could get at each end, in timeline time and
    /// whole frames: what the file still has before and after it.
    public func room(_ c: Clip) throws -> (start: Time, end: Time) {
        let a = try asset(c.asset), file = a.info.duration, frame = settings.frameRate.frameDuration.ticks
        func whole(_ source: Time) -> Time {
            // One tick over is within what checkSource accepts.
            Time(ticks: Int64(((Double(Swift.max(0, source.ticks)) + 1) / c.speed / Double(frame)).rounded(.down)) * frame)
        }
        return (a.isImage ? MediaAsset.stillDuration : whole(c.sourceStart), whole(file - c.sourceEnd))
    }
}

public struct SlipClip: EditorCommand {
    public static let name = "clip.slip"
    public static let spec = CommandSpec(short: "slip clip", badge: "Slip", "Shift which part of the file a clip shows, keeping its place and length on the timeline.", [
        Parameter("id", .id, "Clip id", required: true),
        Parameter("by", .seconds, "Source seconds to shift; negative moves earlier in the file", required: true),
    ])

    public var id: EntityID
    public var by: Time

    public init(id: EntityID, by: Time) {
        self.id = id
        self.by = by
    }

    public func apply(to p: inout Project) throws {
        let (ti, ci) = try p.locate(clip: id)
        try p.tracks[ti].ensureUnlocked()
        var c = p.tracks[ti].clips[ci]
        c.sourceStart = c.sourceStart + by
        try p.checkSource(c.sourceStart, c.sourceDuration, in: try p.asset(c.asset))
        p.tracks[ti].clips[ci] = c
    }
}

public struct RemoveClips: FollowsShots {
    public static let name = "clip.remove"
    public static let spec = CommandSpec(short: "delete clips", badge: "Remove", "Remove clips. On the main track the gap closes by default.", [
        Parameter("ids", .array(.id), "Clip ids", required: true),
        Parameter("ripple", .boolean, "Close the gap; default true on the main track, false elsewhere"),
        followParameter,
    ])

    public var ids: [EntityID]
    public var ripple: Bool?
    public var follow: Follow?

    public func tracksItMoves(in p: Project) -> Set<EntityID> { ripple == true ? p.tracks(of: ids) : [] }

    public init(ids: [EntityID], ripple: Bool? = nil) {
        self.ids = ids
        self.ripple = ripple
    }

    public func edit(_ p: inout Project) throws {
        var byTrack: [Int: Set<EntityID>] = [:]
        for id in ids { byTrack[try p.locate(clip: id).track, default: []].insert(id) }
        for (ti, set) in byTrack {
            try p.tracks[ti].ensureUnlocked()
            p.tracks[ti].remove(set, ripple: ripple ?? (p.tracks[ti].kind == .main))
        }
    }
}

public struct ReplaceClipMedia: EditorCommand {
    public static let name = "clip.replaceMedia"
    public static let spec = CommandSpec(short: "replace clip", badge: "Replace", "Show another media file in a clip, keeping its place, length and source range.", [
        Parameter("id", .id, "Clip id", required: true),
        Parameter("asset", .id, "New media asset id", required: true),
    ])

    public var id: EntityID
    public var asset: EntityID

    public init(id: EntityID, asset: EntityID) {
        self.id = id
        self.asset = asset
    }

    public func apply(to p: inout Project) throws {
        let (ti, ci) = try p.locate(clip: id)
        try p.tracks[ti].ensureUnlocked()
        let a = try p.asset(asset)
        try p.checkAsset(a, fits: p.tracks[ti].kind)
        let c = p.tracks[ti].clips[ci]
        try p.checkSource(c.sourceStart, c.sourceDuration, in: a)
        p.tracks[ti].clips[ci].asset = asset
    }
}

public struct DuplicateClips: EditorCommand {
    public static let name = "clip.duplicate"
    public static let spec = CommandSpec(short: "duplicate clips", badge: "Duplicate", "Copy clips. Each copy goes right after its original and later clips move to make room.", [
        Parameter("ids", .array(.id), "Clip ids", required: true),
    ])

    public var ids: [EntityID]
    public var idSeed: String?

    public init(ids: [EntityID]) { self.ids = ids }

    public mutating func prepare(in p: Project) throws { idSeed = idSeed ?? IDGenerator.newSeed() }

    public func apply(to p: inout Project) throws {
        var gen = IDGenerator(seed: idSeed!)
        var fx = IDGenerator(seed: idSeed! + "f")
        for id in ids {
            let (ti, ci) = try p.locate(clip: id)
            try p.tracks[ti].ensureUnlocked()
            var copy = p.tracks[ti].clips[ci]
            copy.id = gen.next("clip")
            copy.renewEffectIDs(&fx)
            copy.start = copy.end
            p.tracks[ti].insertRippling(copy, ids: &gen)
        }
    }
}
