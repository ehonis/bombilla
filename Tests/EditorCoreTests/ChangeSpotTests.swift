import Foundation
import Testing
@testable import EditorCore

/// Where a change is, from what it did: the moment an agent's playhead goes to.
@Suite struct ChangeSpotTests {
    /// Main: a 0-4, b 4-8, c 8-12. Over: x 2-4.
    func project() throws -> Project {
        var p = makeProject()
        p.tracks.append(Track(id: "over", kind: .overlay, name: "Over"))
        for (i, id) in ["a", "b", "c"].enumerated() {
            try run(&p, AddClip(track: "main", asset: "cam", start: s(Double(i) * 4), sourceStart: s(Double(i) * 10 + 5), sourceDuration: s(4), id: EntityID(id)))
        }
        try run(&p, AddClip(track: "over", asset: "cam", start: s(2), sourceStart: s(1), sourceDuration: s(2), id: "x"))
        return p
    }

    func spot(_ p: Project, _ cs: [any EditorCommand]) throws -> ChangeSpot? {
        var q = p
        for c in cs {
            var c = c
            try c.prepare(in: q)
            try c.apply(to: &q)
        }
        return ChangeSpot(from: p, to: q)
    }

    @Test func aTrimIsAtTheEdgeThatMoved() throws {
        let p = try project()
        // The end of b comes in, the rest follows: b's new end, and c that slid is not touched.
        #expect(try spot(p, [TrimClip(id: "b", edge: .end, by: s(-1), mode: .ripple)]) == ChangeSpot(time: s(7), clips: ["b"]))
        // The start of b comes in with the rest following: b keeps its place but starts later in the file.
        #expect(try spot(p, [TrimClip(id: "b", edge: .start, by: s(1), mode: .ripple)]) == ChangeSpot(time: s(4), clips: ["b"]))
        // Without ripple the start itself moves.
        #expect(try spot(p, [TrimClip(id: "c", edge: .start, by: s(1))]) == ChangeSpot(time: s(9), clips: ["c"]))
    }

    @Test func aSplitIsWhereItCut() throws {
        let s1 = try spot(try project(), [SplitAt(time: s(5), tracks: ["main"])])
        #expect(s1?.time == s(5))
        #expect(s1?.clips.contains("b") == true && s1?.clips.count == 2)
    }

    @Test func whatWentIsWhereItWas() throws {
        // c is gone and nothing slid: it was at 8.
        #expect(try spot(try project(), [RemoveClips(ids: ["c"])]) == ChangeSpot(time: s(8), clips: []))
        // a is gone and b, c slid back: the spot is where a was, and b and c are not touched.
        #expect(try spot(try project(), [RemoveClips(ids: ["a"], ripple: true)]) == ChangeSpot(time: s(0), clips: []))
    }

    @Test func aMoveIsWhereItLanded() throws {
        #expect(try spot(try project(), [MoveClip(id: "x", start: s(9))]) == ChangeSpot(time: s(9), clips: ["x"]))
    }

    @Test func aChangeInPlaceIsTheClipsStart() throws {
        #expect(try spot(try project(), [SetClipAudio(ids: ["c"], gainDB: -6)]) == ChangeSpot(time: s(8), clips: ["c"]))
    }

    @Test func manyClipsAtOnceStartAtTheEarliest() throws {
        #expect(try spot(try project(), [SetClipAudio(ids: ["c", "x", "b"], muted: true)]) == ChangeSpot(time: s(2), clips: ["b", "c", "x"]))
    }

    @Test func markersCount() throws {
        var p = try project()
        #expect(try spot(p, [AddMarker(time: s(6), id: "m")]) == ChangeSpot(time: s(6), clips: []))
        try run(&p, AddMarker(time: s(6), id: "m"))
        #expect(try spot(p, [RemoveMarkers(ids: ["m"])]) == ChangeSpot(time: s(6), clips: []))
    }

    @Test func touchingReorderAndItsInverse() throws {
        let p = try project()
        var q = p
        try run(&q, ReorderClips(ids: ["c"], before: "a"))
        #expect(ChangeSpot(from: p, to: q) == ChangeSpot(time: .zero, clips: ["c"]))
        #expect(ChangeSpot(from: q, to: p) == ChangeSpot(time: s(8), clips: ["c"]))
        #expect(try spot(p, [ReorderClips(ids: ["b"], before: "a")]) == ChangeSpot(time: .zero, clips: ["b"]))
        try run(&q, RemoveClips(ids: ["c"], ripple: true))
        #expect(ChangeSpot(from: q, to: p) == ChangeSpot(time: s(8), clips: ["c"]))
        q = p
        try run(&q, RemoveClips(ids: ["b"], ripple: true))
        #expect(ChangeSpot(from: p, to: q) == ChangeSpot(time: s(4), clips: []))
        #expect(ChangeSpot(from: q, to: p) == ChangeSpot(time: s(4), clips: ["b"]))
    }

    @Test func aRemovedOutlierPointsToTheRemainingEnd() throws {
        var p = try project()
        try run(&p, MoveClip(id: "c", start: s(60)))
        #expect(try spot(p, [RemoveClips(ids: ["c"])]) == ChangeSpot(time: s(8), clips: []))
        #expect(try spot(p, [AddMarker(time: s(90))])?.time == s(90))
    }

    @Test func headlineUsesTheClipsThatShowIt() throws {
        var p = try project()
        var title = p.media[0]
        title.id = "title"
        title.kind = .layer
        title.layer = CodeLayer(engine: .text, output: .still, params: [LayerParam("headline", .text, .text("One"))])
        p.media.append(title)
        let edit = SetLayerParams(id: "title", values: ["headline": .text("Two")])
        #expect(try spot(p, [edit]) == nil)
        p.tracks[2].clips[0].asset = title.id
        p.tracks[2].clips[0].start = s(0.2)
        #expect(try spot(p, [edit]) == ChangeSpot(time: s(0.2), clips: ["x"]))
    }

    @Test func inheritedAndOverriddenLooks() throws {
        var p = try project()
        try run(&p, CreateLook(id: "warm"))
        try run(&p, CreateLook(id: "cool"))
        var edit = UpdateLook(id: "warm")
        edit.exposure = 1
        #expect(try spot(p, [edit]) == nil)
        let grade = AssignLook(look: "warm", tracks: ["main"])
        #expect(try spot(p, [grade]) == ChangeSpot(time: .zero, clips: ["a", "b", "c"]))
        try run(&p, grade)
        try run(&p, AssignLook(look: "warm", clips: ["b"]))
        #expect(try spot(p, [edit])?.clips == ["a", "b", "c"])
        try run(&p, AssignLook(look: "cool", clips: ["b"]))
        #expect(try spot(p, [edit])?.clips == ["a", "c"])
        #expect(try spot(p, [AssignLook(look: nil, tracks: ["main"])])?.clips == ["a", "c"])
    }

    @Test func nothingOnTheTimelineIsNowhere() throws {
        let p = try project()
        #expect(ChangeSpot(from: p, to: p) == nil)
        var q = p
        q.name = "Another name"
        #expect(ChangeSpot(from: p, to: q) == nil)
    }
}
