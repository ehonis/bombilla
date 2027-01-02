import Foundation
import Testing
@testable import EditorCore

/// Random edits by hand, with titles, cues, music, markers and the sounds of
/// shots over the main track. After each one:
///
/// - the main track has no more black than before, and none at all when it had none;
/// - a sound of its own shot is in step with it, or was left where it was and is named;
/// - what was held is where the commands put it;
/// - music, and all else that stays, is where it was;
/// - a marker and what is anchored to it are as far apart as before;
/// - a title, a cue or a marker is on its moment of footage, or right behind
///   the clip that pushed it on;
/// - nothing overlaps.
@Suite struct GesturePropertyTests {
    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func film(_ g: inout Random) throws -> Project {
        var p = makeProject()
        p.tracks.insert(Track(id: "over", kind: .overlay, name: "Titles"), at: 1)
        p.tracks.insert(Track(id: "fx", kind: .audio, name: "Sounds"), at: 2)
        func time(_ r: ClosedRange<Double>) -> Time { Time(seconds: Double.random(in: r, using: &g)).snapped(to: .fps60) }
        for i in 0..<Int.random(in: 3...9, using: &g) {
            // Some show the same footage as another.
            let from = Bool.random(using: &g) ? s(20) : time(0...40)
            try run(&p, AddClip(track: "main", asset: "cam", sourceStart: from, sourceDuration: time(0.5...5), id: EntityID("s\(i)")))
        }
        let end = p.duration.seconds
        // Some have their own sound on a lane, from before them or beyond them; one is long.
        p.tracks.append(Track(id: "voice", kind: .audio, name: "Voices"))
        for (i, c) in p.tracks[0].clips.enumerated() where Bool.random(using: &g) {
            let early = Time.min(time(0...1), Time.min(c.sourceStart, c.start)), long = Int.random(in: 0..<4, using: &g) == 0 ? time(5...15) : time(0...1)
            _ = try? run(&p, AddClip(track: "voice", asset: "cam", start: c.start - early, sourceStart: c.sourceStart - early, sourceDuration: c.duration + early + long, id: EntityID("voice\(i)")))
        }
        for (track, n, most) in [("over", 7, 2.5), ("fx", 6, 1.5), ("music", 2, 12)] as [(EntityID, Int, Double)] {
            for i in 0..<n { _ = try? run(&p, AddClip(track: track, asset: track == "over" ? "cam" : "song", start: time(0...end), sourceDuration: time(0.1...most), id: EntityID("\(track)\(i)"))) }
        }
        for i in 0..<5 {
            try run(&p, AddMarker(time: time(0...end), name: "m\(i)", id: EntityID("m\(i)")))
            for c in p.tracks.filter({ $0.kind != .main }).flatMap(\.clips).shuffled(using: &g).prefix(Int.random(in: 0...2, using: &g)) where i < 3 { try run(&p, SetClipAnchor(ids: [c.id], marker: EntityID("m\(i)"))) }
        }
        if Int.random(in: 0..<4, using: &g) == 0 { try run(&p, SetTrack(id: "fx", locked: true)) }
        return p
    }

