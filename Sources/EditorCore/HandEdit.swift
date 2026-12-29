/// What a drag on the timeline means: from where the mouse is to the command
/// that does it. The window shows the command's result while the mouse moves
/// and applies it on release, so what is shown is what happens. A drag never
/// fails: it stops where the edit would.
public enum HandEdit {
    public struct Trim: Equatable, Sendable {
        /// How far the edge moves.
        public var by: Time
        public var mode: TrimMode
        /// The mouse is further than the edge can go.
        public var limited: Bool
    }

    /// Dragging the edge of a clip to `wanted`.
    ///
    /// On the main track the rest follows (ripple), so a clip can always be
    /// extended while its file has more. On other tracks nothing else moves,
    /// except that extending into a clip that touches takes the room from it.
    /// `other` (⌥) swaps the two; `roll` (⌘) moves the cut between two clips.
    public static func trim(_ id: EntityID, _ edge: TrimClip.Edge, to wanted: Time, other: Bool = false, roll: Bool = false,
                            in p: Project) throws -> Trim {
        let (ti, ci) = try p.locate(clip: id)
        let track = p.tracks[ti], c = track.clips[ci]
        let frame = p.settings.frameRate.frameDuration
        let ends = edge == .end
        let delta = (wanted - (ends ? c.end : c.start)).snapped(to: p.settings.frameRate)
        let n = ends ? ci + 1 : ci - 1
        let next = track.clips.indices.contains(n) ? track.clips[n] : nil
        let touching = next.map { ends ? $0.start == c.end : $0.end == c.start } ?? false
        let grows = ends ? delta > .zero : delta < .zero

        let mode: TrimMode = if roll, touching { .roll }
            else if (track.kind == .main) != other { .ripple }
            else if grows, touching { .roll }
            else { .place }

        // How far out the edge can go, and how far in.
        let room = try p.room(c)
        var out = ends ? room.end : room.start
        var inward = c.duration - frame
        if let next, mode == .roll {
            out = Time.min(out, next.duration - frame)
            let r = try p.room(next)
            inward = Time.min(inward, ends ? r.start : r.end)
        } else if mode == .place {
            if let next { out = Time.min(out, ends ? next.start - c.end : c.start - next.end) }
            else if !ends { out = Time.min(out, c.start) }
        }
        out = Time.max(out, .zero)
        inward = Time.max(inward, .zero)
        let by = ends ? Time.min(Time.max(delta, .zero - inward), out) : Time.max(Time.min(delta, inward), .zero - out)
        return Trim(by: by, mode: mode, limited: by != delta)
    }

    /// The clip on `track` that clips dropped at `t` go in front of; nil: they
    /// go to the end. The clips being dragged are not counted.
    public static func dropBefore(_ t: Time, on track: Track, dragging: Set<EntityID>) -> EntityID? {
        track.clips.first { !dragging.contains($0.id) && t < $0.start + Time(ticks: $0.duration.ticks / 2) }?.id
    }

    /// The start nearest to `wanted` where `length` is free on a track.
    public static func freeStart(near wanted: Time, length: Time, on track: Track, ignoring: Set<EntityID> = []) -> Time {
        let others = track.clips.filter { !ignoring.contains($0.id) }
        var best: Time?
        func offer(_ from: Time, _ to: Time?) {
            if let to, to - from < length { return }
            var s = Time.max(wanted, from)
            if let to { s = Time.min(s, to - length) }
            if best == nil || abs((s - wanted).ticks) < abs((best! - wanted).ticks) { best = s }
        }
        var from = Time.zero
        for c in others { offer(from, c.start); from = c.end }
        offer(from, nil)
        return best!
    }
}
