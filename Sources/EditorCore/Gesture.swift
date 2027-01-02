/// One edit by hand, of one command or several: the project before it, and as
/// its commands leave it with nothing following. From the two it works out,
/// once, where everything that isn't held goes:
///
/// 1. What the person holds is where the commands put it.
/// 2. Music and whatever else stays (`Project.staying`) is where it was.
/// 3. A shot's own sound runs in step with it. One that can't stays where it
///    was, and is never put somewhere else: an edit that only puts clips
///    somewhere is refused then, any other says so.
/// 4. A marker and its clips go as a whole, or stay as a whole.
/// 5. All others go by what the moment of footage under their start moved,
///    and make room for the ones before them in this list and for one another.
struct Gesture {
    let old: Project
    /// Each clip says in `card` which one it was cut from: nothing here reads
    /// a card, and both halves of a cut keep it.
    var new: Project
    private var own = Set<EntityID>(), moved = Set<EntityID>(), pushes = false, lands = false

    init(_ p: Project) {
        (old, new) = (p, p)
        for t in new.tracks.indices { for i in new.tracks[t].clips.indices { new.tracks[t].clips[i].card = new.tracks[t].clips[i].id } }
    }

    /// Does a command that is prepared.
    mutating func add(_ c: some FollowsShots) throws {
        own.formUnion(c.own)
        moved.formUnion(c.tracksItMoves(in: new))
        pushes = pushes || c.pushes
        lands = lands || c.lands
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

    /// Clips that go by the same amount or not at all.
    private struct Group {
        var marker: Marker?
        var clips: [(track: EntityID, clip: Loose)]
        var by: Time
        /// A sound in it that runs in step with its shot when it goes by that.
        var step: EntityID?
        /// What keeps it from going.
        var past: EntityID?

        func at(_ by: Time) -> [(track: EntityID, clip: Loose, at: Time)] { clips.map { ($0.track, $0.clip, $0.clip.from + by) } }
    }

    func follow() -> Follow {
        var out = Follow()
        out.lands = lands
        guard let film = old.tracks.first(where: { $0.kind == .main }), let now = new.tracks.first(where: { $0.id == film.id }) else { return out }
        // With as much of the file as well: one that got faster and longer again shows other moments in the same place.
        let same = now.clips.elementsEqual(film.clips) { $0.id == $1.id && $0.start == $1.start && $0.duration == $1.duration && $0.sourceStart == $1.sourceStart && $0.sourceDuration == $1.sourceDuration }
        guard !same || pushes else { return out }
        let index = Dictionary(old.tracks.indices.flatMap { t in old.tracks[t].clips.indices.map { (old.tracks[t].clips[$0].id, (t, $0)) } }, uniquingKeysWith: { a, _ in a })
        func origin(_ c: Clip) -> Clip? { (index[c.id] ?? c.card.flatMap { index[$0] }).map { old.tracks[$0.0].clips[$0.1] } }
        let shots = Shots(film, now: new, own: own, origin: { origin($0)?.id }, in: old)
        let staying = old.staying(besides: own, leaving: moved), marks = Set(new.markers.map(\.id)), frame = old.settings.frameRate.frameDuration

        /// How far a sound of its own shot goes to keep step, also when it starts before it.
        func step(_ was: Clip?, from: Time) -> Time? {
            was.flatMap { film.shot(of: $0, frame: frame) }.flatMap { shots.shift(of: $0, at: from, inStep: true)?.by }
        }

        var lanes: [EntityID: Lane] = [:], loose: [EntityID: [Loose]] = [:], tied: [EntityID: [(track: EntityID, clip: Loose)]] = [:], groups: [Group] = [], steps: [EntityID: Time] = [:]
        func put(_ c: Loose, at t: Time, on track: EntityID) {
            lanes[track]!.add(t, c.length, c.id)
            guard c.now != t else { return }
            out.clips[c.id.raw] = t
            if t == c.from { out.back.insert(c.id.raw) }
        }
        for t in new.tracks where t.id != film.id && !t.locked && !moved.contains(t.id) {
            lanes[t.id] = Lane(t.clips.filter { own.contains($0.id) })
            var still: [Loose] = []
            for c in t.clips where !own.contains(c.id) {
                let was = origin(c), one = Loose(id: c.id, from: was.map { Self.start(of: c, in: $0, old.settings.frameRate) } ?? c.start, now: c.start, length: c.duration, anchor: c.anchor)
                if let was, staying.clips.contains(was.id) { still.append(one); continue }
                let by = t.kind == .audio ? step(was, from: one.from) : nil
                if let by { steps[c.id] = by }
                if let m = c.anchor, marks.contains(m) { tied[m, default: []].append((t.id, one)) }
                else if let by { groups.append(Group(clips: [(t.id, one)], by: by, step: c.id)) }
                else { loose[t.id, default: []].append(one) }
            }
            // Only where a command put something held right on it does it make room.
            for c in still { put(c, at: lanes[t.id]!.free(from: c.from, c.length), on: t.id) }
        }

        // Markers, with what is anchored to them, go as the sounds that keep step do: whole or not at all.
        for m in old.markers where marks.contains(m.id) && !staying.markers.contains(m.id) {
            let by = shots.shift(at: m.time)?.by ?? .zero, clips = tied[m.id] ?? []
            if !clips.isEmpty { groups.append(Group(marker: m, clips: clips, by: by, step: clips.first { steps[$0.clip.id] == by }?.clip.id)) }
            else if by != .zero, m.time + by >= .zero { out.markers[m.id.raw] = m.time + by }
        }
        func clash(_ g: Group, _ by: Time, in lanes: [EntityID: Lane]) -> (past: EntityID, by: Time)? {
            for (t, c, at) in g.at(by) { if let hit = lanes[t]!.hit(at, c.length) { return (hit.id, hit.end - c.from) } }
            return nil
        }
        groups.sort { ($0.step == nil ? 1 : 0, $0.clips[0].clip.from) < ($1.step == nil ? 1 : 0, $1.clips[0].clip.from) }
        var goes: [Group] = [], stays: [Group] = []
        for g in groups {
            if g.by == .zero || g.at(g.by).contains(where: { $0.at < .zero }) || g.marker.map({ $0.time + g.by < .zero }) == true { stays.append(g) } else { goes.append(g) }
        }
        // One that stays can be in the way of the next, which then stays too. Of
        // two that keep step and come down on one another the later one does.
        var settled = lanes, next = stays
        repeat {
            for g in next { for (t, c, at) in g.at(.zero) where settled[t]!.hit(at, c.length) == nil { settled[t]!.add(at, c.length, c.id) } }
            next = []
            var left: [Group] = [], taken = settled
            for var g in goes {
                if let hit = clash(g, g.by, in: g.step == nil ? settled : taken) {
                    g.past = hit.past
                    next.append(g)
                } else {
                    left.append(g)
                    if g.step != nil { for (t, c, at) in g.at(g.by) { taken[t]!.add(at, c.length, c.id) } }
                }
            }
            goes = left
            stays += next
        } while !next.isEmpty
        let going = Set(goes.map { $0.clips[0].clip.id })
        for var g in (stays + goes).sorted(by: { ($0.step == nil ? 1 : 0) < ($1.step == nil ? 1 : 0) }) {
            var by = going.contains(g.clips[0].clip.id) ? g.by : .zero
            // Something was pushed there since: back to where it was, if that is free.
            if by != .zero, let hit = clash(g, by, in: lanes), clash(g, .zero, in: lanes) == nil { (g.past, by) = (hit.past, .zero) }
            // What is held came down on it: on by as little as lets all of it fit.
            while let hit = clash(g, by, in: lanes) { (g.past, by) = (hit.past, hit.by) }
            for (t, c, at) in g.at(by) { put(c, at: at, on: t) }
            if let m = g.marker, by != .zero { out.markers[m.id.raw] = m.time + by }
            if let id = g.step, by != g.by { out.apart.append(.init(sound: name(id), past: g.past.map { (name($0), $0) }, moved: by != .zero)) }
        }

        for (track, clips) in loose {
            let wanted = clips.map { c -> (at: Time, clip: Loose) in
                let by = shots.shift(at: c.from)
                // A shot that lands on this very track is beside it now, not under it.
                return (Time.max(.zero, c.from + (by.flatMap { $0.track == track ? nil : $0.by } ?? .zero)), c)
            }
            // Where two meet, the later one makes room.
            for (at, c) in wanted.sorted(by: { ($0.at, $0.clip.from, $0.clip.id.raw) < ($1.at, $1.clip.from, $1.clip.id.raw) }) { put(c, at: lanes[track]!.free(from: at, c.length), on: track) }
        }
        return out
    }

    private func name(_ id: EntityID) -> String { new.tracks.lazy.flatMap(\.clips).first { $0.id == id }.map { Landing.name($0, in: new) } ?? "a clip" }

    /// Where the first moment of `c` was in the clip it is, or was cut from.
    private static func start(of c: Clip, in was: Clip, _ rate: FrameRate) -> Time {
        if c.sourceStart == was.sourceStart { return was.start }
        if c.sourceEnd == was.sourceEnd { return was.end - c.duration }
        return (was.start + Time(ticks: Int64((Double((c.sourceStart - was.sourceStart).ticks) / was.speed).rounded()))).snapped(to: rate)
    }
}

/// What is taken on one track, in order.
private struct Lane {
    private var spans: [(start: Time, end: Time, id: EntityID)]

    init(_ clips: [Clip]) { spans = clips.map { ($0.start, $0.end, $0.id) } }

    /// The first one that ends after `t`.
    private func index(after t: Time) -> Int {
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if spans[mid].end <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// What is there already; nil when it is free.
    func hit(_ t: Time, _ length: Time) -> (start: Time, end: Time, id: EntityID)? {
        let i = index(after: t)
        return i < spans.count && spans[i].start < t + length ? spans[i] : nil
    }

    /// The first place from `t` on with room for that much.
    func free(from t: Time, _ length: Time) -> Time {
        var t = t
        while let past = hit(t, length) { t = past.end }
        return t
    }

    mutating func add(_ t: Time, _ length: Time, _ id: EntityID) { spans.insert((t, t + length, id), at: index(after: t)) }
}