    static func edit(_ p: Project, _ g: inout Random) -> [any EditorCommand] {
        let main = p.tracks[0], open = p.tracks.filter { !$0.locked }.flatMap(\.clips)
        func time(_ r: ClosedRange<Double>) -> Time { Time(seconds: Double.random(in: r, using: &g)).snapped(to: .fps60) }
        let t = time(0...main.end.seconds)
        guard let shot = main.clips.randomElement(using: &g) else { return [] }
        // A shot, and some of what lies over the film.
        let held = Set([shot.id] + open.shuffled(using: &g).prefix(Int.random(in: 0...3, using: &g)).map(\.id))
        switch Int.random(in: 0..<16, using: &g) {
        case 0: return [RemoveClips(ids: [shot.id])]
        case 1: return [DeleteRange(start: t, end: t + time(0.1...3))]
        case 2: return [DeleteToClipEdge(time: t, side: Bool.random(using: &g) ? .left : .right)]
        case 3: return [TrimClip(id: shot.id, edge: Bool.random(using: &g) ? .start : .end, by: time(-2...2), mode: .ripple)]
        case 4: return [AddClip(track: "main", asset: "cam", start: t, sourceStart: time(0...40), sourceDuration: time(0.5...3), mode: .insert)]
        case 5: return [SetClipSpeed(ids: [shot.id], speed: [0.5, 1, 2].randomElement(using: &g)!)]
        case 6: return [FreezeFrame(time: t, duration: time(0.5...2))]
        case 7: return ((try? HandEdit.nudge(held, frames: Bool.random(using: &g) ? 1 : -1, in: p).commands) ?? [])
        case 8, 9:
            // One sound put in exactly where the mouse is: moved, copied or from outside.
            guard let lane = p.tracks.filter({ $0.kind == .audio && !$0.locked }).randomElement(using: &g) else { return [] }
            let exact = Landing.Way(exact: true, pull: s(0.3), follows: true), ids = Landing.IDs()
            guard let c = lane.clips.randomElement(using: &g), Int.random(in: 0..<3, using: &g) > 0 else {
                return Landing.add([.init(p.media[1], clip: EntityID("new\(t.ticks)"), range: TimeRange(start: .zero, duration: time(0.1...1)))], at: t, mouse: t, exact, ids: ids, in: p) { _ in .track(lane.id) }.commands
            }
            if Bool.random(using: &g) { return Landing.move(c.id, held: [c.id], to: t, mouse: t, lane: .track(lane.id), exact, ids: ids, in: p).commands }
            let copies = Landing.copies(of: [c.id], ids: ids, in: p)
            return Landing.put(copies, lead: copies[0].clip.id, to: t, mouse: t, lane: .track(lane.id), exact, ids: ids, in: p).commands
        case 10, 11, 12:
            // Held by what lies over the shot.
            let over = held.subtracting(main.clips.map(\.id)).sorted()
            guard let id = over.randomElement(using: &g), let (k, _) = try? p.locate(clip: id) else { return [] }
            let way = Landing.Way(exact: Bool.random(using: &g), pull: s(0.3), follows: true)
            // Often with a shot from elsewhere, and as a copy too.
            let held = Bool.random(using: &g) ? held.union([main.clips.randomElement(using: &g)!.id]) : held
            let lane = Int.random(in: 0..<4, using: &g) == 0 ? Landing.Lane.new(p.tracks[k].kind) : .track(p.tracks[k].id)
            if Bool.random(using: &g) {
                let ids = Landing.IDs(), lead = p.copied(held).firstIndex { $0.clip.id == id }!, copies = Landing.copies(of: held, ids: ids, in: p)
                return Landing.put(copies, lead: copies[lead].clip.id, to: t, mouse: t, lane: lane, way, ids: ids, in: p).commands
            }
            return Landing.move(id, held: held, to: t, mouse: t, lane: lane, way, ids: .init(), in: p).commands
        default:
            let way = Landing.Way(Int.random(in: 0..<5, using: &g) == 0 ? .overwrite : .makeRoom, exact: Int.random(in: 0..<4, using: &g) == 0, pull: s(0.3), follows: true)
            return Landing.move(shot.id, held: held, to: t, mouse: t + Time(ticks: shot.duration.ticks / 2), lane: .track("main"), way, ids: .init(), in: p).commands
        }
    }

    /// The moment of footage under a time of the main track: the shot, and where in its file.
    static func moment(_ p: Project, _ t: Time) -> (shot: Clip, at: Double)? {
        p.tracks[0].clipIndex(containing: t).map { let c = p.tracks[0].clips[$0]; return (c, c.sourceStart.seconds + (t - c.start).seconds * c.speed) }
    }

    @Test(arguments: 0..<500)
    func everythingKeepsItsPlaceInTheFilm(_ seed: Int) throws {
        var g = Random(state: UInt64(seed) &* 7919 &+ 5)
        var p = try Self.film(&g), done = 0
        for step in 0..<12 {
            let commands = Self.edit(p, &g)
            guard !commands.isEmpty else { continue }
            var q = p, bare = p, held = Set<EntityID>()
            do {
                for var c in commands.following(in: p) {
                    try c.prepare(in: q)
                    try c.apply(to: &q)
                    guard var f = c as? any FollowsShots else { continue }
                    held.formUnion(f.own)
                    f.follow = nil
                    try f.apply(to: &bare)
                }
            } catch is EditorError { continue }
            done += 1
            let along = commands.following(in: p).follows
            #expect(along.refusal == nil, "seed \(seed) step \(step): done although \(along.refusal ?? "")")
            let bad = Self.wrong(p, q, bare, held, said: along.stayed, commands)
            #expect(bad.isEmpty, "seed \(seed) step \(step), \(commands.map(\.name)): \(bad.prefix(4).joined(separator: "; "))")
            if !bad.isEmpty { return }
            p = q
        }
        #expect(done > 0)
    }

