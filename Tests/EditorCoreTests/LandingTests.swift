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
        return try apply(Landing.add(items, at: s(start), mouse: s(start), way, ids: .init(), in: p) { _ in .track(track) }, to: p)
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
        #expect(map(p, "over") == ["x 9.0-11.0", "y 11.0-13.0", "z 13.0-15.0"])
        #expect(map(p, "music") == ["m 7.0-17.0"])
        #expect(throws: EditorError.self) { try run(&p, MoveClip(id: "x", start: s(1), along: ["m"])) }
        #expect(throws: EditorError.self) { try run(&p, MoveClip(id: "x", start: s(1), track: "main")) }
    }

    @Test func oldJournalsStillMoveClips() throws {
        let old = #"{"id":"y","start":12000000000,"mode":"insert","idSeed":"ab"}"#
        let c = try JSONDecoder().decode(MoveClip.self, from: Data(old.utf8))
        #expect(c.along == nil && c.mode == .insert)
    }

    // MARK: where a drag lands

    @Test func overAClipItGoesBeforeOrAfterAndNeverInside() throws {
        let p = try short(project(), 3)
        #expect(map(try add("main", p, start: 5), "main") == ["a 0.0-4.0", "new0 4.0-7.0", "b 7.0-11.0", "c 11.0-15.0"])
        #expect(map(try add("main", p, start: 7), "main") == ["a 0.0-4.0", "b 4.0-8.0", "new0 8.0-11.0", "c 11.0-15.0"])
        #expect(map(try add("over", p, start: 4.5), "over") == ["x 2.0-4.0", "new0 4.0-7.0", "y 7.0-9.0", "z 10.0-12.0"])
        // In the open it lands at the mouse, and past the end of the main track at its end.
        #expect(map(try add("over", p, start: 6.5), "over") == ["x 2.0-4.0", "y 4.0-6.0", "new0 6.5-9.5", "z 10.0-12.0"])
        #expect(map(try add("over", p, start: 8), "over") == ["x 2.0-4.0", "y 4.0-6.0", "new0 8.0-11.0", "z 11.0-13.0"])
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
            try apply(Landing.move(id, held: held, to: s(t), mouse: s(mouse), lane: lane, way, ids: .init(), in: p), to: p)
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

    @Test func everythingFindsALaneThatTakesIt() throws {
        var p = try project()
        #expect(Landing.lane(sound: false, at: .track("over"), in: p) == .track("over"))
        #expect(Landing.lane(sound: true, at: .track("over"), in: p) == .track("music"))
        #expect(Landing.lane(sound: false, at: .track("music"), in: p) == .track("main"))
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
        #expect(map(try at(5, "short"), "main")[1] == "new 4.0-7.0")
        #expect(map(try at(5, "short", .overwrite), "main") == ["a 0.0-4.0", "b 4.0-5.0", "new 5.0-8.0", "c 8.0-12.0"])
        // A picture stays at the playhead: on a free track, else a new one.
        #expect(map(try at(13, "still"), "over").last == "new 13.0-18.0")
        #expect(try at(3, "still").tracks.last?.clips.first?.start == s(3))
        #expect(try at(3, "song").tracks.last?.kind == .audio)
    }
}
