/// One edit by hand, of one command or several: the project before it, and as
/// its commands leave it with nothing following. From the two it works out,
/// once, where everything that isn't held goes:
///
/// 1. What the person holds is where the commands put it.
/// 2. Music and whatever else stays (`Project.staying`) is where it was.
/// 3. A marker and its clips go as a whole, or stay as a whole.
/// 4. All others go by what the moment of footage under their start moved,
///    and make room for the ones before them in this list and for one another.
struct Gesture {
    let old: Project
    /// Each clip says in `card` which one it was cut from: nothing here reads
    /// a card, and both halves of a cut keep it.
    var new: Project
    private var own = Set<EntityID>(), moved = Set<EntityID>(), pushes = false

    init(_ p: Project) {
        (old, new) = (p, p)
        for t in new.tracks.indices { for i in new.tracks[t].clips.indices { new.tracks[t].clips[i].card = new.tracks[t].clips[i].id } }
    }

    /// Does a command that is prepared.
    mutating func add(_ c: some FollowsShots) throws {
        own.formUnion(c.own)
        moved.formUnion(c.tracksItMoves(in: new))
        pushes = pushes || c.pushes
        try c.edit(&new)
    }

    /// A clip that isn't held, while its place is worked out.
    private struct Loose {
        var id: EntityID
        /// Where its first moment was before all this, and where the commands left it.
        var from: Time, now: Time
        var length: Time
        var anchor: EntityID?
    }

