@testable import EditorCore
import Foundation
import Testing

@Suite struct CoverTests {
    func face(_ x: Double, _ y: Double = 0.5, size: Double = 0.1) -> FoundFace {
        FoundFace(box: Box(x: x, y: y, width: size, height: size), confidence: 1)
    }

    func project() throws -> Project {
        var p = Project(id: "p", name: "p", settings: ProjectSettings(width: 100, height: 100, frameRate: .fps30, dynamicRange: .sdr))
        p.tracks = [Track(id: "main", kind: .main, name: "Main")]
        p.media = [MediaAsset(id: "cam", path: "/x", name: "cam", fingerprint: "", info: MediaInfo(duration: Time(seconds: 20), video: VideoInfo(width: 200, height: 100, frameRate: 30, codec: "hvc1"), audio: nil))]
        p.tracks[0].clips = [Clip(id: "a", asset: "cam", start: .zero, duration: Time(seconds: 4), sourceStart: Time(seconds: 10), sourceDuration: Time(seconds: 4))]
        return p
    }

    @Test func theBoxIsASquareAroundTheFaceSteadyAndRaised() {
        let frames = (0..<60).map { i in [face(0.3 + (i % 2 == 0 ? 0.004 : -0.004), size: i == 30 ? 0.13 : 0.1)] }
        let who = FaceTracker.people(frames, aspect: 1, fps: 30)
        #expect(who.count == 1 && who[0].found == 60)
        let path = FaceTracker.path(who[0], aspect: 1)
        #expect(path.count == 60)
        #expect(abs(path[10].width - 0.16) < 1e-3 && abs(path[10].height - 0.16) < 1e-3)
        #expect(abs(path[10].y - (0.5 - 0.012)) < 1e-3)
        // The trembling is gone.
        for (a, b) in zip(path[5..<20], path[6..<21]) { #expect(abs(a.x - b.x) < 0.0015) }
        // The one large frame makes the box larger ahead of time, slowly.
        #expect(path[30].width > 0.2 && path[20].width > 0.161)
        for (a, b) in zip(path, path.dropFirst()) { #expect(abs(a.width - b.width) < 0.005) }
    }

    @Test func aWidePictureGetsASquareInPixels() {
        let f = (0..<20).map { _ in [FoundFace(box: Box(x: 0.5, y: 0.5, width: 0.05, height: 0.1), confidence: 1)] }
        let b = FaceTracker.path(FaceTracker.people(f, aspect: 2, fps: 30)[0], aspect: 2)[10]
        #expect(abs(b.width * 2 - b.height) < 1e-3)
    }

    @Test func gapsHoldAndJumpsAreSomeoneElse() {
        var frames: [[FoundFace]] = (0..<90).map { i in (20..<35).contains(i) || i > 70 ? [] : [face(0.3)] }
        frames[40] = [face(0.9)]
        frames[41] = [face(0.9), face(0.3)]
        let who = FaceTracker.people(frames, aspect: 1, fps: 30)
        #expect(who.count == 2 && who[1].found == 2)
        let path = FaceTracker.path(who[0], aspect: 1)
        #expect(path.count == 90)
        for b in path { #expect(abs(b.x - 0.3) < 1e-3) }
        // Someone who comes back elsewhere after a while joins in when asked.
        var back = frames
        for i in 75..<90 { back[i] = [face(0.7)] }
        let all = FaceTracker.people(back, aspect: 1, fps: 30)
        let one = FaceTracker.rejoined(all[0], from: Array(all.dropFirst()))
        #expect(abs(FaceTracker.path(one, aspect: 1)[85].x - 0.7) < 1e-3)
    }

    @Test func aPinMovesTheFramesAroundIt() throws {
        var p = try project()
        let path = (0..<300).map { i in Box(x: 0.2 + Double(i) * 0.001, y: 0.5, width: 0.1, height: 0.2) }
        try PutCover(cover: Cover(id: "c", name: "Face", asset: "cam", start: Time(seconds: 8), step: Time(seconds: 1.0 / 30), path: path)).apply(to: &p)
        func x(_ t: Double) -> Double { p.covers[0].box(at: Time(seconds: 10 + t))!.x - p.covers[0].pathBox(at: Time(seconds: 10 + t)).x }
        var pin = PinCover(id: "c", time: Time(seconds: 2), x: p.covers[0].box(at: Time(seconds: 12))!.x + 0.1)
        try pin.prepare(in: p)
        try pin.apply(to: &p)
        #expect(abs(x(2) - 0.1) < 1e-9)
        #expect(x(1.8) > 0.05 && x(1.8) < 0.1 && abs(x(1.4)) < 1e-9 && abs(x(2.6)) < 1e-9)
        #expect(p.covers[0].box(at: Time(seconds: 12))!.width == 0.1)
        // Held until the next one.
        var hold = PinCover(id: "c", time: Time(seconds: 3), width: 0.3, hold: true)
        try hold.prepare(in: p)
        try hold.apply(to: &p)
        #expect(abs(p.covers[0].box(at: Time(seconds: 17))!.width - 0.3) < 1e-9)
        var back = UnpinCover(id: "c")
        try back.prepare(in: p)
        try back.apply(to: &p)
        #expect(p.covers[0].box(at: Time(seconds: 12)) == p.covers[0].pathBox(at: Time(seconds: 12)))
    }

    @Test func aBoxPlacedByHandStaysWhereItIsPut() throws {
        var p = try project()
        var add = AddCover(clip: "a", x: 0.8, y: 0.2, width: 0.1, from: Time(seconds: 1), id: "box")
        try add.prepare(in: p)
        try add.apply(to: &p)
        let c = p.covers[0]
        #expect(c.box(at: Time(seconds: 10.5)) == nil)
        #expect(c.box(at: Time(seconds: 11)) == Box(x: 0.8, y: 0.2, width: 0.1, height: 0.2))   // a square on a 2:1 picture
        for (t, x) in [(1.0, 0.2), (3.0, 0.6)] {
            var pin = PinCover(id: "box", time: Time(seconds: t), x: x)
            try pin.prepare(in: p)
            try pin.apply(to: &p)
        }
        #expect(abs(p.covers[0].box(at: Time(seconds: 12))!.x - 0.4) < 1e-9)
        #expect(abs(p.covers[0].box(at: Time(seconds: 19))!.x - 0.6) < 1e-9)
    }

    @Test func coversStayWithTheFootage() throws {
        var p = try project()
        var add = AddCover(clip: "a", id: "box")
        try add.prepare(in: p)
        try add.apply(to: &p)
        #expect(ProjectDiff(from: try project(), to: p).changed == ["a"])
        try ShowCovers(clip: "a", shown: false).apply(to: &p)
        #expect(p.covers(on: p.tracks[0].clips[0]).isEmpty)
        let q = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(q == p)
        try RemoveClips(ids: ["a"]).apply(to: &p)
        try RemoveMedia(ids: ["cam"]).apply(to: &p)
        #expect(p.covers.isEmpty)
    }

    @Test func whatIsNotUnderABoxCounts() {
        let f = Box(x: 0.5, y: 0.5, width: 0.2, height: 0.2)
        #expect(FaceTracker.uncovered(f, by: []) == 1)
        #expect(FaceTracker.uncovered(f, by: [Box(x: 0.5, y: 0.5, width: 0.3, height: 0.3)]) == 0)
        #expect(FaceTracker.uncovered(f, by: [Box(x: 0.4, y: 0.5, width: 0.2, height: 0.3)]) == 0.5)
        #expect(FaceTracker.uncovered(f, by: []) { x, _ in x > 0.5 } == 0.5)
    }
}
