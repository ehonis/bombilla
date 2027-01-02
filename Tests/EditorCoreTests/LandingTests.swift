import Foundation
import Testing
@testable import EditorCore

/// Where clips land, and how the ones already there make room.
@Suite struct LandingTests {
    /// Main: a, b, c of 4 s each. Over: x 2-4, y 4-6, z 10-12. Music: m 0-10.
    func project() throws -> Project {
        var p = makeProject()
        p.tracks.insert(Track(id: "over", kind: .overlay, name: "Over"), at: 1)
        p.media.append(MediaAsset(id: "still", path: "/x/a.png", name: "a.png", fingerprint: "3",
                                  info: MediaInfo(duration: MediaAsset.stillDuration, video: VideoInfo(width: 10, height: 10, frameRate: 0, codec: "image/png"), audio: nil), kind: .image))
        for (i, id) in ["a", "b", "c"].enumerated() {
            try run(&p, AddClip(track: "main", asset: "cam", start: s(Double(i) * 4), sourceStart: s(Double(i) * 10 + 5), sourceDuration: s(4), id: EntityID(id)))
        }
        for (id, at) in [("x", 2.0), ("y", 4), ("z", 10)] {
            try run(&p, AddClip(track: "over", asset: "cam", start: s(at), sourceStart: s(at), sourceDuration: s(2), id: EntityID(id)))
        }
        try run(&p, AddClip(track: "music", asset: "song", start: s(0), sourceDuration: s(10), id: "m"))
        return p
    }

    func map(_ p: Project, _ track: EntityID) -> [String] {
        p.tracks.first { $0.id == track }!.clips.map { "\($0.id) \($0.start.seconds)-\($0.end.seconds)" }
    }

    func apply(_ cs: [any EditorCommand], to p: Project) throws -> Project {
        var q = p
        for c in cs { try run(&q, c) }
        return q
    }

    /// With a short file in the pool.
    func short(_ p: Project, _ seconds: Double) throws -> Project {
        var p = p
        p.media.append(MediaAsset(id: "short", path: "/x/s.mov", name: "s.mov", fingerprint: "4", info: MediaInfo(duration: s(seconds), video: try p.asset("cam").info.video, audio: nil)))
        return p
    }

    func add(_ track: EntityID, _ p: Project, start: Double, _ way: Landing.Way = .init(), count: Int = 1) throws -> Project {
        let a = try p.asset("short")
        let items = (0..<count).map { Landing.Item(a, clip: EntityID("new\($0)")) }
        return try apply(Landing.add(items, at: s(start), mouse: s(start), way, ids: .init(), in: p) { _ in .track(track) }.commands, to: p)
    }

    // MARK: the commands

    @Test func pushMovesOnlyWhatIsInTheWayAndCutsNothing() throws {
        var p = try short(project(), 3)
        try run(&p, AddClip(track: "over", asset: "short", start: s(3), mode: .push, id: "new"))
        // x was in the way and goes after it, y follows; z (10) has room and stays.
        #expect(map(p, "over") == ["new 3.0-6.0", "x 6.0-8.0", "y 8.0-10.0", "z 10.0-12.0"])
        #expect(map(p, "main") == ["a 0.0-4.0", "b 4.0-8.0", "c 8.0-12.0"])
    }

    @Test func overwriteCutsWhatItCoversAndKeepsTheRestInPlace() throws {
        var p = try short(project(), 3)
        try run(&p, AddClip(track: "over", asset: "short", start: s(3), mode: .overwrite, id: "new"))
        // x loses its end, y all of itself.
        #expect(map(p, "over") == ["x 2.0-3.0", "new 3.0-6.0", "z 10.0-12.0"])
        try run(&p, AddClip(track: "main", asset: "short", start: s(6), mode: .overwrite, id: "two"))
        // c loses its start and is still c, showing what it showed then.
        #expect(map(p, "main") == ["a 0.0-4.0", "b 4.0-6.0", "two 6.0-9.0", "c 9.0-12.0"])
        #expect(p.tracks[0].clips[3].sourceStart == s(26))
        #expect(map(p, "music") == ["m 0.0-10.0"])
    }

    @Test func overwriteInsideAClipLeavesBothItsEnds() throws {
        var p = try short(project(), 1)
        try run(&p, AddClip(track: "main", asset: "short", start: s(5), mode: .overwrite, id: "new"))
        let c = p.tracks[0].clips
        #expect(c.map(\.start) == [s(0), s(4), s(5), s(6), s(8)] && c[1].id == "b" && c[3].asset == "cam" && c[3].id != "b")
        #expect(c[3].sourceStart == s(17) && c[3].end == s(8))
    }