    func follow() -> Follow {
        var out = Follow()
        guard let film = old.tracks.first(where: { $0.kind == .main }), let now = new.tracks.first(where: { $0.id == film.id }) else { return out }
        let same = now.clips.elementsEqual(film.clips) { $0.id == $1.id && $0.start == $1.start && $0.duration == $1.duration && $0.sourceStart == $1.sourceStart }
        guard !same || pushes else { return out }
        let index = Dictionary(old.tracks.indices.flatMap { t in old.tracks[t].clips.indices.map { (old.tracks[t].clips[$0].id, (t, $0)) } }, uniquingKeysWith: { a, _ in a })
        func origin(_ c: Clip) -> Clip? { (index[c.id] ?? c.card.flatMap { index[$0] }).map { old.tracks[$0.0].clips[$0.1] } }
        let shots = Shots(film, now: new, own: own, origin: { origin($0)?.id }, in: old)
        let staying = old.staying(besides: own, leaving: moved), marks = Set(new.markers.map(\.id)), frame = old.settings.frameRate.frameDuration

        var lanes: [EntityID: Lane] = [:], loose: [EntityID: [Loose]] = [:], tied: [EntityID: [(track: EntityID, clip: Loose)]] = [:]
        func put(_ c: Loose, at t: Time, on track: EntityID) {
            lanes[track]!.add(t, c.length)
            if c.now != t { out.clips[c.id.raw] = t }
        }
        for t in new.tracks where t.id != film.id && !t.locked && !moved.contains(t.id) {
            lanes[t.id] = Lane(t.clips.filter { own.contains($0.id) })
            var still: [Loose] = []
            for c in t.clips where !own.contains(c.id) {
                let was = origin(c), one = Loose(id: c.id, from: was.map { Self.start(of: c, in: $0, old.settings.frameRate) } ?? c.start, now: c.start, length: c.duration, anchor: c.anchor)
                if let was, staying.clips.contains(was.id) { still.append(one) }
                else if let m = c.anchor, marks.contains(m) { tied[m, default: []].append((t.id, one)) }
                else { loose[t.id, default: []].append(one) }
            }
            // Only where a command put something held right on it does it make room.
            for c in still { put(c, at: lanes[t.id]!.free(from: c.from, c.length), on: t.id) }
        }

        // Markers, with what is anchored to them.
        typealias Group = (marker: Marker, clips: [(track: EntityID, clip: Loose)], by: Time)
        func clash(_ g: Group, _ by: Time) -> Time? {
            for (t, c) in g.clips { if let end = lanes[t]!.hit(c.from + by, c.length) { return end - c.from } }
            return nil
        }
        var goes: [Group] = [], stays: [Group] = []
        for m in old.markers where marks.contains(m.id) && !staying.markers.contains(m.id) {
            let by = shots.shift(at: m.time)?.by ?? .zero, g: Group = (m, tied[m.id] ?? [], by)
            if g.clips.isEmpty {
                if by != .zero, m.time + by >= .zero { out.markers[m.id.raw] = m.time + by }
            } else if by == .zero || m.time + by < .zero || g.clips.contains(where: { $0.clip.from + by < .zero }) { stays.append((m, g.clips, .zero)) } else { goes.append(g) }
        }
        // One that stays can be in the way of the next, which then stays too.
        var settled = lanes, next = stays
        while !next.isEmpty || !goes.isEmpty {
            for g in next { for (t, c) in g.clips where settled[t]!.hit(c.from, c.length) == nil { settled[t]!.add(c.from, c.length) } }
            next = goes.filter { g in g.clips.contains { settled[$0.track]!.hit($0.clip.from + g.by, $0.clip.length) != nil } }
            if next.isEmpty { break }
            let ids = Set(next.map(\.marker.id))
            goes.removeAll { ids.contains($0.marker.id) }
            next = next.map { ($0.marker, $0.clips, .zero) }
            stays += next
        }
        for g in stays + goes {
            var by = clash(g, g.by) != nil && clash(g, .zero) == nil ? .zero : g.by
            // What is held came down on it: on by as little as lets all of it fit.
            while let further = clash(g, by) { by = further }
            for (t, c) in g.clips { put(c, at: c.from + by, on: t) }
            if by != .zero { out.markers[g.marker.id.raw] = g.marker.time + by }
        }

        for (track, clips) in loose {
            let t = new.tracks.first { $0.id == track }!
            let wanted = clips.map { c -> (at: Time, clip: Loose) in
                var by = shots.shift(at: c.from)
                // A sound of its own shot keeps step with it, also when it starts before it.
                if t.kind == .audio, let was = index[c.id].map({ old.tracks[$0.0].clips[$0.1] }), let shot = film.shot(of: was, frame: frame) { by = shots.shift(of: shot, at: c.from, inStep: true) }
                // A shot that lands on this very track is beside it now, not under it.
                return (Time.max(.zero, c.from + (by.flatMap { $0.track == track ? nil : $0.by } ?? .zero)), c)
            }
            // Where two meet, the later one makes room.
            for (at, c) in wanted.sorted(by: { ($0.at, $0.clip.from, $0.clip.id.raw) < ($1.at, $1.clip.from, $1.clip.id.raw) }) { put(c, at: lanes[track]!.free(from: at, c.length), on: track) }
        }
        return out
    }

    /// Where the first moment of `c` was in the clip it is, or was cut from.
    private static func start(of c: Clip, in was: Clip, _ rate: FrameRate) -> Time {
        if c.sourceStart == was.sourceStart { return was.start }
        if c.sourceEnd == was.sourceEnd { return was.end - c.duration }
        return (was.start + Time(ticks: Int64((Double((c.sourceStart - was.sourceStart).ticks) / was.speed).rounded()))).snapped(to: rate)
    }
}

/// What is taken on one track, in order.
private struct Lane {
    private var spans: [(start: Time, end: Time)]

    init(_ clips: [Clip]) { spans = clips.map { ($0.start, $0.end) } }

    /// The first one that ends after `t`.
    private func index(after t: Time) -> Int {
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if spans[mid].end <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The end of what is there already; nil when it is free.
    func hit(_ t: Time, _ length: Time) -> Time? {
        let i = index(after: t)
        return i < spans.count && spans[i].start < t + length ? spans[i].end : nil
    }

    /// The first place from `t` on with room for that much.
    func free(from t: Time, _ length: Time) -> Time {
        var t = t
        while let end = hit(t, length) { t = end }
        return t
    }

    mutating func add(_ t: Time, _ length: Time) { spans.insert((t, t + length), at: index(after: t)) }
}
