import AVFoundation
import EditorCore
import Foundation
@testable import MediaEngine
import Testing

/// When the frame shown at a moment of the timeline starts, read from the
/// file (`FrameTimes`): through cuts, speed, gaps and frames of any length.
@Suite("Frame times")
struct FrameTimesTests {
    func f(_ n: Int) -> Time { Time(ticks: Int64(n) * 8000) }

    /// The start of the overlay's frame at each moment, in frames of 1/30 s.
    func starts(_ file: URL, _ clips: [Clip], at moments: [Double], rate: FrameRate = .fps30) async throws -> [Double?] {
        var p = Project(id: "project_t", name: "t", settings: ProjectSettings(width: 320, height: 240, frameRate: rate, dynamicRange: .sdr))
        p.media = [MediaAsset(id: "src", path: file.path, name: "src", fingerprint: "f", info: try await AVMediaProber().probe(file))]
        var main = Track(id: "main", kind: .main, name: "Main")
        main.clips = clips
        p.tracks = [main]
        let built = try await CompositionBuilder().build(p)
        let track = try #require(built.composition.tracks(withMediaType: .video).first).trackID
        return moments.map { (m: Double) -> Double? in
            let start: Double? = built.late.times.start(track, at: CMTime(seconds: m / 30, preferredTimescale: 240_000))
            return start.map { (s: Double) -> Double in (s * 3000).rounded() / 100 }
        }
    }

    func clip(_ id: String, at start: Int, source: Int, frames: Int, lasting: Int? = nil) -> Clip {
        Clip(id: EntityID(id), asset: "src", start: f(start), duration: f(lasting ?? frames), sourceStart: f(source), sourceDuration: f(frames))
    }

    @Test func throughCutsGapsAndSpeed() async throws {
        let got = try await starts(PlayerTests.fixture, [clip("a", at: 0, source: 10, frames: 5), clip("b", at: 10, source: 40, frames: 20, lasting: 10),
                                                         clip("c", at: 20, source: 70, frames: 5, lasting: 20)],
                                   at: [0, 4, 4.5, 7, 10, 11, 19, 20, 21, 23, 24, 39])
        let want: [Double?] = [0, 4, 4, nil, 10, 11, 19, 20, 20, 20, 24, 36]
        #expect(got == want)
    }

    /// From frame 100 on every frame lasts a second, and is right all that time.
    @Test func aFrameLastsUntilTheNextOneInItsFile() async throws {
        let got = try await starts(PlayerTests.slowTail, [clip("a", at: 0, source: 90, frames: 100)], at: [9, 10, 11, 25, 39, 40, 69, 70, 95])
        let want: [Double?] = [9, 10, 10, 10, 10, 40, 40, 70, 70]
        #expect(got == want)
    }

    /// 30 frames in a 60 frame timeline: each one counts twice.
    @Test func aFileSlowerThanTheTimeline() async throws {
        let got = try await starts(PlayerTests.fixture, [clip("a", at: 0, source: 0, frames: 30)], at: [0, 0.5, 1, 1.5, 28.5, 29, 29.5], rate: .fps60)
        let want: [Double?] = [0, 0, 1, 1, 28, 29, 29]
        #expect(got == want)
    }

    /// The speed is in the file's own edit list, the clip plays at 1x.
    @Test(arguments: [0.5, 2]) func aFileWithASpeedOfItsOwn(rate: Double) async throws {
        let got = try await starts(try PlayerTests.fixture(playing: rate), [clip("a", at: 0, source: 36, frames: 60)], at: [0, 1, 2, 32, 33, 33.5])
        let want: [Double?] = rate == 2 ? [0, 1, 2, 32, 33, 33.5] : [0, 0, 2, 32, 32, 32]
        #expect(got == want)
    }

    /// 29.97 in 30: every frame starts a little after the timeline's, from the
    /// first few millionths of a second on, so the one before it is right.
    @Test func aFileAHairSlowerThanTheTimeline() async throws {
        let speed = 1001.0 / 1000
        let c = Clip(id: "a", asset: "src", start: .zero, duration: Time(seconds: speed), sourceStart: .zero, sourceDuration: Time(seconds: 1))
        let got = try await starts(PlayerTests.fixture, [c], at: [0, 1, 2, 15])
        let frames: [Double] = [0, 0, 1, 14]
        let want: [Double?] = frames.map { (n: Double) -> Double? in (n * speed * 100).rounded() / 100 }
        #expect(got == want)
    }

    /// A landing is drawn `limit` times at most; the next one, also at the same
    /// moment, has all of them again.
    @Test func everyLandingHasItsOwnCount() {
        let late = LateFrames(FrameTimes(AVMutableComposition(), files: []))
        for _ in 0..<2 {
            late.landing()
            #expect((0..<LateFrames.limit).allSatisfy { _ in late.isOpen(f(35)) })
            #expect(!late.isOpen(f(35)) && !late.isOpen(f(35)), "taken as it is, and stays so")
        }
        #expect(late.isOpen(f(36)))
    }
}