    @Test func severalClipsKeepTheirDistances() throws {
        var p = try project()
        try run(&p, MoveClip(id: "x", start: s(9), mode: .push, along: ["y", "m"]))
        #expect(map(p, "over") == ["x 6.0-8.0", "y 8.0-10.0", "z 10.0-12.0"])
        #expect(map(p, "music") == ["m 4.0-14.0"])
        #expect(throws: EditorError.self) { try run(&p, MoveClip(id: "x", start: s(1), along: ["m"])) }
        #expect(throws: EditorError.self) { try run(&p, MoveClip(id: "x", start: s(1), track: "main")) }
    }

    @Test func oldJournalsStillMoveClips() throws {
        let old = #"{"id":"y","start":12,"mode":"insert","idSeed":"ab"}"#
        let c = try JSONDecoder().decode(MoveClip.self, from: Data(old.utf8))
        // Replayed as it was written: a journal is never prepared again.
        var p = try project()
        try c.apply(to: &p)
        #expect(map(p, "over") == ["x 2.0-4.0", "z 10.0-12.0", "y 12.0-14.0"])
        #expect(map(p, "main") == map(try project(), "main"))
    }

    // MARK: where a drag lands

    @Test func overAClipItGoesBeforeOrAfterAndNeverInside() throws {
        let p = try short(project(), 3)
        #expect(map(try add("main", p, start: 5), "main") == ["a 0.0-4.0", "new0 4.0-7.0", "b 7.0-11.0", "c 11.0-15.0"])
        #expect(map(try add("main", p, start: 7), "main") == ["a 0.0-4.0", "b 4.0-8.0", "new0 8.0-11.0", "c 11.0-15.0"])
        #expect(map(try add("over", p, start: 4.5), "over") == ["x 2.0-4.0", "new0 4.0-7.0", "y 7.0-9.0", "z 10.0-12.0"])
        // In the open it lands at the mouse, and past the end of the main track at its end.
        #expect(map(try add("over", p, start: 6.5), "over") == ["x 2.0-4.0", "y 4.0-6.0", "new0 6.5-9.5", "z 10.0-12.0"])
        // The room before z is used before z is pushed.
        #expect(map(try add("over", p, start: 8), "over") == ["x 2.0-4.0", "y 4.0-6.0", "new0 7.0-10.0", "z 10.0-12.0"])
        #expect(map(try add("main", p, start: 30), "main").last == "new0 12.0-15.0")
    }

    @Test func theHeldKeyCutsAtTheMouse() throws {
        let p = try add("main", short(project(), 3), start: 5, .init(exact: true))
        #expect(p.tracks[0].clips.map(\.start) == [s(0), s(4), s(5), s(8), s(11)])
        #expect(p.tracks[0].clips[2].id == "new0")
    }

    @Test func severalFilesFollowOneAnother() throws {
        let p = try short(project(), 1)
        #expect(map(try add("main", p, start: 5, count: 3), "main") == ["a 0.0-4.0", "new0 4.0-5.0", "new1 5.0-6.0", "new2 6.0-7.0", "b 7.0-11.0", "c 11.0-15.0"])
        #expect(map(try add("main", p, start: 5, .init(.overwrite), count: 2), "main").contains("new1 6.0-7.0"))
    }

    @Test func aClipOnATrackMakesRoomTheSameWay() throws {
        let p = try project()
        func move(_ id: EntityID, _ held: Set<EntityID>, to t: Double, mouse: Double, _ lane: Landing.Lane, _ way: Landing.Way = .init()) throws -> Project {
            try apply(Landing.move(id, held: held, to: s(t), mouse: s(mouse), lane: lane, way, ids: .init(), in: p).commands, to: p)
        }
        // z goes between x and y; nothing closes where it was.
        #expect(map(try move("z", ["z"], to: 4, mouse: 4.5, .track("over")), "over") == ["x 2.0-4.0", "z 4.0-6.0", "y 6.0-8.0"])
        // On the main track clips change places.
        #expect(map(try move("a", ["a"], to: 6, mouse: 7, .track("main")), "main") == ["b 0.0-4.0", "a 4.0-8.0", "c 8.0-12.0"])
        // Off the main track the gap closes, or stays when it covers instead.
        let up = try move("b", ["b"], to: 13, mouse: 14, .track("over"))
        #expect(map(up, "main") == ["a 0.0-4.0", "c 4.0-8.0"] && map(up, "over").last == "b 13.0-17.0")
        #expect(map(try move("b", ["b"], to: 13, mouse: 14, .track("over"), .init(.overwrite)), "main") == ["a 0.0-4.0", "c 8.0-12.0"])
        // Cutting in on its own track: what is under the mouse closes up with it.
        #expect(map(try move("a", ["a"], to: 6, mouse: 6, .track("main"), .init(exact: true)), "main").contains("a 2.0-6.0"))
        // Several keep their spacing, and stop at 0 s.
        #expect(map(try move("y", ["x", "y"], to: 0, mouse: 0.5, .track("over")), "over").prefix(2) == ["x 0.0-2.0", "y 2.0-4.0"])
        // A new track, made in the same step.
        let made = try move("z", ["z"], to: 1, mouse: 1, .new(.overlay))
        #expect(made.tracks.count == 4 && made.tracks.last?.clips.map(\.id) == ["z"])
        #expect(try move("z", ["z"], to: 1, mouse: 1, .locked("over")) == p)
    }

