import Testing
@testable import EditorCore

extension LandingTests {
    private func film(_ clips: [(String, String, Double, Double)]) throws -> Project {
        var p = makeProject()
        p.tracks.insert(Track(id: "over", kind: .overlay, name: "Over"), at: 1)
        for (track, id, at, length) in clips {
            try run(&p, AddClip(track: EntityID(track), asset: track == "music" ? "song" : "cam",
                                start: s(at), sourceDuration: s(length), id: EntityID(id)))
        }
        return p
    }

    @Test func touchingClipsPushAsOneAtTheFrontAndAtACut() throws {
        for (track, count, cut) in [("over", 1, 0.0), ("over", 10, 4), ("music", 3, 4)] {
            let full = (0..<count).map { (track, "k\($0)", Double($0) * 4, 4.0) }
            let at = count == 10 ? 50.0 : Double(count) * 4
            let p = try film(full + [(track, "a", at, 2), (track, "b", at + 2, 2)])
            let lane = EntityID(track)
            let hand = try moved(p, "a", ["a", "b"], to: cut, lane).project
            let agent = try apply([MoveClip(id: "b", start: s(cut + 2), mode: .push, along: ["a"])], to: p)
            for q in [hand, agent] {
                let i = try q.trackIndex(lane), k = Int(cut / 4)
                let clips = q.tracks[i].clips
                #expect(clips[k].id == "a" && clips[k + 1].id == "b")
                #expect(clips[k].start == s(cut) && clips[k + 1].start == s(cut + 2))
                #expect(clips[k + 2].start == s(cut + 4))
            }
        }
    }

    @Test func mainTakesTheBlockAtACutFromEitherTrack() throws {
        let p = try film([("main", "c0", 0, 4), ("main", "c1", 4, 3), ("main", "c2", 7, 4),
                          ("over", "x", 2, 2), ("over", "y", 4, 2)])
        for (a, b, cut) in [(EntityID("c1"), EntityID("c2"), 0.0), ("x", "y", 4.0)] {
            let hand = try moved(p, a, [a, b], to: cut, "main").project
            let agent = try apply([MoveClip(id: a, start: s(cut), track: "main", mode: .push, along: [b])], to: p)
            let i = cut == 0 ? 0 : 1
            #expect(hand.tracks == agent.tracks)
            #expect(agent.tracks[0].clips[i].id == a && agent.tracks[0].clips[i + 1].id == b)
            #expect(agent.tracks[0].clips[i].start == s(cut))
        }
    }

    @Test func clipsFromDifferentTracksTouchOnArrival() throws {
        let p = try film([("over", "other", 0, 4), ("over", "a", 4, 2), ("main", "b", 6, 2)])
        let q = try apply([MoveClip(id: "b", start: s(2), track: "over", mode: .push, along: ["a"])], to: p)
        #expect(map(q, "over") == ["a 0.0-2.0", "b 2.0-4.0", "other 4.0-8.0"])
    }

    @Test func titleMakesRoomWithoutExtendingMainPastItsLastCut() throws {
        let p = try film([("main", "a", 0, 4), ("main", "b", 4, 4), ("main", "c", 8, 4),
                          ("over", "x", 2, 2), ("over", "z", 9, 4)])
        let hand = try moved(p, "a", ["a", "x"], to: 9, mouse: 11, "main").project
        let agent = try apply([MoveClip(id: "a", start: s(8), mode: .push, along: ["x"], ripple: true)], to: p)
        #expect(hand.tracks == agent.tracks)
        #expect(map(hand, "main") == ["b 0.0-4.0", "c 4.0-8.0", "a 8.0-12.0"])
        #expect(map(hand, "over") == ["x 10.0-12.0", "z 12.0-16.0"])
    }

    @Test func aCopyAtTheEndOfMainPushesTheTitleInItsWay() throws {
        let p = try film([("main", "a", 0, 4), ("main", "b", 4, 4), ("over", "x", 2, 2), ("over", "z", 9, 4)])
        let ids = Landing.IDs(), copies = Landing.copies(of: ["a", "x"], ids: ids, in: p)
        let lead = try #require(copies.first { $0.track == "main" })
        let move = Landing.put(copies, lead: lead.clip.id, to: s(9), mouse: s(11), lane: .track("main"), .init(), ids: ids, in: p)
        let q = try apply(move.commands, to: p)
        #expect(q.tracks[0].clips.map(\.start) == [s(0), s(4), s(8)])
        #expect(q.tracks[1].clips.map(\.start) == [s(2), s(10), s(12)])
    }

    @Test func mainDecidesWhenNoCutIsFreeOnTheOtherTrack() throws {
        let p = try film([("main", "b", 0, 4), ("main", "c", 4, 4), ("over", "a", 2, 2),
                          ("music", "bed", 0, 3), ("music", "x", 3, 2), ("music", "z", 5, 10)])
        let q = try apply([MoveClip(id: "a", start: s(4), track: "main", mode: .push, along: ["x"])], to: p)
        #expect(map(q, "main") == ["b 0.0-4.0", "a 4.0-6.0", "c 6.0-10.0"])
        #expect(map(q, "music") == ["bed 0.0-3.0", "x 5.0-7.0", "z 7.0-17.0"])
    }

