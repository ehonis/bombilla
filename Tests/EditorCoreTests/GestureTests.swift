import Foundation
import Testing
@testable import EditorCore

/// What follows is worked out once for everything a hand does at once.
@Suite struct GestureTests {
    let f = FollowTests()

    /// The commands of one gesture, as the window does them: worked out on a
    /// copy, done by the session from there, and replayed from what was stored.
    @discardableResult
    func hand(_ p: Project, _ commands: [any EditorCommand], _ at: SourceLocation = #_sourceLocation) throws -> Project {
        func run(_ cc: [any EditorCommand]) throws -> (Project, [any EditorCommand]) {
            var q = p, done: [any EditorCommand] = []
            for var c in cc.following(in: p) { try c.prepare(in: q); try c.apply(to: &q); done.append(c) }
            return (q, done)
        }
        let (shown, plan) = try run(commands), (q, done) = try run(plan)
        #expect(shown == q, sourceLocation: at)
        var again = p
        for c in done { try CommandRegistry.decode(name: c.name, arguments: CommandRegistry.encode(c), stored: true).apply(to: &again) }
        #expect(again == q, sourceLocation: at)
        for t in q.tracks { for (a, b) in zip(t.clips, t.clips.dropFirst()) { #expect(a.end <= b.start, "\(a.id) over \(b.id)", sourceLocation: at) } }
        return q
    }

    func start(_ p: Project, _ id: EntityID) -> Double { (try? p.locate(clip: id)).map { p.tracks[$0.track].clips[$0.clip].start.seconds } ?? -1 }

    /// 30 shots of a second, each from elsewhere in its file, with a title of half a second 0.2 in.
    func long() throws -> Project {
        var p = try f.project()
        try run(&p, RemoveClips(ids: ["a", "b", "c", "t1", "t2", "t3", "hit", "tap", "bed"]))
        for i in 0..<30 {
            try run(&p, AddClip(track: "main", asset: "cam", start: s(Double(i)), sourceStart: s(Double(59 - 2 * i)), sourceDuration: s(1), id: EntityID("s\(i)")))
            try run(&p, AddClip(track: "over", asset: "cam", start: s(Double(i) + 0.2), sourceDuration: s(0.5), id: EntityID("t\(i)")))
        }
        return p
    }

    @Test func aShotNudgedWithItsTitleMovesItOnce() throws {
        var p = try f.project()
        try run(&p, AddClip(track: "fx", asset: "song", start: s(7), sourceDuration: s(0.5), id: "cue"))
        for frames in [1, -1] {
            let q = try hand(p, HandEdit.nudge(["b", "t2"], frames: frames, in: p).commands), by = Double(frames) / 60
            #expect(abs(start(q, "b") - 4 - by) < 1e-6)
            #expect(abs(start(q, "t2") - 5 - by) < 1e-6)
            #expect(abs(start(q, "cue") - 7 - by) < 1e-6)
            #expect(start(q, "t3") == 9)
        }
    }

    @Test func aShotPutInExactlyTakesItsTitleAndMovesNoOther() throws {
        let p = try long()
        func put(_ t: Double) throws -> Project {
            let m = Landing.move("s4", held: ["s4", "t4"], to: s(t), mouse: s(t), lane: .track("main"), .init(exact: true, follows: true), ids: .init(), in: p)
            #expect(m.why == nil)
            return try hand(p, m.commands)
        }
        var q = try put(8)
        #expect([start(q, "s4"), start(q, "t4"), start(q, "t7"), start(q, "t8")] == [7, 7.2, 6.2, 8.2])
        #expect((9..<30).allSatisfy { start(q, EntityID("t\($0)")) == start(p, EntityID("t\($0)")) })
        // Into the middle of s8: its title stays with what is before the cut, and is not cut itself.
        q = try put(8.5)
        #expect([start(q, "s8"), start(q, "s4"), start(q, "t4")] == [7, 7.5, 7.7])
        #expect([start(q, "t7"), start(q, "t8"), start(q, "t9")] == [6.2, 7.2, 9.2])
        #expect(q.tracks[1].clips.count == 30)
    }

    @Test func aCopyPutInExactlyMovesEveryTitleWithItsShot() throws {
        let p = try long(), ids = Landing.IDs(), copies = Landing.copies(of: ["s4", "t4"], ids: ids, in: p)
        let m = Landing.put(copies, lead: copies.first { $0.track == "main" }!.clip.id, to: s(8), mouse: s(8), lane: .track("main"), .init(exact: true, follows: true), ids: ids, in: p)
        let q = try hand(p, m.commands)
        #expect([start(q, "t7"), start(q, "t8"), start(q, "t29")] == [7.2, 9.2, 30.2])
        #expect(q.tracks[1].clips.contains { $0.start == s(8.2) && $0.id.raw.hasPrefix("clip_") })
    }

    @Test(arguments: ["cam", "still"])
    func whatIsLeftOfACopyBelongsToTheCopy(_ asset: String) throws {
        var p = try f.project()
        p.media.append(MediaAsset(id: "still", path: "/x/a.png", name: "a.png", fingerprint: "3",
                                  info: MediaInfo(duration: MediaAsset.stillDuration, video: VideoInfo(width: 10, height: 10, frameRate: 0, codec: "image/png"), audio: nil), kind: .image))
        try run(&p, RemoveClips(ids: ["a", "b", "t1"], ripple: false))
        for (id, at) in [("one", 0.0), ("two", 4)] { try run(&p, AddClip(track: "main", asset: EntityID(asset), start: s(at), sourceStart: s(5), sourceDuration: s(4), id: EntityID(id))) }
        try run(&p, AddMarker(time: s(1), name: "gone", id: "gone"))
        try run(&p, AddMarker(time: s(5), name: "kept", id: "kept"))
        let q = try hand(p, [DeleteRange(start: s(0), end: s(4.5))])
        #expect(f.starts(q, "over").first == "t2 0.5")
        #expect(f.marks(q).contains("gone 1.0") && f.marks(q).contains("kept 0.5"))
    }

    /// `p` with a sound under two shots on the lane of the cues.
    private func swell(_ at: Double = 6.5, _ length: Double = 3) throws -> Project {
        var p = try f.project()
        try run(&p, RemoveClips(ids: at < 6 ? ["tap", "hit"] : ["tap"]))
        try run(&p, AddClip(track: "fx", asset: "song", start: s(at), sourceDuration: s(length), id: "swell"))
        try run(&p, AddClip(track: "fx", asset: "song", start: s(2.25), sourceDuration: s(0.5), id: "early"))
        return p
    }

    @Test func makingRoomNeverMovesMusic() throws {
        let p = try swell()
        func drop(_ held: Set<EntityID>, _ id: EntityID, to t: Double, mouse: Double, _ lane: EntityID, _ p: Project, follows: Bool = true) -> Landing.Move {
            Landing.move(id, held: held, to: s(t), mouse: s(mouse), lane: .track(lane), .init(pull: s(0.2), follows: follows), ids: .init(), in: p)
        }
        // Behind b the cue of a would come down on the swell; behind c it is free of it.
        var q = try hand(p, drop(["a", "early"], "a", to: 4, mouse: 6.2, "main", p).commands)
        #expect([start(q, "a"), start(q, "early"), start(q, "swell")] == [8, 10.25, 6.5])
        // Music from there to the end: no place is left, and the drop says what is in the way.
        let full = try swell(3, 20)
        let m = drop(["a", "early"], "a", to: 4, mouse: 6.2, "main", full)
        #expect(m.commands.isEmpty && m.why == "song stays where it is, and is in the way")
        // Alone it goes to the nearest side.
        q = try hand(p, drop(["early"], "early", to: 6.7, mouse: 6.8, "fx", p).commands)
        #expect([start(q, "early"), start(q, "swell")] == [6, 6.5])
        // What it pushes goes around the music.
        q = try hand(p, drop(["early"], "early", to: 5.5, mouse: 5.6, "fx", p).commands)
        #expect([start(q, "early"), start(q, "hit"), start(q, "swell")] == [5.5, 6, 6.5])
        // An agent that doesn't ask for it gets the old rule.
        q = p
        for var c in drop(["a", "early"], "a", to: 4, mouse: 6.2, "main", p, follows: false).commands { try c.prepare(in: q); try c.apply(to: &q) }
        #expect(start(q, "swell") == 6.75)
    }

    @Test func aPastedCueGoesBehindTheMusic() throws {
        let p = try swell()
        let k = p.copied(["early"])
        func paste(_ k: [CopiedClip], _ t: Double) throws -> Project { try hand(p, Landing.paste(k, kinds: [:], at: s(t), .makeRoom, follows: true, ids: .init(), in: p).commands) }
        #expect(f.starts(try paste(k, 7), "fx").contains { $0.hasSuffix(" 9.5") && $0.hasPrefix("clip_") })
        let both = try paste(p.copied(["a", "early"]), 4)
        #expect(start(both, "swell") == 6.5)
        // A sound from the library too.
        let item = Landing.Item(try p.asset("song"), clip: "new", range: TimeRange(start: s(0), duration: s(1)))
        let q = try hand(p, Landing.add([item], at: s(7), mouse: s(7), .init(pull: s(0.2), follows: true), ids: .init(), in: p) { _ in .track("fx") }.commands)
        #expect([start(q, "new"), start(q, "hit"), start(q, "swell")] == [5.5, 9.5, 6.5])
    }

    @Test func aMarkerAndWhatIsAnchoredToItGoTogetherOrStay() throws {
        var p = try f.project()
        try run(&p, SetClipAnchor(ids: ["t3"], marker: "lands"))
        // Together, with the title in front of them on its way.
        var q = try hand(p, [AddClip(track: "main", asset: "cam", start: s(4), sourceDuration: s(3), mode: .insert, id: "new")])
        #expect([start(q, "t2"), start(q, "t3"), start(q, "tap")] == [8, 12, 12.5] && f.marks(q) == ["say 9.0", "lands 12.5"])
        // tap is locked, so all three stay, and t2 goes behind t3.
        try run(&p, SetTrack(id: "fx", locked: true))
        q = try hand(p, [AddClip(track: "main", asset: "cam", start: s(4), sourceDuration: s(3), mode: .insert, id: "new")])
        #expect([start(q, "t3"), start(q, "tap"), start(q, "t2")] == [9, 9.5, 11])
        #expect(f.marks(q) == ["say 9.0", "lands 9.5"])
        // One of them would start before 0 s.
        p = try f.project()
        try run(&p, SetClipAnchor(ids: ["t1"], marker: "say"))
        q = try hand(p, [RemoveClips(ids: ["a"])])
        #expect(start(q, "t1") == 1 && f.marks(q).contains("say 6.0"))
        // A title that comes down on one of them pushes all of them.
        p = try f.project()
        try run(&p, SetClipAnchor(ids: ["t3"], marker: "lands"))
        let m = Landing.move("t1", held: ["t1"], to: s(8), mouse: s(9), lane: .track("over"), .init(pull: s(0.2), follows: true), ids: .init(), in: p)
        q = try hand(p, m.commands)
        #expect([start(q, "t1"), start(q, "t3"), start(q, "tap")] == [8, 10, 10.5] && f.marks(q) == ["say 6.0", "lands 10.5"])
    }

    /// J and L cuts: the sound was taken off its shot and reaches under the next one.
    @Test func aSoundStaysInStepWithItsOwnShot() throws {
        for (edge, by) in [(TrimClip.Edge.start, -0.5), (.end, 0.5)] {
            var p = try f.project()
            try run(&p, DetachAudio(ids: ["b"]))
            let id = p.tracks.last!.clips.first!.id
            try run(&p, TrimClip(id: id, edge: edge, by: s(by)))
            let was = start(p, id)
            #expect(start(try hand(p, [ReorderClips(ids: ["b"])]), id) == was + 4)
            #expect(start(try hand(p, [TrimClip(id: "a", edge: .end, by: s(-1), mode: .ripple)]), id) == was - 1)
            // In step with both halves of a cut it is music, as before.
            try run(&p, SplitAt(time: s(6)))
            #expect(start(try hand(p, [ReorderClips(ids: ["b"])]), id) == was)
        }
    }

    @Test func followIsTrueOrFalseFromOutside() throws {
        for bad in [#"{"on":false,"clips":{"bed":11}}"#, #"{}"#, "1"] {
            let args = Data(#"{"ids":["b"],"follow":\#(bad)}"#.utf8)
            let e = #expect(throws: EditorError.self) { try CommandRegistry.decode(name: "clip.remove", arguments: args) }
            #expect(e?.message.contains("follow") == true && e?.message.contains("true or false") == true, "\(e?.message ?? "")")
        }
        for good in ["true", "false"] { _ = try CommandRegistry.decode(name: "clip.remove", arguments: Data(#"{"ids":["b"],"follow":\#(good)}"#.utf8)) }
        // What the journal holds is done as it says, also where today's rule says something else.
        var p = try f.project()
        try CommandRegistry.decode(name: "clip.remove", arguments: Data(#"{"ids":["a"],"follow":{"clips":{"t3":15},"markers":{"say":3}}}"#.utf8), stored: true).apply(to: &p)
        #expect(start(p, "t3") == 15 && f.marks(p).contains("say 3.0"))
    }
}

extension GestureTests {
    /// What the window does for a gap that was picked before someone else's edit.
    @Test func onlyAGapThatIsStillThereIsClosed() throws {
        var p = try f.project()
        try run(&p, RemoveClips(ids: ["b"], ripple: false))
        let gap = try #require(p.tracks[0].gap(at: s(5)))
        #expect(gap == TimeRange(start: s(4), end: s(8)))
        #expect(f.starts(try hand(p, Blade.close(gap, on: "main", in: p)), "main") == ["a 0.0", "c 4.0"])
        var filled = p
        try run(&filled, AddClip(track: "main", asset: "cam", start: s(5), sourceDuration: s(1), id: "new"))
        #expect(throws: EditorError.self) { try Blade.close(gap, on: "main", in: filled) }
        try run(&p, SetTrack(id: "main", locked: true))
        #expect(throws: EditorError.self) { try Blade.close(gap, on: "main", in: p) }
        #expect(p.tracks[0].gap(at: s(12)) == nil && p.tracks[0].gap(at: s(1)) == nil)
    }
}
