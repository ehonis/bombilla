/// Where the footage of each shot of the main track is after an edit.
struct Shots {
    private let film: Track, old: Project
    /// What is left of each shot, in the order of its footage, and the track it is on.
    private var pieces: [EntityID: [(clip: Clip, track: EntityID)]] = [:]

    /// `origin` says which clip one was cut from.
    init(_ film: Track, now new: Project, own: Set<EntityID>, origin: (Clip) -> EntityID?, in old: Project) {
        (self.old, self.film) = (old, film)
        let shots = Set(film.clips.map(\.id)), speed = Dictionary(film.clips.map { ($0.id, $0.speed) }, uniquingKeysWith: { a, _ in a })
        var cut: [(clip: Clip, track: EntityID, from: EntityID)] = []
        for t in new.tracks {
            for c in t.clips {
                if shots.contains(c.id) { pieces[c.id, default: []].append((c, t.id)) }
                else if !own.contains(c.id), let from = origin(c), shots.contains(from) { cut.append((c, t.id, from)) }
            }
        }
        // The right half of a cut has a new id. A frozen frame or a copy of the
        // shot has one too, and shows what another piece does already.
        for (c, track, from) in cut where abs(c.speed / speed[from]! - 1) < 0.001 {
            let shown = pieces[from]?.contains { $0.clip.sourceStart + Time(ticks: 1) < c.sourceEnd && c.sourceStart + Time(ticks: 1) < $0.clip.sourceEnd } ?? false
            if !shown { pieces[from, default: []].append((c, track)) }
        }
        for id in pieces.keys { pieces[id]!.sort { $0.clip.sourceStart < $1.clip.sourceStart } }
    }

    /// How far the moment shown at `t` moved, and the track it is on now.
    /// Nil: no shot is there, or nothing of it is left.
    func shift(at t: Time) -> (by: Time, track: EntityID)? { film.clipIndex(containing: t).flatMap { shift(of: $0, at: t) } }

    /// The same counted by the footage of one shot, also from before its start.
    /// `inStep`: it keeps its distance to the footage whatever was cut away.
    func shift(of i: Int, at t: Time, inStep: Bool = false) -> (by: Time, track: EntityID)? {
        let shot = film.clips[i], off = Double((t - shot.start).ticks)
        guard let left = pieces[shot.id], let first = left.first else { return nil }
        let moment = Double(shot.sourceStart.ticks) + off * shot.speed
        // A moment that was cut off the end keeps its distance to what is before it.
        let (c, track) = left.last { Double($0.clip.sourceStart.ticks) <= moment + 0.5 } ?? first
        var at = Double(c.start.ticks) + (moment - Double(c.sourceStart.ticks)) / c.speed
        if !inStep, Double(c.sourceStart.ticks) > moment + 0.5 {
            // It was cut off the start: then the shot's start is as near as it gets.
            at = max(at, Double(Time.min(t, c.start).ticks))
        }
        // A still that got longer at its start counts from 0 again, so its source says nothing.
        if c.sourceStart == .zero, c.duration > shot.duration, (try? old.asset(c.asset).isImage) == true {
            at = c.end == shot.end ? Double(t.ticks) : Double(c.start.ticks) + off
        }
        return (Time(ticks: Int64(at.rounded()) - t.ticks).snapped(to: old.settings.frameRate), track)
    }
}
