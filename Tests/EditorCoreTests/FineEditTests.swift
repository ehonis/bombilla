import Foundation
import Testing
@testable import EditorCore

/// Slip and slide by hand, solo, and the order of tracks.
@Suite struct FineEditTests {
    private func s(_ x: Double) -> Time { Time(seconds: x) }

    /// Main: a 0-4, b 4-8, c 8-12, each from 5 s of a 20 s file. Over: o 2-5.
    private func project() throws -> Project {
        var p = try LandingTests().project()
        p.media = p.media.filter { $0.id == "cam" }
        (p.media[0].name, p.media[0].info.duration) = ("cam.mov", s(20))
        func clip(_ id: EntityID, _ start: Double, _ length: Double) -> Clip {
            Clip(id: id, asset: "cam", start: s(start), duration: s(length), sourceStart: s(5), sourceDuration: s(length))
        }
        p.tracks = [Track(id: "main", kind: .main, name: "Main", clips: [clip("a", 0, 4), clip("b", 4, 4), clip("c", 8, 4)]),
                    Track(id: "over", kind: .overlay, name: "Over", clips: [clip("o", 2, 3)])]
        return p
    }

    private func run(_ p: Project, _ c: any EditorCommand) throws -> Project {
        var c = c, q = p
        try c.prepare(in: p)
        try c.apply(to: &q)
        return q
    }

    private func spans(_ p: Project) -> [[Double]] { p.tracks[0].clips.map { [$0.start.seconds, $0.end.seconds] } }

    @Test func aSlideChangesTheNeighborsAndNothingElse() throws {
        let p = try project()
        for by in [1.0, -1.5] {
            let q = try run(p, SlideClips(ids: ["b"], by: s(by)))
            #expect(spans(q) == [[0, 4 + by], [4 + by, 8 + by], [8 + by, 12]])
            #expect(q.tracks[0].clips[1].sourceStart == s(5))
            #expect(q.tracks[0].clips[2].sourceStart == s(5 + by))
            #expect(q.tracks[1] == p.tracks[1])
        }
    }

    @Test func severalSlideTogether() throws {
        let q = try run(project(), SlideClips(ids: ["b", "c"], by: s(1)))
        #expect(spans(q) == [[0, 5], [5, 9], [9, 13]])
        // One between two that slide keeps its length and shows a later part.
        let r = try run(project(), SlideClips(ids: ["a", "c"], by: s(1)))
        #expect(spans(r) == [[1, 5], [5, 9], [9, 13]])
        #expect(r.tracks[0].clips[1].sourceStart == s(6) && r.tracks[0].clips[1].sourceDuration == s(4))
    }

    @Test func aSlideThatCannotGoChangesNothing() throws {
        var p = try project()
        #expect(throws: EditorError.self) { try run(p, SlideClips(ids: ["b"], by: s(4))) }
        #expect(throws: EditorError.self) { try run(p, SlideClips(ids: ["o"], by: s(-3))) }
        p.tracks[0].locked = true
        #expect(throws: EditorError.self) { try run(p, SlideClips(ids: ["b"], by: s(1))) }
    }

    @Test func aSlideByHandStopsWhereTheCommandWould() throws {
        let p = try project(), frame = p.settings.frameRate.frameDuration.seconds
        let end = try HandEdit.slide(["b"], by: s(10), in: p)
        #expect(abs(end.by.seconds - (4 - frame)) < 0.0001 && end.why == "Nothing would be left of cam")
        #expect(try run(p, SlideClips(ids: ["b"], by: end.by)).tracks[0].clips.count == 3)
        #expect(try HandEdit.slide(["b"], by: s(1), in: p) == .init(by: s(1), why: nil))
        #expect(try HandEdit.slide(["a"], by: s(1), in: p).by == .zero)
        #expect(try HandEdit.slide(["o"], by: s(-5), in: p).by == s(-2))
        // No more file behind the clip before it.
        var q = p
        q.tracks[0].clips[0].sourceStart = s(15)
        let none = try HandEdit.slide(["b"], by: s(3), in: q)
        #expect(none.by == s(1) && none.why == "cam has no more footage")
        #expect(try run(q, SlideClips(ids: ["b"], by: none.by)).tracks[0].clips[0].sourceEnd == s(20))
    }