    /// Put in exactly, moved or copied, by whichever clip the mouse has: the same as by the shot that one lies on.
    @Test(arguments: 0..<300)
    func theHandHasNoSayInTheFilm(_ seed: Int) throws {
        var g = Random(state: UInt64(seed) &* 104_729 &+ 11)
        let p = try Self.film(&g), main = p.tracks[0], open = p.tracks.filter { !$0.locked && $0.kind != .main }
        for _ in 0..<6 {
            let shots = main.clips.shuffled(using: &g).prefix(Int.random(in: 1...3, using: &g)).sorted { $0.start < $1.start }
            let over = open.flatMap(\.clips).shuffled(using: &g).prefix(3), held = Set(shots.map(\.id) + over.map(\.id))
            let by = Time(seconds: Double.random(in: -6...6, using: &g)).snapped(to: .fps60), follows = Bool.random(using: &g), copied = Bool.random(using: &g)
            func put(_ c: Clip) throws -> [TimeRange]? {
                var q = p
                let track = p.tracks[try p.locate(clip: c.id).track], ids = Landing.IDs(), way = Landing.Way(exact: true, follows: follows), to = c.start + by, m: Landing.Move
                if copied {
                    let copies = Landing.copies(of: held, ids: ids, in: p), lead = p.copied(held).firstIndex { $0.clip.id == c.id }!
                    m = Landing.put(copies, lead: copies[lead].clip.id, to: to, mouse: to, lane: .track(track.id), way, ids: ids, in: p)
                } else { m = Landing.move(c.id, held: held, to: to, mouse: to, lane: .track(track.id), way, ids: ids, in: p) }
                if m.why != nil { return nil }
                do { for var c in follows ? m.commands.following(in: p) : m.commands { try c.prepare(in: q); try c.apply(to: &q) } } catch is EditorError { return nil }
                return q.tracks[0].clips.map(\.range)
            }
            for c in over {
                let shot = shots.first { $0.range.contains(c.start) } ?? shots[0], (mine, right) = (try put(c), try put(shot))
                #expect(mine == right, "seed \(seed), \(copied ? "copied" : "moved") by \(c.id), not by \(shot.id)")
            }
        }
    }

