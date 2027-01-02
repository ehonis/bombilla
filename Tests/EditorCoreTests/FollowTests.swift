import Foundation
import Testing
@testable import EditorCore

/// What lies on a shot goes with it, by what the moment under it moved.
@Suite struct FollowTests {
    /// Main: a 0-4 (source 5-9), b 4-8 (15-19), c 8-12 (25-29).
    /// Over: t1 1-3 on a, t2 5-7 on b, t3 9-11 on c. Sounds: hit 5.5-6 on b,
    /// tap 9.5-10 on the marker "lands" at 9.5. Music: bed 0-12.
    func project() throws -> Project {
        var p = makeProject()
        p.tracks.insert(Track(id: "over", kind: .overlay, name: "Titles"), at: 1)
        p.tracks.insert(Track(id: "fx", kind: .audio, name: "Sounds"), at: 2)
        for (i, id) in ["a", "b", "c"].enumerated() {
            try run(&p, AddClip(track: "main", asset: "cam", start: s(Double(i) * 4), sourceStart: s(Double(i) * 10 + 5), sourceDuration: s(4), id: EntityID(id)))
        }
        for (id, at) in [("t1", 1.0), ("t2", 5), ("t3", 9)] {
            try run(&p, AddClip(track: "over", asset: "cam", start: s(at), sourceDuration: s(2), id: EntityID(id)))
        }
        for (id, at) in [("hit", 5.5), ("tap", 9.5)] { try run(&p, AddClip(track: "fx", asset: "song", start: s(at), sourceDuration: s(0.5), id: EntityID(id))) }
        try run(&p, AddClip(track: "music", asset: "song", start: s(0), sourceDuration: s(12), id: "bed"))
        try run(&p, AddMarker(time: s(9.5), name: "lands", id: "lands"))
        try run(&p, AddMarker(time: s(6), name: "say", id: "say"))
        try run(&p, SetClipAnchor(ids: ["tap"], marker: "lands"))
        return p
    }

    func starts(_ p: Project, _ track: EntityID) -> [String] { p.tracks.first { $0.id == track }!.clips.map { "\($0.id) \($0.start.seconds)" } }
    func marks(_ p: Project) -> [String] { p.markers.map { "\($0.id) \($0.time.seconds)" } }