    /// Main: a 0-3, a gap, b 6-9. Over: t 12-15, u 20-21. Music: bed 0-10, tap 16-16.5.
    func gapped() throws -> Project {
        var p = makeProject()
        p.tracks.insert(Track(id: "over", kind: .overlay, name: "Over"), at: 1)
        for (track, id, at, length) in [("main", "a", 0.0, 3.0), ("main", "b", 6, 3), ("over", "t", 12, 3), ("over", "u", 20, 1)] {
            try run(&p, AddClip(track: EntityID(track), asset: "cam", start: s(at), sourceDuration: s(length), id: EntityID(id)))
        }
        try run(&p, AddClip(track: "music", asset: "song", start: s(0), sourceDuration: s(10), id: "bed"))
        try run(&p, AddClip(track: "music", asset: "song", start: s(16), sourceDuration: s(0.5), id: "tap"))
        return p
    }

    func moved(_ p: Project, _ id: EntityID, _ held: Set<EntityID>, to t: Double, mouse: Double? = nil, _ lane: EntityID, _ way: Landing.Way = .init()) throws -> (move: Landing.Move, project: Project) {
        let m = Landing.move(id, held: held, to: s(t), mouse: s(mouse ?? t + 0.5), lane: .track(lane), way, ids: .init(), in: p)
        return (m, try apply(m.commands, to: p))
    }

    @Test func aGapIsRoom() throws {
        let p = try gapped()
        // What fits goes in and nothing else moves, from another track or from this one.
        #expect(map(try moved(p, "t", ["t"], to: 3.2, "main").project, "main") == ["a 0.0-3.0", "t 3.0-6.0", "b 6.0-9.0"])
        var q = p
        try run(&q, AddClip(track: "main", asset: "cam", start: s(9), sourceDuration: s(3), id: "c"))
        #expect(map(try moved(q, "c", ["c"], to: 3, mouse: 4, "main").project, "main") == ["a 0.0-3.0", "c 3.0-6.0", "b 6.0-9.0"])
        // A longer one pushes by what is missing.
        #expect(map(try add("main", short(p, 4), start: 4), "main") == ["a 0.0-3.0", "new0 3.0-7.0", "b 7.0-10.0"])
        // Where the order stays as it is, nothing happens: not to the clip before the gap, nor after it.
        #expect(try moved(p, "a", ["a"], to: 0.3, "main").move.commands.isEmpty)
        #expect(try moved(p, "a", ["a"], to: 3.5, "main").move.commands.isEmpty)
        #expect(try moved(p, "b", ["b"], to: 6.3, "main").move.commands.isEmpty)
        // Held over the gap before it, a clip closes it and takes nothing along.
        #expect(map(try moved(q, "b", ["b"], to: 3, "main").project, "main") == ["a 0.0-3.0", "b 3.0-6.0", "c 9.0-12.0"])
    }

    @Test func whatComesAlongKeepsItsLead() throws {
        let p = try gapped()
        // The tap needs room after the bed, so both tracks move together.
        let q = try moved(p, "u", ["u", "tap"], to: 12.5, mouse: 12.6, "over").project
        #expect(map(q, "over") == ["t 12.0-15.0", "u 15.0-16.0"])
        #expect(map(q, "music") == ["bed 0.0-10.0", "tap 11.0-11.5"])
        // Before 0 s there is no place: the whole group stops there.
        #expect(map(try moved(p, "tap", ["u", "tap"], to: 0, mouse: 0.1, "music").project, "music") == ["tap 0.0-0.5", "bed 0.5-10.5"])
    }

