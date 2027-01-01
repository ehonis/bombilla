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

    @Test func nothingOnTheTimelineIsNowhere() throws {
        let p = try project()
        #expect(ChangeSpot(from: p, to: p) == nil)
        var q = p
        q.name = "Another name"
        #expect(ChangeSpot(from: p, to: q) == nil)
    }
}