    @Test func aTrimSaysWhatIsLeft() throws {
        let p = try project()
        let longer = try HandEdit.trim("a", .end, to: s(5), in: p)
        #expect(longer.by == s(1) && longer.left == s(10) && longer.why == nil)
        #expect(try HandEdit.trim("a", .end, to: s(30), in: p).why == "End of the file")
        #expect(try HandEdit.trim("a", .end, to: s(-5), in: p).why == "One frame has to stay")
        // The cut between two: what is left of the one that gets longer.
        let later = try HandEdit.trim("a", .end, to: s(5), roll: true, in: p), earlier = try HandEdit.trim("a", .end, to: s(3), roll: true, in: p)
        #expect(later.left == s(10) && earlier.left == s(4))
        #expect(try HandEdit.trim("a", .end, to: s(30), roll: true, in: p).why == "Nothing would be left of cam")
    }

    @Test func aNudgedClipSlidesWhereItTouches() throws {
        let p = try project(), frame = p.settings.frameRate.frameDuration
        let b = try HandEdit.nudge(["b", "o"], frames: 1, in: p)
        #expect(b.commands.count == 2)
        var q = p
        for c in b.commands { q = try run(q, c) }
        #expect(q.tracks[0].clips.map(\.start) == [.zero, s(4) + frame, s(8) + frame] && q.tracks[1].clips[0].start == s(2) + frame)
        let stuck = try HandEdit.nudge(["a", "o"], frames: 1, in: p)
        #expect(stuck.commands.isEmpty && stuck.why == "Nothing before it can fill the gap")
    }

    @Test func aSlipStopsAtTheEndsOfTheFile() throws {
        var p = try project()
        #expect(try HandEdit.slip("b", by: s(2), in: p).source == s(-2))
        let first = try HandEdit.slip("b", by: s(9), in: p)
        #expect(first.source == s(-5) && first.shift.why == "Start of the file")
        #expect(try run(p, SlipClip(id: "b", by: first.source)).tracks[0].clips[1].sourceStart == .zero)
        // Twice as fast, the file goes by twice as fast.
        p.tracks[0].clips[1].sourceDuration = s(8)
        let fast = try HandEdit.slip("b", by: s(-9), in: p)
        #expect(fast.source == s(7) && fast.shift.by == s(-3.5))
        #expect(try HandEdit.slip("b", by: s(1), in: p).source == s(-2))
    }

    @Test func soloSilencesTheOthers() throws {
        var p = try project()
        p.media[0].info.audio = AudioInfo(sampleRate: 48000, channels: 2, codec: "aac")
        p.tracks.append(Track(id: "music", kind: .audio, name: "Music", clips: [Clip(id: "m", asset: "cam", start: .zero, duration: s(4), sourceStart: .zero, sourceDuration: s(4))]))
        #expect(p.tracks.allSatisfy(p.hears) && p.soloed == nil)
        p = try run(p, SetTrack(id: "music", solo: true))
        #expect(p.tracks.map(p.hears) == [false, false, true] && p.soloed?.contains("only Music") == true)
        p = try run(p, SetTrack(id: "music", muted: true))
        #expect(!p.tracks.contains(where: p.hears))
        #expect(p.soloed == "nothing can be heard: Music is soloed and muted")
        // Two soloed: only the one that is heard is named.
        p = try run(p, SetTrack(id: "main", solo: true))
        #expect(p.soloed == "only Main can be heard: it is soloed")
        p = try run(p, SetTrack(id: "music", muted: false))
        #expect(p.soloed == "only Main and Music can be heard: they are soloed")
        // One with nothing to hear on it.
        p.tracks[2].clips = []
        #expect(p.soloed == "only Main can be heard: it is soloed")
        p = try run(p, SetTrack(id: "main", solo: false))
        #expect(p.soloed == "nothing can be heard: Music is soloed and has no sound")
        // A project from before there was solo.
        let old = #"{"id":"t","kind":"audio","name":"T","clips":[]}"#
        #expect(try JSONDecoder().decode(Track.self, from: Data(old.utf8)).solo == false)
    }

