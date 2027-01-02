/// Where a cut goes: at the playhead (⌘B) or under the blade.
public enum Blade {
    /// The tracks ⌘B cuts at `t`: those where it runs through a selected clip,
    /// else the main track. With `all` (⇧⌘B) every track that is open.
    /// Nothing to cut there: why not.
    public static func atPlayhead(_ t: Time, selection: Set<EntityID>, all: Bool = false, in p: Project) -> (tracks: [EntityID], why: String?) {
        if all {
            let under = p.tracks.filter { through($0, t) != nil }, open = under.filter { !$0.locked }
            return (open.map(\.id), !open.isEmpty ? nil : under.isEmpty ? "No clip is under the playhead" : "Every track there is locked, so nothing was cut")
        }
        let picked = p.tracks.filter { through($0, t).map { selection.contains($0.id) } == true }
        if !picked.isEmpty {
            let open = picked.filter { !$0.locked }
            return (open.map(\.id), open.isEmpty ? "\(picked[0].name) is locked, so nothing was cut" : nil)
        }
        guard let main = p.tracks.first(where: { $0.kind == .main }) else { return ([], "There is nothing to cut at the playhead") }
        guard through(main, t) != nil else {
            return ([], main.clips.contains { $0.start == t || $0.end == t } ? "The playhead is on a cut already" : "No clip of \(main.name) is under the playhead")
        }
        return main.locked ? ([], "\(main.name) is locked, so nothing was cut") : ([main.id], nil)
    }

    /// The tracks Q and W shorten at `t`: those where a selected clip is under
    /// it, else the main track. At a cut, "left" means the clip that ends there.
    public static func toEdge(_ t: Time, _ side: DeleteToClipEdge.Side, selection: Set<EntityID>, in p: Project) -> (tracks: [EntityID], why: String?) {
        let picked = p.tracks.filter { under($0, t, side).map { selection.contains($0.id) } == true }
        if !picked.isEmpty {
            let open = picked.filter { !$0.locked }
            return (open.map(\.id), open.isEmpty ? "\(picked[0].name) is locked, so nothing was deleted" : nil)
        }
        guard let main = p.tracks.first(where: { $0.kind == .main }), under(main, t, side) != nil else { return ([], "No clip is under the playhead") }
        return main.locked ? ([], "\(main.name) is locked, so nothing was deleted") : ([main.id], nil)
    }

    /// The commands for it. The film closes up behind what goes; on the other
    /// tracks nothing else moves. Those go first: a title that was cut at the
    /// playhead can then go along with its shot.
    public static func toEdge(_ t: Time, _ side: DeleteToClipEdge.Side, on tracks: [EntityID], in p: Project) -> [any EditorCommand] {
        let some = p.tracks.filter { tracks.contains($0.id) }
        return (some.filter { $0.kind != .main } + some.filter { $0.kind == .main }).map {
            DeleteToClipEdge(time: t, side: side, track: $0.id, ripple: $0.kind == .main)
        }
    }

    /// The clip whose side goes at `t`.
    public static func under(_ track: Track, _ t: Time, _ side: DeleteToClipEdge.Side) -> Clip? {
        track.clipIndex(containing: side == .left ? t - Time(ticks: 1) : t).map { track.clips[$0] }
    }

    /// The clips that start at `t` or later, on tracks that take edits (⌥⌘A).
    /// The one `t` runs through is none of them: what is done to the rest
    /// would reach back before the playhead.
    public static func later(_ t: Time, in p: Project) -> [EntityID] {
        let t = t.snapped(to: p.settings.frameRate)
        return p.tracks.filter { !$0.locked }.flatMap { k in k.clips[k.firstClipIndex(startingAtOrAfter: t)...].map(\.id) }
    }

    /// The commands that close a gap that was picked. It is as it was seen or
    /// nothing is done: something may lie there by now.
    public static func close(_ gap: TimeRange, on track: EntityID, in p: Project) throws -> [any EditorCommand] {
        guard let t = p.tracks.first(where: { $0.id == track }), t.gap(at: gap.start) == gap else {
            throw EditorError(.conflict, "That gap is not as it was any more, so nothing was closed")
        }
        guard !t.locked else { throw EditorError(.locked, "\(t.name) is locked, so nothing was closed") }
        return [DeleteRange(start: gap.start, end: gap.end, ripple: true, tracks: [track])]
    }

    /// The clip that `t` cuts in two.
    public static func through(_ track: Track, _ t: Time) -> Clip? {
        track.clipIndex(containing: t).map { track.clips[$0] }.flatMap { $0.start < t ? $0 : nil }
    }

    /// The tracks a blade held over `track` cuts at `t`: that one, or all that
    /// are open. None where the track is cut already, or within a `hair` of
    /// it: a piece too thin to see is a second click on the same cut.
    public static func cuts(_ t: Time, on track: EntityID, all: Bool, hair: Time = .zero, in p: Project) -> [EntityID] {
        guard let own = p.tracks.first(where: { $0.id == track }), !own.locked, let c = through(own, t), t - c.start >= hair, c.end - t >= hair else { return [] }
        return p.tracks.filter { $0.id == track || all && !$0.locked && through($0, t) != nil }.map(\.id)
    }
}

extension Track {
    /// The empty space at `t` before a clip; what comes after the last one is none.
    public func gap(at t: Time) -> TimeRange? {
        let i = firstClipIndex(endingAfter: t)
        guard i < clips.count, clips[i].start > t else { return nil }
        return TimeRange(start: i > 0 ? clips[i - 1].end : .zero, end: clips[i].start)
    }
}