    /// Applies it with what follows, and sees that a replay of what was stored gives the same.
    @discardableResult
    func follow(_ p: Project, _ c: some EditorCommand) throws -> Project {
        var q = p, again = p
        var c = [c as any EditorCommand].following(in: p)[0]
        try c.prepare(in: p)
        let once = c
        try c.apply(to: &q)
        try CommandRegistry.decode(name: c.name, arguments: CommandRegistry.encode(c), stored: true).apply(to: &again)
        #expect(again == q)
        // A session prepares what a drag already prepared.
        try c.prepare(in: p)
        #expect(try CommandRegistry.encode(c) == CommandRegistry.encode(once))
        for t in q.tracks { for (a, b) in zip(t.clips, t.clips.dropFirst()) { #expect(a.end <= b.start) } }
        return q
    }

    /// The moment of footage under a time of the main track.
    func moment(_ p: Project, _ t: Time) -> Double? {
        let m = p.tracks[0]
        return m.clipIndex(containing: t).map { m.clips[$0].sourceTime(at: t).seconds }
    }

    @Test func aTitleStaysOnItsMomentWhenAnInsertSplitsItsShot() throws {
        let p = try project(), was = moment(p, s(5))
        // At 4.5 the title on b is behind the cut, at 6 before it.
        var q = try follow(p, AddClip(track: "main", asset: "cam", start: s(4.5), sourceDuration: s(3), mode: .insert, id: "new"))
        #expect(starts(q, "over") == ["t1 1.0", "t2 8.0", "t3 12.0"])
        #expect(moment(q, s(8)) == was)
        #expect(starts(q, "fx") == ["hit 8.5", "tap 12.5"])
        #expect(marks(q) == ["say 9.0", "lands 12.5"])
        q = try follow(p, AddClip(track: "main", asset: "cam", start: s(6), sourceDuration: s(3), mode: .insert, id: "new"))
        #expect(starts(q, "over") == ["t1 1.0", "t2 5.0", "t3 12.0"])
        #expect(moment(q, s(5)) == was)
        // The marker stood right at the cut: it is the start of what moved.
        #expect(marks(q) == ["say 9.0", "lands 12.5"])
    }

    @Test func aTitleStaysOnItsMomentWhenTheHeadOfItsShotIsTrimmed() throws {
        let p = try project()
        let q = try follow(p, TrimClip(id: "b", edge: .start, by: s(0.5), mode: .ripple))
        #expect(starts(q, "over") == ["t1 1.0", "t2 4.5", "t3 8.5"])
        #expect(moment(q, s(4.5)) == moment(p, s(5)))
        #expect(starts(q, "fx") == ["hit 5.0", "tap 9.0"])
        // Its moment is gone: no further than the start of the shot.
        #expect(starts(try follow(p, TrimClip(id: "b", edge: .start, by: s(2), mode: .ripple)), "over") == ["t1 1.0", "t2 4.0", "t3 7.0"])
        // And back out again.
        #expect(starts(try follow(q, TrimClip(id: "b", edge: .start, by: s(-0.5), mode: .ripple)), "over") == ["t1 1.0", "t2 5.0", "t3 9.0"])
        // A roll and a trim in place leave every moment where it is.
        #expect(starts(try follow(p, TrimClip(id: "b", edge: .start, by: s(0.5), mode: .roll)), "over") == starts(p, "over"))
        #expect(starts(try follow(p, TrimClip(id: "b", edge: .start, by: s(0.5))), "over") == starts(p, "over"))
    }

    @Test func theTailTakesAlongWhatIsBehindIt() throws {
        let p = try project()
        #expect(starts(try follow(p, TrimClip(id: "a", edge: .end, by: s(-1), mode: .ripple)), "over") == ["t1 1.0", "t2 4.0", "t3 8.0"])
        // Q and W give the piece that stays another id, and the footage another start.
        #expect(starts(try follow(p, DeleteToClipEdge(time: s(4.5), side: .left)), "over") == ["t1 1.0", "t2 4.5", "t3 8.5"])
        #expect(starts(try follow(p, DeleteToClipEdge(time: s(7.5), side: .right)), "over") == ["t1 1.0", "t2 5.0", "t3 8.5"])
    }

    @Test func aMovedShotTakesAlongWhatLiesOnIt() throws {
        let p = try project()
        // a goes behind b.
        let q = try follow(p, ReorderClips(ids: ["a"], before: "c"))
        #expect(starts(q, "main") == ["b 0.0", "a 4.0", "c 8.0"])
        #expect(starts(q, "over") == ["t2 1.0", "t1 5.0", "t3 9.0"])
        #expect(starts(q, "fx") == ["hit 1.5", "tap 9.5"])
        #expect(starts(q, "music") == ["bed 0.0"])
        #expect(marks(q) == ["say 2.0", "lands 9.5"])
    }

    @Test func whatTheHandHoldsMovesExactlyOnce() throws {
        let p = try project()
        let move = Landing.move("a", held: ["a", "t1"], to: s(8), mouse: s(9.8), lane: .track("main"), .init(), ids: .init(), in: p)
        var q = p
        for var c in move.commands.following(in: p) { try c.prepare(in: q); try c.apply(to: &q) }
        // c was left behind: a and its title went to its end.
        #expect(starts(q, "main").last == "c 8.0" || starts(q, "main").last == "a 8.0")
        let a = try #require(q.tracks[0].clips.first { $0.id == "a" }), t1 = try #require(q.tracks[1].clips.first { $0.id == "t1" })
        #expect(t1.start - a.start == s(1))
    }

    @Test func aDeletedShotLeavesWhatLayOnItAndTheLaterOneMakesRoom() throws {
        let p = try project()
        let q = try follow(p, RemoveClips(ids: ["b"]))
        // t2 stays at 5-7; t3 comes to 5 and goes behind it.
        #expect(starts(q, "over") == ["t1 1.0", "t2 5.0", "t3 7.0"])
        // tap goes with its marker, and hit, which stays, makes room for the two.
        #expect(starts(q, "fx") == ["tap 5.5", "hit 6.0"])
        #expect(marks(q) == ["lands 5.5", "say 6.0"])
        #expect(starts(q, "music") == ["bed 0.0"])
    }

    @Test func musicNeitherFollowsNorIsPushed() throws {
        var p = try project()
        // Shorter than its first shot, but over two of them: music all the same.
        try run(&p, RemoveClips(ids: ["bed"]))
        try run(&p, AddClip(track: "fx", asset: "song", start: s(6.5), sourceDuration: s(3), id: "swell"))
        // Longer than the only shot it lies on.
        try run(&p, AddClip(track: "music", asset: "song", start: s(8), sourceDuration: s(5), id: "end"))
        var q = try follow(p, AddClip(track: "main", asset: "cam", start: s(0), sourceDuration: s(1), mode: .insert, id: "new"))
        #expect(starts(q, "fx").contains("swell 6.5"))
        #expect(starts(q, "music") == ["end 8.0"])
        // hit would come down on the swell, so it goes behind it.
        #expect(starts(q, "fx") == ["swell 6.5", "hit 9.5", "tap 10.5"])
        // A frame over the whole film stays too.
        p = try project()
        try run(&p, AddTrack(kind: .overlay, id: "top"))
        try run(&p, AddClip(track: "top", asset: "cam", start: s(0), sourceDuration: s(12), id: "frame"))
        q = try follow(p, ReorderClips(ids: ["a"]))
        #expect(starts(q, "top") == ["frame 0.0"])
    }

    @Test func lockedTracksStayAndHoldTheirMarker() throws {
        var p = try project()
        try run(&p, SetTrack(id: "fx", locked: true))
        let q = try follow(p, TrimClip(id: "a", edge: .end, by: s(-1), mode: .ripple))
        #expect(starts(q, "fx") == ["hit 5.5", "tap 9.5"])
        // tap can't go, so the marker it is anchored to stays with it.
        #expect(marks(q) == ["say 5.0", "lands 9.5"])
        #expect(starts(q, "over") == ["t1 1.0", "t2 4.0", "t3 8.0"])
    }

    @Test func aShotThatGoesTwiceIsNotMistakenForAnother() throws {
        var p = try project()
        // The same footage again, in front.
        try run(&p, AddClip(track: "main", asset: "cam", start: s(0), sourceStart: s(15), sourceDuration: s(4), mode: .insert, id: "twin"))
        // Q on the real b, 8-12 now.
        let q = try follow(p, DeleteToClipEdge(time: s(9), side: .left))
        #expect(starts(q, "over").contains("t1 1.0"))
        #expect(q.tracks[1].clips.first { $0.id == "t2" }?.start == s(5))
    }

    @Test func theRestOfAShotIsNotTakenForItsTwinBeforeIt() throws {
        var p = try project()
        // b shows what a shows, right behind it. Q and then W on b: what stays of it has a new id.
        try run(&p, RemoveClips(ids: ["b"], ripple: false))
        try run(&p, AddClip(track: "main", asset: "cam", start: s(4), sourceStart: s(5), sourceDuration: s(4), id: "twin"))
        #expect(starts(try follow(p, DeleteToClipEdge(time: s(4.5), side: .left)), "over") == ["t1 1.0", "t2 4.5", "t3 8.5"])
        #expect(starts(try follow(p, DeleteToClipEdge(time: s(7.5), side: .right)), "over") == ["t1 1.0", "t2 5.0", "t3 8.5"])
        // An insert that splits it: its title is behind the cut.
        let q = try follow(p, AddClip(track: "main", asset: "cam", start: s(4.5), sourceStart: s(30), sourceDuration: s(3), mode: .insert, id: "new"))
        #expect(starts(q, "over") == ["t1 1.0", "t2 8.0", "t3 12.0"])
    }

    @Test func speedKeepsTheMoment() throws {
        let p = try project()
        let q = try follow(p, SetClipSpeed(ids: ["b"], speed: 2))
        // t2 started a second into b: half a second now. t3 went 2 s earlier, as its shot.
        #expect(starts(q, "over") == ["t1 1.0", "t2 4.5", "t3 7.0"])
        #expect(moment(q, s(4.5)) == moment(p, s(5)))
    }

    @Test func overwriteAndRippledTracksMoveNothingTwice() throws {
        let p = try project()
        let q = try follow(p, AddClip(track: "main", asset: "cam", start: s(4.5), sourceDuration: s(3), mode: .overwrite, id: "new"))
        #expect(starts(q, "over") == starts(p, "over"))
        #expect(marks(q) == marks(p))
        // A range cut from every track has moved them all already.
        var bare = p
        try run(&bare, DeleteRange(start: s(2), end: s(4.5), allTracks: true))
        let cut = try follow(p, DeleteRange(start: s(2), end: s(4.5), allTracks: true))
        #expect(starts(cut, "over") == starts(bare, "over"))
        #expect(starts(cut, "fx") == starts(bare, "fx"))
        #expect(marks(cut) == ["say 3.5", "lands 7.0"])
    }

    @Test func aStillKeepsItsDistanceFromItsStart() throws {
        var p = try project()
        p.media.append(MediaAsset(id: "still", path: "/x/a.png", name: "a.png", fingerprint: "3",
                                  info: MediaInfo(duration: MediaAsset.stillDuration, video: VideoInfo(width: 10, height: 10, frameRate: 0, codec: "image/png"), audio: nil), kind: .image))
        try run(&p, AddClip(track: "main", asset: "still", start: s(12), sourceDuration: s(3), id: "pic"))
        try run(&p, AddClip(track: "over", asset: "cam", start: s(13), sourceDuration: s(1), id: "cap"))
        #expect(starts(try follow(p, TrimClip(id: "pic", edge: .start, by: s(-1), mode: .ripple)), "over").last == "cap 13.0")
        #expect(starts(try follow(p, RemoveClips(ids: ["a"])), "over").last == "cap 9.0")
    }

    @Test func withoutItNothingElseMovesAndOldJournalsReplayAsBefore() throws {
        let p = try project()
        var q = p
        try CommandRegistry.decode(name: "clip.remove", arguments: Data(#"{"ids":["b"]}"#.utf8), stored: true).apply(to: &q)
        #expect(starts(q, "over") == starts(p, "over"))
        #expect(marks(q) == marks(p))
        // What an agent sends, and what the journal keeps.
        var c = try CommandRegistry.decode(name: "clip.remove", arguments: Data(#"{"ids":["b"],"follow":true}"#.utf8))
        try c.prepare(in: p)
        let kept = try CommandRegistry.decode(name: c.name, arguments: CommandRegistry.encode(c), stored: true)
        #expect((kept as? RemoveClips)?.follow?.clips == ["t3": s(7), "tap": s(5.5), "hit": s(6)])
        #expect((kept as? RemoveClips)?.follow?.markers == ["lands": s(5.5)])
        #expect([c].follows.words == "3 clips follow")
        c = try CommandRegistry.decode(name: "clip.remove", arguments: Data(#"{"ids":["b"],"follow":false}"#.utf8))
        try c.prepare(in: p)
        #expect((c as? RemoveClips)?.follow?.isEmpty == true)
    }
}