    @Test func titleFollowsTheHeldClipWhenMainPacksSeparatedClips() throws {
        let p = try film([("main", "a", 0, 4), ("main", "b", 4, 4), ("main", "c", 8, 4),
                          ("main", "d", 12, 4), ("over", "x", 9, 2)])
        let held: Set<EntityID> = ["a", "c", "x"]
        let hand = try moved(p, "c", held, to: 15, mouse: 17, "main").project
        let agent = try apply([MoveClip(id: "c", start: s(12), mode: .push, along: ["x", "a"], ripple: true)], to: p)
        for q in [hand, agent] {
            #expect(map(q, "main") == ["b 0.0-4.0", "d 4.0-8.0", "a 8.0-12.0", "c 12.0-16.0"])
            #expect(map(q, "over") == ["x 13.0-15.0"])
        }

        // A copy leaves the originals in place. Check the same cut and an append.
        let ids = Landing.IDs(), copies = Landing.copies(of: held, ids: ids, in: p)
        let lead = try #require(copies.first { $0.track == "main" && $0.clip.start == s(8) })
        for cut in [8.0, 16.0] {
            let put = Landing.put(copies, lead: lead.clip.id, to: s(cut), mouse: s(cut + 0.5), lane: .track("main"), .init(), ids: ids, in: p)
            let q = try apply(put.commands, to: p)
            let main = q.tracks[0].clips
            #expect(main.first?.start == .zero && !Landing.apart(main))
            #expect(main.first { $0.id == lead.clip.id }?.start == s(cut + 4))
            #expect(q.tracks[1].clips.map(\.start) == [s(9), s(cut + 5)])
        }
    }

    @Test func packingOverlappingSourcesStopsTheWholeGroupAtZero() throws {
        let p = try film([("main", "a", 0, 4), ("main", "b", 4, 4), ("over", "x", 1, 2), ("music", "tap", 2, 1)])
        // Relative to x at 1, the four seconds of a would start at -3.
        let hand = try moved(p, "x", ["a", "x", "tap"], to: 0, mouse: 0.5, "main").project
        let agent = try apply([MoveClip(id: "x", start: .zero, track: "main", mode: .push, along: ["tap", "a"], ripple: true)], to: p)
        for q in [hand, agent] {
            #expect(map(q, "main") == ["a 0.0-4.0", "x 4.0-6.0", "b 6.0-10.0"])
            #expect(map(q, "music") == ["tap 5.0-6.0"])
        }
    }

    @Test func randomGroupsKeepMainClosedAndFindTheNearestGapToTheHand() throws {
        var seed: UInt64 = 57
        func pick(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % n
        }
        for _ in 0..<500 {
            var list: [(String, String, Double, Double)] = []
            for track in ["main", "over", "music"] {
                var at = 0
                for i in 0..<5 {
                    if track != "main" { at += pick(3) }
                    let length = 1 + pick(4)
                    list.append((track, "\(track)\(i)", Double(at), Double(length)))
                    at += length
                }
            }
            let p = try film(list), all = p.tracks.flatMap(\.clips)
            let lead = all[pick(all.count)], lane = p.tracks[try p.locate(clip: lead.id).0].id
            var held: Set<EntityID> = [lead.id]
            while held.count < 3 { held.insert(all[pick(all.count)].id) }
            let want = Double(pick(24)), mouse = want + lead.duration.seconds / 2
            let hand = try moved(p, lead.id, held, to: want, mouse: mouse, lane).project
            let ids = Landing.IDs(), copies = Landing.copies(of: held, ids: ids, in: p)
            let copy = try #require(copies.first { $0.track == lane && $0.clip.start == lead.start })
            let put = Landing.put(copies, lead: copy.clip.id, to: s(want), mouse: s(mouse), lane: .track(lane), .init(), ids: ids, in: p)
            let agent = try apply([MoveClip(id: lead.id, start: s(want), mode: .push, along: held.subtracting([lead.id]).sorted(), ripple: true)], to: p)
            let block = p.tracks[0].clips.filter { held.contains($0.id) }.map(\.id)
            let anchor = block.contains(lead.id) ? lead.id : block.first
            for q in [hand, agent, try apply(put.commands, to: p)] {
                let main = q.tracks[0].clips
                #expect(main.first?.start == .zero && !Landing.apart(main))
                let sorted = all.filter { held.contains($0.id) }
                let placed = q.tracks.flatMap(\.clips)
                var shifts = Set<Time>()
                for (i, c) in sorted.enumerated() {
                    if block.contains(c.id), c.id != anchor { continue }
                    let key = placed.count > all.count ? copies[i].clip.id : c.id
                    let there = try #require(placed.first { $0.id == key })
                    shifts.insert(there.start - c.start)
                }
                #expect(shifts.count == 1)
            }
            guard block.isEmpty else { continue }
            // Exhaustive reference on a whole-second grid. Only the front of a
            // run of touching clips has to find a gap or a cut.
            let by = s(want) - lead.start
            let valid = (-30...30).map { s(Double($0)) }.filter { shift in
                p.tracks.allSatisfy { t in
                    let block = t.clips.filter { held.contains($0.id) }
                    let rest = t.clips.filter { !held.contains($0.id) }
                    for (i, c) in block.enumerated() where i == 0 || block[i - 1].end != c.start {
                        let at = c.start + shift
                        if at < .zero { return false }
                        if at == .zero || rest.contains(where: { $0.end == at }) { continue }
                        var end = c.end
                        for next in block.dropFirst(i + 1) where next.start == end { end = next.end }
                        if rest.contains(where: { $0.start < end + shift && $0.end > at }) { return false }
                    }
                    return true
                }
            }
            let best = try #require(valid.min { abs(($0 - by).ticks) < abs(($1 - by).ticks) })
            for q in [hand, agent] {
                for c in all where held.contains(c.id) {
                    let (i, k) = try q.locate(clip: c.id)
                    #expect(q.tracks[i].clips[k].start == c.start + best)
                }
            }
        }
    }
}