    /// Held further from where it would fit than the `pull`, a clip stays at the
    /// mouse and the next one moves by what is missing.
    @Test func theNeighborMovesRatherThanTheHand() throws {
        var p = try gapped()
        func u(to t: Double, _ held: Set<EntityID> = ["u"], pull: Double? = 0.5) throws -> [String] {
            map(try moved(p, "u", held, to: t, "over", .init(pull: pull.map { s($0) })).project, "over")
        }
        // Close enough it goes back a little, and nothing moves.
        #expect(try u(to: 11.3) == ["u 11.0-12.0", "t 12.0-15.0"])
        #expect(try u(to: 11.8) == ["u 11.8-12.8", "t 12.8-15.8"])
        // No later than the next clip's start; over its second half it goes behind.
        #expect(try u(to: 12.6) == ["u 12.0-13.0", "t 13.0-16.0"])
        #expect(try u(to: 13.4) == ["t 12.0-15.0", "u 15.0-16.0"])
        // Without a pull it goes as far back as it takes.
        #expect(try u(to: 11.8, pull: nil) == ["u 11.0-12.0", "t 12.0-15.0"])
        // Several do the same; inside a clip they go to its nearer side.
        try run(&p, MoveClip(id: "tap", start: s(30)))
        let both: Set<EntityID> = ["u", "tap"]
        #expect(try u(to: 11.3, both) == ["u 11.0-12.0", "t 12.0-15.0"])
        #expect(try u(to: 11.6, both) == ["u 11.6-12.6", "t 12.6-15.6"])
        #expect(try u(to: 12.4, both) == ["u 12.0-13.0", "t 13.0-16.0"])
        #expect(try u(to: 13.8, both) == ["t 12.0-15.0", "u 15.0-16.0"])
        #expect(try u(to: 12.4, both, pull: nil) == ["u 11.0-12.0", "t 12.0-15.0"])
        // A file from outside as well, and a copy.
        #expect(map(try add("over", short(p, 2), start: 11.5, .init(pull: s(0.5))), "over") == ["new0 11.5-13.5", "t 13.5-16.5", "u 20.0-21.0"])
        let copies = Landing.copies(of: ["u"], ids: .init(), in: p)
        let put = Landing.put(copies, lead: copies[0].clip.id, to: s(11.8), mouse: s(12), lane: .track("over"), .init(pull: s(0.5)), ids: .init(), in: p)
        #expect(try apply(put.commands, to: p).tracks[1].clips.map(\.start) == [s(11.8), s(12.8), s(20)])
    }

    /// A shot and the title over it, both put on the title's track.
    @Test func heldClipsThatMeetGoSideBySide() throws {
        let p = try project()
        let hand = try moved(p, "a", ["a", "x"], to: 20, "over").project
        #expect(map(hand, "over") == ["y 4.0-6.0", "z 10.0-12.0", "a 20.0-24.0", "x 24.0-26.0"])
        var agent = p
        try run(&agent, MoveClip(id: "a", start: s(20), track: "over", mode: .push, along: ["x"], ripple: true))
        #expect(agent.tracks.map(\.clips) == hand.tracks.map(\.clips))
        // A title that starts first goes first, and the shot stays in the hand.
        var q = p
        try run(&q, MoveClip(id: "y", start: s(30)))
        try run(&q, MoveClip(id: "x", start: s(3)))
        #expect(map(try moved(q, "b", ["b", "x"], to: 20, "over").project, "over") == ["z 10.0-12.0", "x 18.0-20.0", "b 20.0-24.0", "y 30.0-32.0"])
    }

    @Test func anAgentHearsThatNothingWouldMove() throws {
        let p = try project()
        #expect(throws: EditorError.self) { var q = p; try run(&q, MoveClip(id: "a", start: s(3), mode: .push, along: ["x"])) }
        // Putting them where they are is no mistake.
        var q = p
        try run(&q, MoveClip(id: "a", start: s(0), mode: .push, along: ["x"]))
        #expect(q.tracks == p.tracks)
    }

    @Test func aSelectionStaysTogether() throws {
        var p = try gapped()
        try run(&p, AddClip(track: "main", asset: "cam", start: s(9), sourceDuration: s(3), id: "c"))
        // Grabbed by the clip on the main track or by the title, both go by the same time.
        let byMain = try moved(p, "a", ["a", "t"], to: 10.6, mouse: 11.5, "main").project
        #expect(map(byMain, "main") == ["b 3.0-6.0", "c 6.0-9.0", "a 9.0-12.0"])
        #expect(map(byMain, "over") == ["u 20.0-21.0", "t 21.0-24.0"])
        let byTitle = try moved(p, "u", ["u", "tap"], to: 18, "over").project
        #expect(map(byTitle, "over").last == "u 18.0-19.0" && map(byTitle, "music").last == "tap 14.0-14.5")
        // Two of the main track that lay apart end up side by side, and it says so.
        let (m, both) = try moved(p, "a", ["a", "c"], to: 6.5, mouse: 8.5, "main")
        #expect(map(both, "main") == ["b 3.0-6.0", "a 6.0-9.0", "c 9.0-12.0"] && m.closesUp)
        // Covering, they keep their distance.
        let (over, far) = try moved(p, "a", ["a", "c"], to: 6, "main", .init(.overwrite))
        #expect(map(far, "main") == ["a 6.0-9.0", "c 15.0-18.0"] && !over.closesUp)
    }

