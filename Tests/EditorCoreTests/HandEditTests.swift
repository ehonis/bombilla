import Testing
@testable import EditorCore

/// Dragging on the timeline, and the commands behind it.
@Suite struct HandEditTests {
    /// Three touching 4 s clips on the main track (file: 60 s) and two touching ones on an overlay.
    func project() throws -> Project {
        var p = makeProject()
        p.tracks.append(Track(id: "over", kind: .overlay, name: "Over"))
        for (i, id) in ["a", "b", "c"].enumerated() {
            try run(&p, AddClip(track: "main", asset: "cam", start: s(Double(i) * 4), sourceStart: s(Double(i) * 10 + 5), sourceDuration: s(4), id: EntityID(id)))
        }
        try run(&p, AddClip(track: "over", asset: "cam", start: s(2), sourceStart: s(1), sourceDuration: s(2), id: "x"))
        try run(&p, AddClip(track: "over", asset: "cam", start: s(4), sourceStart: s(30), sourceDuration: s(2), id: "y"))
        return p
    }

    func starts(_ p: Project, _ track: Int = 0) -> [Double] { p.tracks[track].clips.map(\.start.seconds) }

    func drag(_ p: inout Project, _ id: EntityID, _ edge: TrimClip.Edge, to t: Double, other: Bool = false, roll: Bool = false) throws -> HandEdit.Trim {
        let e = try HandEdit.trim(id, edge, to: s(t), other: other, roll: roll, in: p)
        if e.by != .zero { try run(&p, TrimClip(id: id, edge: edge, by: e.by, mode: e.mode)) }
        return e
    }

    @Test func extendingPastTheCutRevealsMoreAndPushesTheRest() throws {
        var p = try project()
        let e = try drag(&p, "a", .end, to: 6)
        #expect(e == .init(by: s(2), mode: .ripple, limited: false))
        #expect(starts(p) == [0, 6, 10])
        #expect(p.tracks[0].clips[0].sourceStart == s(5) && p.tracks[0].clips[0].sourceEnd == s(11))
    }

    @Test func extendingStopsWhereTheFileEnds() throws {
        var p = try project()
        #expect(try drag(&p, "c", .end, to: 200).limited)
        #expect(p.tracks[0].clips[2].sourceEnd == s(60))
        // The first clip's file has 5 s before it: it grows at its start and stays at 0.
        let e = try drag(&p, "a", .start, to: -9)
        #expect(e.limited && e.by == s(-5))
        #expect(starts(p)[0] == 0 && p.tracks[0].clips[0].sourceStart == .zero && p.tracks[0].clips[0].duration == s(9))
        #expect(starts(p)[1] == 9)
    }

    @Test func trimmingTheStartClosesTheGap() throws {
        var p = try project()
        _ = try drag(&p, "b", .start, to: 5)
        #expect(starts(p) == [0, 4, 7])
        #expect(p.tracks[0].clips[1].sourceStart == s(16))
    }

    @Test func aClipKeepsOneFrame() throws {
        var p = try project()
        #expect(try drag(&p, "b", .end, to: 0).limited)
        #expect(p.tracks[0].clips[1].duration == p.settings.frameRate.frameDuration)
    }

    @Test func otherTracksKeepTheirTiming() throws {
        var p = try project()
        // Shorter: a gap. Longer into a clip that touches: that one gives way.
        #expect(try drag(&p, "x", .end, to: 3).mode == .place)
        #expect(starts(p, 2) == [2, 4])
        // Not touching any more: stops at the neighbour.
        #expect(try drag(&p, "x", .end, to: 5).limited)
        #expect(p.tracks[2].clips[0].end == s(4))
        #expect(try drag(&p, "x", .end, to: 5) == .init(by: s(1), mode: .roll, limited: false))
        #expect(starts(p, 2) == [2, 5] && p.tracks[2].clips[1].end == s(6) && p.tracks[2].clips[1].sourceStart == s(31))
        // ⌥ ripples.
        #expect(try drag(&p, "x", .end, to: 6, other: true).mode == .ripple)
        #expect(starts(p, 2) == [2, 6])
    }

    @Test func rollMovesOnlyTheCut() throws {
        var p = try project()
        #expect(try drag(&p, "a", .end, to: 5, roll: true).mode == .roll)
        #expect(starts(p) == [0, 5, 8] && p.duration == s(12))
        #expect(p.tracks[0].clips[1].sourceStart == s(16))
        _ = try drag(&p, "b", .start, to: 2, roll: true)
        #expect(starts(p) == [0, 2, 8])
    }

