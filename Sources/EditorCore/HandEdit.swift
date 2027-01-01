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
        /// Why it goes no further then.
        public var why: String?
        /// The longer clip has this much more of its file on that side; nil for a still picture.
        public var left: Time?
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
        var out = (ends ? room.end : room.start, ends ? "End of the file" : "Start of the file")
        var inward = (c.duration - frame, "One frame has to stay")
        func less(_ limit: inout (Time, String), _ t: Time, _ why: String) { if t < limit.0 { limit = (t, why) } }
        var far: Time?   // how far the clip on the other side of the cut can come over
        if let next, mode == .roll {
            less(&out, next.duration - frame, "Nothing would be left of \(Landing.name(next, in: p))")
            let r = try p.room(next)
            far = Time.max(.zero, ends ? r.start : r.end)
            less(&inward, far!, "\(Landing.name(next, in: p)) has no more footage")
        } else if mode == .place {
            if let next { less(&out, ends ? next.start - c.end : c.start - next.end, "\(Landing.name(next, in: p)) is in the way") }
            else if !ends { less(&out, c.start, "Start of the timeline") }
        }
        out.0 = Time.max(out.0, .zero)
        inward.0 = Time.max(inward.0, .zero)
        let by = ends ? Time.min(Time.max(delta, .zero - inward.0), out.0) : Time.max(Time.min(delta, inward.0), .zero - out.0)
        let longer = ends ? by : .zero - by, other = mode == .roll && longer < .zero
        let still = try p.asset((other ? next! : c).asset).isImage
        return Trim(by: by, mode: mode, limited: by != delta, why: by == delta ? nil : grows ? out.1 : inward.1,
                    left: still ? nil : Time.max(.zero, other ? far! + longer : (ends ? room.end : room.start) - longer))
    }

    /// Moving clips by whole frames (`,` and `.`). On the main track a clip
    /// that touches another has no free space to go to, so it slides between
    /// them; everything else moves by itself. Empty, with the reason, when one cannot go.
    public static func nudge(_ ids: Set<EntityID>, frames: Int, in p: Project) throws -> (commands: [any EditorCommand], why: String?) {
        let by = try NudgeClips.distance(frames, in: p)
        for id in ids { _ = try p.locate(clip: id) }
        if let t = p.tracks.first(where: { t in t.locked && t.clips.contains { ids.contains($0.id) } }) { return ([], "\(t.name) is locked") }
        var sliding = Set<EntityID>()
        if let t = p.tracks.first(where: { $0.kind == .main }) {
            let touches = zip(t.clips, t.clips.dropFirst()).contains { a, b in a.end == b.start && ids.contains(a.id) != ids.contains(b.id) }
            if touches { sliding = ids.intersection(t.clips.map(\.id)) }
        }
        let rest = ids.subtracting(sliding).sorted()
        var out: [any EditorCommand] = rest.isEmpty ? [] : [NudgeClips(ids: rest, frames: frames)]
        if !sliding.isEmpty {
            let s = try slide(sliding, by: by, in: p)
            guard s.by == by else { return ([], s.why) }
            out.insert(SlideClips(ids: sliding.sorted(), by: by), at: 0)
        }
        // The commands know their limits: whether they can is asked of them.
        do {
            var q = p
            for var c in out {
                try c.prepare(in: q)
                try c.apply(to: &q)
            }
        } catch let e as EditorError { return ([], e.message) }
        return (out, nil)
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
        // One frame of the file, held for longer.
        if let rate = a.info.video?.frameRate, rate > 0, c.speed < 1, c.sourceDuration.seconds * rate < 1.01 {
            return (Shift(by: .zero, why: "A frozen frame is the same everywhere"), .zero)
        }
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