    @Test func itSaysWhatItCosts() throws {
        let p = try gapped()
        func told(_ id: EntityID, to t: Double, _ lane: EntityID) throws -> (String, [Landing.Loss]) {
            let l = Landing.losses([id], p, try moved(p, id, [id], to: t, lane, .init(.overwrite)).project)
            return (Landing.words(l, in: p), l)
        }
        let (cuts, one) = try told("t", to: 2, "main")
        #expect(cuts == "Cuts cam" && one.map(\.part.range) == [TimeRange(start: s(2), duration: s(1))] && one[0].part.sourceStart == s(2))
        #expect(try told("t", to: 6, "main").0 == "Replaces cam")
        #expect(try told("t", to: 3, "main").0 == "")
        #expect(try told("a", to: 5.5, "over").0 == "")
        let split = try moved(p, "t", ["t"], to: 7, "main", .init(exact: true)).project
        #expect(Landing.words(cuttingIn: ["t"], at: s(7), on: "main", p, split) == "Splits cam, everything after it moves")
    }

    @Test func beingThereIsCaught() {
        let edges = [s(0), s(3), s(6)], reach = s(0.2)
        for t in [2.94, 3, 3.06] {
            let r = Landing.snap(s(t), s(5), to: edges, within: reach)
            #expect(r.start == s(3) && r.caught == s(3))
        }
        // The end is near 6 too, but the start is there already.
        #expect(Landing.snap(s(3), s(3.05), to: edges, within: reach).start == s(3))
        // Until the length is known only the start catches.
        #expect(Landing.snap(s(2.75), nil, to: [s(5.8)], within: reach).start == s(2.75))
        #expect(Landing.snap(s(2.75), s(3), to: [s(5.8)], within: reach).start == s(2.8))
    }

    @Test func everythingFindsALaneThatTakesIt() throws {
        var p = try project()
        #expect(Landing.lane(sound: false, at: .track("over"), in: p) == .track("over"))
        #expect(Landing.lane(sound: true, at: .track("over"), in: p) == .track("music"))
        #expect(Landing.lane(sound: false, at: .track("music"), in: p) == .track("main"))
        // A title never goes into the film because a sound track was under the mouse.
        #expect(Landing.lane(sound: false, at: .track("music"), over: true, in: p) == .track("over"))
        #expect(Landing.lane(sound: false, at: .track("music"), own: "over", in: p) == .track("over"))
        #expect(Landing.lane(sound: false, at: .above, in: p) == .new(.overlay))
        #expect(Landing.lane(sound: true, at: .below, in: p) == .new(.audio))
        #expect(Landing.lane(sound: true, at: .above, in: p) == .track("music"))
        p.tracks[1].locked = true
        p.tracks[2].locked = true
        #expect(Landing.lane(sound: false, at: .track("over"), in: p) == .locked("over"))
        #expect(Landing.lane(sound: true, at: .track("main"), in: p) == .new(.audio))
    }

    @Test func theLibraryPlacesAtThePlayhead() throws {
        let p = try short(project(), 3)
        func at(_ t: Double, _ asset: EntityID, _ mode: Landing.Mode = .makeRoom) throws -> Project {
            try apply(Landing.addAtPlayhead([.init(try p.asset(asset), clip: "new")], s(t), mode, ids: .init(), in: p), to: p)
        }
        #expect(map(try at(5, "short"), "main")[2] == "new 5.0-8.0")
        #expect(map(try at(5, "short", .overwrite), "main") == ["a 0.0-4.0", "b 4.0-5.0", "new 5.0-8.0", "c 8.0-12.0"])
        // A picture stays at the playhead: on a free track, else a new one.
        #expect(map(try at(13, "still"), "over").last == "new 13.0-18.0")
        #expect(try at(3, "still").tracks.last?.clips.first?.start == s(3))
        #expect(try at(3, "song").tracks.last?.kind == .audio)
    }
}