    @Test func aStillGrowsAtItsStart() throws {
        var p = try project()
        p.media.append(MediaAsset(id: "pic", path: "/x/p.png", name: "p.png", fingerprint: "3",
                                  info: MediaInfo(duration: MediaAsset.stillDuration, video: VideoInfo(width: 10, height: 10, frameRate: 0, codec: "png"), audio: nil), kind: .image))
        try run(&p, AddClip(track: "over", asset: "pic", start: s(10), id: "still"))
        try run(&p, SetKeyframes(clip: "still", property: .scale, keyframes: [.init(time: s(11), value: 1, easing: .linear), .init(time: s(12), value: 2, easing: .linear)]))
        _ = try drag(&p, "still", .start, to: 8)
        let c = p.tracks[2].clips.last!
        #expect(c.start == s(8) && c.end == s(15))
        #expect(c.keyframes["scale"]?.map { ($0.time - c.sourceStart).seconds } == [3, 4], "the zoom stays where it was")
    }

    @Test func reorderLeavesNoGap() throws {
        var p = try project()
        try run(&p, ReorderClips(ids: ["c"], before: "a"))
        #expect(p.tracks[0].clips.map(\.id) == ["c", "a", "b"] && starts(p) == [0, 4, 8])
        try run(&p, ReorderClips(ids: ["c", "a"]))
        #expect(p.tracks[0].clips.map(\.id) == ["b", "c", "a"] && starts(p) == [0, 4, 8])
        // From another track: it makes room here and leaves the other alone.
        try run(&p, ReorderClips(ids: ["x"], before: "c"))
        #expect(p.tracks[0].clips.map(\.id) == ["b", "x", "c", "a"] && starts(p) == [0, 4, 6, 10])
        #expect(starts(p, 2) == [4])
        #expect(throws: EditorError.self) { try run(&p, ReorderClips(ids: ["b"], before: "b")) }
    }

    @Test func dropsFindTheirPlace() throws {
        let p = try project()
        #expect(HandEdit.dropBefore(s(1), on: p.tracks[0], dragging: ["c"]) == "a")
        #expect(HandEdit.dropBefore(s(3), on: p.tracks[0], dragging: ["c"]) == "b")
        #expect(HandEdit.dropBefore(s(11), on: p.tracks[0], dragging: ["a"]) == nil)
        let over = p.tracks[2]   // taken: 2 to 6
        #expect(HandEdit.freeStart(near: s(3), length: s(1), on: over) == s(1))
        #expect(HandEdit.freeStart(near: s(5), length: s(3), on: over) == s(6))
        #expect(HandEdit.freeStart(near: s(2.5), length: s(1), on: over, ignoring: ["x"]) == s(2.5))
    }

    @Test func movingOffTheMainTrackClosesTheGap() throws {
        var p = try project()
        try run(&p, MoveClip(id: "b", start: s(20), track: "over"))
        #expect(starts(p) == [0, 4] && starts(p, 2) == [2, 4, 20])
    }

    @Test func diffShowsWhatChangedNotWhatSlidAlong() throws {
        let p = try project()
        var q = p
        try run(&q, TrimClip(id: "a", edge: .end, by: s(1), mode: .ripple))
        #expect(ProjectDiff(from: p, to: q) == { var d = ProjectDiff(from: p, to: p); d.changed = ["a"]; return d }())
        q = p
        try run(&q, RemoveClips(ids: ["a"]))
        try run(&q, NudgeClips(ids: ["y"], frames: 30))
        let d = ProjectDiff(from: p, to: q)
        #expect(d.removed == ["a"] && d.changed == ["y"] && d.added.isEmpty)
    }

    @Test func snappingIsTheSameOnBothSidesOfZero() {
        let f = FrameRate.fps30.frameDuration.ticks
        for (part, frames) in [(0.4, 0), (0.6, 1), (-0.4, 0), (-0.6, -1), (-1.4, -1), (-1.6, -2), (-2.0, -2)] as [(Double, Int64)] {
            #expect(Time(ticks: Int64(Double(f) * part)).snapped(to: .fps30).ticks == frames * f, "\(part)")
        }
    }
}