    @Test func aTrackGoesWhereItIsListed() throws {
        var p = try project()
        p.tracks = [Track(id: "main", kind: .main, name: ""), Track(id: "s1", kind: .audio, name: ""), Track(id: "o1", kind: .overlay, name: ""),
                    Track(id: "s2", kind: .audio, name: ""), Track(id: "o2", kind: .overlay, name: "")]
        func listed(_ id: EntityID, _ place: Int) throws -> [String] {
            try run(p, ReorderTrack(id: id, index: p.trackIndex(id, listed: place))).tracksShown.map(\.id.raw)
        }
        #expect(p.tracksShown.map(\.id.raw) == ["o2", "o1", "main", "s1", "s2"])
        for place in 0...2 {
            #expect(try listed("o1", place).firstIndex(of: "o1") == place)
            #expect(try listed("o2", place).firstIndex(of: "o2") == place)
        }
        #expect(try listed("s2", 0) == ["o2", "o1", "main", "s2", "s1"])
        #expect(try listed("s1", 1) == ["o2", "o1", "main", "s2", "s1"])
        #expect(try listed("o1", 1) == ["o2", "o1", "main", "s1", "s2"])
        // One row up or down goes past a neighbor of its kind, whatever lies between them in the file.
        func moved(_ id: EntityID, up: Bool) throws -> [String]? { try p.trackIndex(id, up: up).map { try run(p, ReorderTrack(id: id, index: $0)).tracksShown.map(\.id.raw) } }
        #expect(try moved("o1", up: true) == ["o1", "o2", "main", "s1", "s2"])
        #expect(try moved("s1", up: false) == ["o2", "o1", "main", "s2", "s1"])
        #expect(try moved("o2", up: true) == nil && moved("s1", up: true) == nil && moved("s2", up: false) == nil)
    }

    @Test func aNudgeThatCannotBeSaysWhyInNames() throws {
        var p = try project()
        for n in [Int.max, Int.min, Int.max / 2, Int.min + 1] {
            #expect(throws: EditorError.self) { _ = try HandEdit.nudge(["o"], frames: n, in: p) }
            #expect(throws: EditorError.self) { try run(p, NudgeClips(ids: ["o"], frames: n)) }
        }
        func why(_ ids: Set<EntityID>, _ n: Int) throws -> String {
            let plan = try HandEdit.nudge(ids, frames: n, in: p)
            #expect(plan.commands.isEmpty)
            return plan.why ?? ""
        }
        #expect(try why(["o"], -1000).contains("cam would start before 0"))
        p.tracks[1].clips.append(Clip(id: "o2", asset: "cam", start: s(5), duration: s(2), sourceStart: .zero, sourceDuration: s(2)))
        p.tracks[1].clips.append(Clip(id: "o3", asset: "cam", start: s(9), duration: s(2), sourceStart: .zero, sourceDuration: s(2)))
        let blocked = try why(["o3"], -150)
        #expect(blocked.contains("is in the way on Over") && !blocked.contains("o2"), "\(blocked)")
        p.tracks[1].locked = true
        #expect(try why(["o"], 1).contains("Over is locked"))
    }

    @Test func aFrozenFrameHasNothingToSlip() throws {
        var p = try project()
        p.tracks[0].clips[1].sourceDuration = p.media[0].info.video.map { _ in Time(seconds: 1.0 / 60) } ?? Time(seconds: 1.0 / 60)
        let none = try HandEdit.slip("b", by: s(1), in: p)
        #expect(none.source == .zero && none.shift.by == .zero && none.shift.why == "A frozen frame is the same everywhere")
    }
}
