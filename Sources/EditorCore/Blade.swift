/// Where a cut goes: at the playhead (⌘B) or under the blade.
public enum Blade {
    /// The tracks ⌘B cuts at `t`: those where it runs through a selected clip,
    /// else the main track. Nothing to cut there: why not.
    public static func atPlayhead(_ t: Time, selection: Set<EntityID>, in p: Project) -> (tracks: [EntityID], why: String?) {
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

    /// The clip that `t` cuts in two.
    public static func through(_ track: Track, _ t: Time) -> Clip? {
        track.clipIndex(containing: t).map { track.clips[$0] }.flatMap { $0.start < t ? $0 : nil }
    }

    /// The tracks a blade held over `track` cuts at `t`, all that are open or only that one.
    public static func cuts(_ t: Time, on track: EntityID, all: Bool, in p: Project) -> [EntityID] {
        p.tracks.filter { (all || $0.id == track) && !$0.locked && through($0, t) != nil }.map(\.id)
    }

    /// `t` moved off the ends of `c`, where there is nothing to cut; nil when it is one frame long.
    public static func inside(_ c: Clip, _ t: Time, _ rate: FrameRate) -> Time? {
        let f = rate.frameDuration, first = c.start + f, last = c.end - f
        return first <= last ? Time.min(Time.max(t, first), last) : nil
    }
}
