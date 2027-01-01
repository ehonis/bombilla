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

    public struct Shift: Equatable, Sendable {
        /// How far it goes, in timeline time.
        public var by: Time
        /// Why it goes no further, when the mouse is further.
        public var why: String?
    }

    /// Dragging the footage under a clip that stays: to the right shows an
    /// earlier part of the file. `by` of the command it takes is in `source`.
    public static func slip(_ id: EntityID, by wanted: Time, in p: Project) throws -> (shift: Shift, source: Time) {
        let (t, k) = try p.locate(clip: id), c = p.tracks[t].clips[k], a = try p.asset(c.asset)
        guard !a.isImage else { return (Shift(by: .zero, why: "A still picture is the same everywhere"), .zero) }
        let delta = wanted.snapped(to: p.settings.frameRate), room = try p.room(c)
        let by = Time.max(.zero - Time.max(.zero, room.end), Time.min(delta, Time.max(.zero, room.start)))
        // `room` allows a tick too much.
        let source = Time(ticks: -Int64((Double(by.ticks) * c.speed).rounded()))
        let most = Time.max(.zero, a.info.duration - c.sourceEnd)
        return (Shift(by: by, why: by == delta ? nil : delta > .zero ? "Start of the file" : "End of the file"), Time.max(.zero - c.sourceStart, Time.min(source, most)))
    }

    /// Moving clips between their neighbors (`clip.slide`). On the main track
    /// the first clip stays at the start, since a hole there is black film.
    public static func slide(_ ids: Set<EntityID>, by wanted: Time, in p: Project) throws -> Shift {
        let delta = wanted.snapped(to: p.settings.frameRate), frame = p.settings.frameRate.frameDuration
        var most = Time(ticks: abs(delta.ticks)), why: String?
        func limit(_ t: Time, _ says: String) {
            guard t < most else { return }
            (most, why) = (Time.max(.zero, t), says)
        }
        func name(_ c: Clip) -> String { Landing.name(c, in: p) }
        for t in p.tracks {
            for (i, c) in t.clips.enumerated() where ids.contains(c.id) {
                // `behind` is the side it moves away from.
                let before = i > 0 ? t.clips[i - 1] : nil, after = i + 1 < t.clips.count ? t.clips[i + 1] : nil
                let later = delta > .zero, (behind, ahead) = later ? (before, after) : (after, before)
                if let behind, !ids.contains(behind.id), later ? behind.end == c.start : behind.start == c.end {
                    let room = try p.room(behind)
                    limit(later ? room.end : room.start, "\(name(behind)) has no more footage")
                } else if later, t.kind == .main, behind == nil, c.start == .zero {
                    limit(.zero, "Nothing before it can fill the gap")
                }
                if let ahead, !ids.contains(ahead.id) {
                    let gap = later ? ahead.start - c.end : c.start - ahead.end
                    if gap == .zero { limit(ahead.duration - frame, "Nothing would be left of \(name(ahead))") } else { limit(gap, "\(name(ahead)) is in the way") }
                } else if !later, ahead == nil {
                    limit(c.start, "Start of the timeline")
                }
            }
        }
        return Shift(by: delta < .zero ? .zero - most : most, why: why)
    }
}
