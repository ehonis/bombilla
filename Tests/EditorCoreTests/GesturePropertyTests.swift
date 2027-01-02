import Foundation
import Testing
@testable import EditorCore

/// Random edits of the main track by hand, with titles, cues, music and
/// markers over it. After each one:
///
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
        switch Int.random(in: 0..<12, using: &g) {
        case 0: return [RemoveClips(ids: [shot.id])]
        case 1: return [DeleteRange(start: t, end: t + time(0.1...3))]
        case 2: return [DeleteToClipEdge(time: t, side: Bool.random(using: &g) ? .left : .right)]
        case 3: return [TrimClip(id: shot.id, edge: Bool.random(using: &g) ? .start : .end, by: time(-2...2), mode: .ripple)]
        case 4: return [AddClip(track: "main", asset: "cam", start: t, sourceStart: time(0...40), sourceDuration: time(0.5...3), mode: .insert)]
        case 5: return [SetClipSpeed(ids: [shot.id], speed: [0.5, 1, 2].randomElement(using: &g)!)]
        case 6: return [FreezeFrame(time: t, duration: time(0.5...2))]
        case 7: return ((try? HandEdit.nudge(held, frames: Bool.random(using: &g) ? 1 : -1, in: p).commands) ?? [])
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
            let bad = Self.wrong(p, q, bare, held)
            #expect(bad.isEmpty, "seed \(seed) step \(step), \(commands.map(\.name)): \(bad.prefix(4).joined(separator: "; "))")
            if !bad.isEmpty { return }
            p = q
        }
        #expect(done > 0)
    }

    static func wrong(_ p: Project, _ q: Project, _ bare: Project, _ held: Set<EntityID>) -> [String] {
        var out: [String] = []
        func find(_ id: EntityID, _ p: Project) -> Clip? { (try? p.locate(clip: id)).map { p.tracks[$0.track].clips[$0.clip] } }
        for t in q.tracks { for (a, b) in zip(t.clips, t.clips.dropFirst()) where a.end > b.start { out.append("\(a.id) over \(b.id)") } }
        for id in held where find(id, q)?.start != find(id, bare)?.start { out.append("\(id) is not where the hand put it") }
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
                } else if now.sourceStart == c.sourceStart, !kept(c.start, now.start), q.tracks.first(where: { $0.id == t.id })?.clips.contains(where: { $0.end == now.start }) != true {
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