    static func wrong(_ p: Project, _ q: Project, _ bare: Project, _ held: Set<EntityID>, said: String?, _ commands: [any EditorCommand]) -> [String] {
        var out: [String] = []
        func find(_ id: EntityID, _ p: Project) -> Clip? { (try? p.locate(clip: id)).map { p.tracks[$0.track].clips[$0.clip] } }
        for t in q.tracks { for (a, b) in zip(t.clips, t.clips.dropFirst()) where a.end > b.start { out.append("\(a.id) over \(b.id)") } }
        for id in held where find(id, q)?.start != find(id, bare)?.start { out.append("\(id) is not where the hand put it") }
        // What lands leaves no black in the film; past its end is where a hand may put it.
        func black(_ p: Project) -> Int {
            let clips = p.tracks[0].clips, last = clips.lastIndex { !held.contains($0.id) } ?? -1
            return clips.indices.filter { $0 <= last && clips[$0].start != ($0 == 0 ? .zero : clips[$0 - 1].end) }.count
        }
        // Put in exactly on another lane, without a shot, it moves on what comes after it there.
        let film = Set(p.tracks[0].clips.map(\.id)), lanes = held.isDisjoint(with: film) && p.tracks[0] == q.tracks[0] && commands.contains { ($0 as? MoveClip)?.mode == .insert || ($0 as? PasteClips)?.mode == .insert || ($0 as? AddClip)?.mode == .insert }
            ? Set(q.tracks.filter { $0.clips.contains { held.contains($0.id) } }.map(\.id)) : []
        let covers = commands.contains { ($0 as? MoveClip)?.mode == .overwrite }
        if !covers, black(p) == 0, black(q) > 0 { out.append("black in the film") }
        // A sound in step with a shot that is still whole and at the same speed.
        // One that begins in the second half of a shot that was cut in two is in step with that half.
        let known = Set(p.tracks.flatMap(\.clips).map(\.id))
        func rest(of shot: Clip, at t: Time) -> Clip? {
            guard t >= shot.start, let (_, at) = moment(p, t) else { return nil }
            return q.tracks[0].clips.first { !known.contains($0.id) && !held.contains($0.id) && $0.sourceEnd == shot.sourceEnd && abs($0.speed / shot.speed - 1) < 0.001 && $0.sourceStart.seconds <= at + 1e-5 }
        }
        let sounds = p.inStep(besides: held)
        for t in p.tracks where t.kind == .audio && !t.locked {
            for c in t.clips where sounds.contains(c.id) && c.anchor == nil {
                guard let now = find(c.id, q), now.sourceStart == c.sourceStart, let i = p.tracks[0].shot(of: c, frame: s(1.0 / 60)), case let shot = p.tracks[0].clips[i],
                      let there = rest(of: shot, at: c.start) ?? find(shot.id, q), abs(there.speed / shot.speed - 1) < 0.001, there.sourceStart == shot.sourceStart || there.sourceEnd == shot.sourceEnd else { continue }
                let off = { (a: Clip, b: Clip) in (a.start - b.start).seconds - (a.sourceStart - b.sourceStart).seconds / b.speed }
                if abs(off(now, there) - off(c, shot)) < 1.0 / 60 + 1e-6 { continue }
                if now.start != c.start { out.append("\(c.id) is out of step, and went from \(c.start.seconds) to \(now.start.seconds)") }
                else if said == nil { out.append("\(c.id) is out of step, and nothing says so") }
            }
        }
        let staying = p.staying(besides: held), frame = 1.0 / 60 + 1e-6
        // Its moment is where it was: what shows it now is the same file at the same place, at that distance.
        func kept(_ was: Time, _ now: Time) -> Bool {
            guard let (shot, at) = moment(p, was) else { return now == was }
            // The rest of a shot that was cut has a new id. With two that end on the
            // same footage nothing here tells whose it is (`GestureTests` does).
            let known = Set(p.tracks.flatMap(\.clips).map(\.id)), twins = p.tracks[0].clips.contains { $0.id != shot.id && $0.asset == shot.asset && $0.sourceEnd == shot.sourceEnd }
            let shows = q.tracks.flatMap(\.clips).filter { c in
                (c.id == shot.id || !known.contains(c.id) && !held.contains(c.id) && abs(c.speed / shot.speed - 1) < 0.001 && abs((c.sourceEnd - shot.sourceEnd).ticks) <= 1)
                    && c.sourceStart.seconds <= at + 1e-5 && c.sourceEnd.seconds > at + 1e-5
            }
            if twins, now == was { return true }
            // This moment of it is gone.
            if shows.isEmpty { return true }
            return shows.contains { abs($0.start.seconds + (at - $0.sourceStart.seconds) / $0.speed - now.seconds) <= frame }
        }
        for t in p.tracks where t.kind != .main {
            for c in t.clips where !held.contains(c.id) {
                guard let now = find(c.id, q) else { continue }   // covered
                if t.locked || staying.clips.contains(c.id) {
                    // Cut from the front by what was put over it, it starts later and shows the same there.
                    if now.start - c.start != now.sourceStart - c.sourceStart { out.append("\(c.id) stays, and went from \(c.start.seconds) to \(now.start.seconds)") }
                } else if let m = c.anchor, let was = p.markers.first(where: { $0.id == m }), let there = q.markers.first(where: { $0.id == m }) {
                    if now.start - c.start != there.time - was.time, now.sourceStart == c.sourceStart { out.append("\(c.id) went \((now.start - c.start).seconds), and \(m) \((there.time - was.time).seconds)") }
                } else if !lanes.contains(t.id), !sounds.contains(c.id), now.sourceStart == c.sourceStart, !kept(c.start, now.start), q.tracks.first(where: { $0.id == t.id })?.clips.contains(where: { $0.end == now.start }) != true {
                    out.append("\(c.id) went from \(c.start.seconds) to \(now.start.seconds), off its moment")
                }
            }
        }
        for m in p.markers where !p.tracks.contains(where: { $0.clips.contains { $0.anchor == m.id } }) {
            if let now = q.markers.first(where: { $0.id == m.id }), !kept(m.time, now.time) { out.append("\(m.id) went from \(m.time.seconds) to \(now.time.seconds), off its moment") }
        }
        return out
    }
}
