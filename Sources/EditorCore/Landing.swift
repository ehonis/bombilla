/// Where something held over the timeline lands, and the commands that put it
/// there: a clip already on it, or files from the library or Finder. The
/// window shows the result of these commands while the mouse moves and
/// applies the same ones when it lets go.
public enum Landing {
    /// How a clip that lands treats the ones already there.
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// It goes between clips, and those after it move along.
        case makeRoom
        /// It covers what is there; nothing moves.
        case overwrite

        public var other: Mode { self == .makeRoom ? .overwrite : .makeRoom }
    }

    /// How the person holds it.
    public struct Way: Equatable, Sendable {
        public var mode: Mode
        /// Go in exactly at the mouse, cutting the clip there in two.
        public var exact: Bool

        public init(_ mode: Mode = .makeRoom, exact: Bool = false) { (self.mode, self.exact) = (mode, exact) }
    }

    /// What is under the mouse, from top to bottom.
    public enum Place: Equatable, Sendable {
        /// Over the top picture track.
        case above
        case track(EntityID)
        /// Under the last sound track.
        case below
    }

    /// The track it goes on.
    public enum Lane: Equatable, Sendable {
        case track(EntityID)
        case new(TrackKind)
        /// The mouse points at a track that takes no edits.
        case locked(EntityID)
    }

    /// The ids of what a drag makes. They are kept for the whole drag, so what
    /// is shown keeps its identity from one move of the mouse to the next.
    public struct IDs: Sendable {
        public var overlay = EntityID.random("track"), sound = EntityID.random("track")
        public var seed = IDGenerator.newSeed()

        public init() {}
        public func track(_ kind: TrackKind) -> EntityID { kind == .audio ? sound : overlay }
    }

    /// The lane for a picture or a sound held at `place`. What does not fit
    /// under the mouse goes to the nearest track that takes it.
    public static func lane(sound: Bool, at place: Place, in p: Project) -> Lane {
        if case .track(let id) = place, let t = p.tracks.first(where: { $0.id == id }), (t.kind == .audio) == sound {
            return t.locked ? .locked(id) : .track(id)
        }
        let kind: TrackKind = sound ? .audio : .overlay
        if place == (sound ? .below : .above) { return .new(kind) }
        // Sound tracks lie under the pictures, so the nearest of either kind is the first.
        return p.tracks.first { ($0.kind == .audio) == sound && !$0.locked }.map { .track($0.id) } ?? .new(kind)
    }

    /// The time on a track, and how the clip is placed there. `start` is where
    /// its beginning is held and `mouse` the time under the mouse: over the
    /// first half of a clip it goes before that clip, over the second half after.
    public static func spot(_ start: Time, mouse: Time, on t: Track, _ way: Way, ignoring held: Set<EntityID> = []) -> (start: Time, mode: PlacementMode) {
        let start = Time.max(.zero, start)
        if way.mode == .overwrite { return (start, .overwrite) }
        if way.exact { return (start, .insert) }
        let others = t.clips.filter { !held.contains($0.id) }
        // The main track has no holes by itself: past its end is its end.
        if t.kind == .main, mouse >= (others.last?.end ?? .zero) { return (others.last?.end ?? .zero, .push) }
        if let c = others.first(where: { $0.start <= mouse && mouse < $0.end }) {
            return (mouse < c.start + Time(ticks: c.duration.ticks / 2) ? c.start : c.end, .push)
        }
        return (Time.max(start, others.last { $0.end <= mouse }?.end ?? .zero), .push)
    }

    // MARK: clips already on the timeline

    /// The commands that move `id`, and with it the other `held` clips.
    /// Empty: they cannot go there. The clips' own tracks close behind them
    /// only on the main track, and only when room is made.
    public static func move(_ id: EntityID, held: Set<EntityID>, to start: Time, mouse: Time, lane: Lane, _ way: Way, ids new: IDs, in p: Project) -> [any EditorCommand] {
        guard let (own, ci) = try? p.locate(clip: id) else { return [] }
        let from = p.tracks[own], c = from.clips[ci], along = held.subtracting([id]).sorted()
        var out: [any EditorCommand] = [], target = from.id
        switch lane {
        case .locked: return []
        case .new(let kind):
            target = new.track(kind)
            out.append(AddTrack(kind: kind, id: target))
        case .track(let t): target = t
        }
        let there = p.tracks.first { $0.id == target }
        if there?.kind == .main, way == Way(.makeRoom) {
            // Clips change places, and whatever follows closes up.
            let before = HandEdit.dropBefore(mouse, on: there!, dragging: held)
            guard held.allSatisfy({ h in from.clips.contains { $0.id == h } }) else { return [] }
            return [ReorderClips(ids: held.sorted(), before: before, track: target)]
        }
        // None of them goes before 0 s.
        let first = p.tracks.lazy.flatMap(\.clips).filter { held.contains($0.id) }.map(\.start).min() ?? c.start
        var at = Time.max(start, c.start - first), mode = PlacementMode.overwrite
        let room = way.mode == .makeRoom
        if let there { (at, mode) = spot(at, mouse: mouse, on: there, way, ignoring: held) } else if room { mode = .push }
        let ripple = room && from.kind == .main
        if ripple, target == from.id {
            // The track closes first, and what is under the mouse with it.
            let closed = from.clips.filter { held.contains($0.id) }.reduce(Time.zero) { $0 + Time.min($1.duration, Time.max(.zero, at - $1.start)) }
            at = at - closed
        }
        at = Time.max(at, c.start - first)
        var m = MoveClip(id: id, start: at, track: target == from.id ? nil : target, mode: mode, along: along.isEmpty ? nil : along, ripple: ripple)
        m.idSeed = new.seed
        out.append(m)
        return out
    }

    // MARK: files and layers from outside

    /// Something new for the timeline, with the id its clip gets.
    public struct Item: Sendable {
        public var asset: MediaAsset
        public var clip: EntityID

        public init(_ asset: MediaAsset, clip: EntityID = .random("clip")) { (self.asset, self.clip) = (asset, clip) }
        public var sound: Bool { asset.info.video == nil }
    }

    /// The commands that put new clips on their tracks from `start` on:
    /// pictures one after another, and sounds one after another under them.
    /// Empty when a track is locked. `lane` picks the track for each of the two.
    public static func add(_ items: [Item], at start: Time, mouse: Time, _ way: Way, ids new: IDs, in p: Project, lane: (_ sound: Bool) -> Lane) -> [any EditorCommand] {
        var out: [any EditorCommand] = []
        for sound in [false, true] {
            let some = items.filter { $0.sound == sound }
            guard !some.isEmpty else { continue }
            var at = start.snapped(to: p.settings.frameRate), mode: PlacementMode = way.mode == .overwrite ? .overwrite : .push
            let track: EntityID
            switch lane(sound) {
            case .locked: return []
            case .new(let kind):
                track = new.track(kind)
                out.append(AddTrack(kind: kind, id: track))
            case .track(let id):
                track = id
                if let t = p.tracks.first(where: { $0.id == id }) { (at, mode) = spot(at, mouse: mouse, on: t, way) }
            }
            for (i, item) in some.enumerated() {
                var c = AddClip(track: track, asset: item.asset.id, start: at, mode: mode, id: item.clip)
                c.idSeed = new.seed + (sound ? "s" : "p") + "\(i)"
                out.append(c)
                at = at + p.usualLength(of: item.asset)
            }
        }
        return out
    }

    /// The commands that put new clips at the playhead, as from the library:
    /// footage between the clips of the main track (or from `footageAt` on),
    /// everything else on a track that is free at that moment, else on a new one.
    public static func addAtPlayhead(_ items: [Item], _ playhead: Time, _ mode: Mode, footageAt: Time? = nil, ids new: IDs, in p: Project) -> [any EditorCommand] {
        let cut = footageAt ?? playhead
        let footage = items.filter { !$0.sound && !$0.asset.isImage && $0.asset.layer == nil }, rest = items.filter { i in !footage.contains { $0.clip == i.clip } }
        let main = p.tracks.first { $0.kind == .main && !$0.locked }
        var out = add(main == nil ? [] : footage, at: cut, mouse: cut, Way(mode), ids: new, in: p) { _ in .track(main!.id) }
        out += add(main == nil ? items : rest, at: playhead, mouse: playhead, Way(.overwrite), ids: new, in: p) { sound in
            let all = (main == nil ? items : rest).filter { $0.sound == sound }.reduce(Time.zero) { $0 + p.usualLength(of: $1.asset) }
            let kind: TrackKind = sound ? .audio : .overlay
            return p.tracks.first { $0.kind == kind && !$0.locked && $0.overlapping(TimeRange(start: playhead, duration: all)).isEmpty }.map { .track($0.id) } ?? .new(kind)
        }
        return out
    }
}

extension Project {
    /// How long a whole file is on the timeline, in whole frames.
    public func usualLength(of a: MediaAsset) -> Time {
        (a.isImage ? Time(seconds: MediaAsset.stillDefaultSeconds) : a.info.duration).snapped(to: settings.frameRate)
    }
}
