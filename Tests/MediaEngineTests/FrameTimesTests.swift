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

    /// The file's second edit begins in the middle of a frame, which starts with it.
    @Test func anEditThatBeginsInTheMiddleOfAFrame() async throws {
        let file = try PlayerTests.fixture(edits: [(1833, 0, 1), (5000, 58.75, 0.5)])
        defer { try? FileManager.default.removeItem(at: file) }
        let got = try await starts(file, [clip("a", at: 0, source: 36, frames: 60)], at: [18, 19, 20])
        let want: [Double?] = [18, 18.99, 19.49]
        #expect(got == want)
    }

    /// Frame 70 is split between two edits with nothing left out. In its second
    /// half it can still carry its start in the first edit, and is right.
    @Test func aFrameSplitBetweenTwoEdits() async throws {
        let file = try PlayerTests.fixture(edits: [(2350, 0, 1), (5000, 70.5, 1)])
        defer { try? FileManager.default.removeItem(at: file) }
        let c = Clip(id: "a", asset: "src", start: .zero, duration: f(60), sourceStart: Time(ticks: 294_000), sourceDuration: f(60))
        let got = try await starts(file, [c], at: [33, 34, 35])
        let want: [Double?] = [32.25, 33.25, 34.25]
        #expect(got == want)
    }

    /// A moment `frame` of the timeline that lies `ns` nanoseconds after the end
    /// of the file's first edit (before it when negative), by an exact count.
    struct Edge: CustomTestStringConvertible, Sendable {
        let ns: Double
        /// The first edit, half speed from frame 0: its end, and units in a second.
        let end: Int, scale: Int
        /// The clip: first tick and ticks used of the file, frames on the timeline.
        let first: Int64, ticks: Int64, frames: Int, frame: Int
        /// Hours before the first edit, and before the clip.
        var hours = 0
        var testDescription: String { "\(ns) ns, 1/\(scale) s, \(Double(ticks) / Double(frames * 8000))x, \(hours) h" }
    }

    /// A nanosecond, and less than one, decides here; rounded times do not.
    nonisolated static let edges: [Edge] = {
        // A file that counts in nanoseconds.
        var all: [Edge] = [-417, -3, -2, -1, 0, 1, 2, 3].map { (ns: Int) -> Edge in
            Edge(ns: Double(ns), end: 2_300_000_000 - ns, scale: 1_000_000_000, first: 288_000, ticks: 480_000, frames: 60, frame: 33)
        }
        all += [
            Edge(ns: -417, end: 2300, scale: 1000, first: 288_001, ticks: 479_998, frames: 60, frame: 33),
            Edge(ns: -1.42, end: 101_398, scale: 44100, first: 287_833, ticks: 479_987, frames: 60, frame: 33),
            Edge(ns: 1.42, end: 101_462, scale: 44100, first: 288_167, ticks: 480_013, frames: 60, frame: 33),
            Edge(ns: -2.27, end: 1400, scale: 600, first: 288_001, ticks: 14_679_946, frames: 1835, frame: 34),
            Edge(ns: -0.61, end: 1400, scale: 600, first: 288_001, ticks: 54_391_800, frames: 6799, frame: 34),
            Edge(ns: 0, end: 1400, scale: 600, first: 288_001, ticks: 543_998, frames: 68, frame: 34),
            Edge(ns: 0.61, end: 1400, scale: 600, first: 288_001, ticks: 54_407_800, frames: 6801, frame: 34),
            // Half and a third of the speed. A third of a second rounds down.
            Edge(ns: -2.27, end: 1060, scale: 600, first: 288_001, ticks: 7_339_946, frames: 1835, frame: 34),
            Edge(ns: 2.27, end: 1060, scale: 600, first: 288_001, ticks: 7_347_946, frames: 1837, frame: 34),
            Edge(ns: 0, end: 200, scale: 600, first: 0, ticks: 160_000, frames: 60, frame: 30),
            Edge(ns: 0, end: 14700, scale: 44100, first: 0, ticks: 160_000, frames: 60, frame: 30),
            // Ten hours into the file and the film.
            Edge(ns: -2.27, end: 1400, scale: 600, first: 288_001, ticks: 14_679_946, frames: 1835, frame: 34, hours: 10),
            Edge(ns: 0, end: 1400, scale: 600, first: 288_001, ticks: 543_998, frames: 68, frame: 34, hours: 10),
            Edge(ns: 2.27, end: 1400, scale: 600, first: 288_001, ticks: 14_695_946, frames: 1837, frame: 34, hours: 10),
        ]
        return all
    }()

    /// What follows the edit, a gap or another edit, has no say before its end,
    /// and all of it from there on.
    @Test(arguments: edges, [nil, 80]) func aMomentAtTheEndOfAnEdit(_ e: Edge, next: Double?) async throws {
        // The place by whole numbers, as a check of the table itself.
        let units: Int128 = Int128(e.first) * Int128(e.frames * 8000) + Int128(e.frame * 8000) * Int128(e.ticks)
        let edge: Int128 = Int128(e.end) * 240_000 * Int128(e.frames * 8000)
        let after: Int128 = units * Int128(e.scale) - edge
        let side: Int128 = e.ns < 0 ? -1 : (e.ns > 0 ? 1 : 0)
        #expect(after.signum() == side)
        var edits: [(ms: Int, frame: Double?, speed: Double)] = [(e.end, 0, 0.5), (e.scale * 9 / 10, next, 1)]
        if e.hours > 0 { edits.insert((e.hours * 3600 * e.scale, nil, 1), at: 0) }
        // So that the longer clips fit.
        if e.frames > 100 { edits.append((300 * e.scale, nil, 1)) }
        edits.append((e.scale / 2, 60, 1))
        let file = try PlayerTests.fixture(edits: edits, scale: e.scale)
        defer { try? FileManager.default.removeItem(at: file) }
        let hours = e.hours * 3600 * 30
        let c = Clip(id: "a", asset: "src", start: f(hours), duration: f(e.frames), sourceStart: f(hours) + Time(ticks: e.first), sourceDuration: Time(ticks: e.ticks))
        let got = try await starts(file, [c], at: [Double(hours + e.frame)])
        // The edit's last frame starts on an even frame of the file's time.
        let inFile: Double = (Double(e.end) / Double(e.scale) * 15 - 0.01).rounded(.down) * 2
        let last: Double = (inFile - Double(e.first) / 8000) * Double(e.frames * 8000) / Double(e.ticks)
        let want: Double? = e.ns < 0 ? last : next.map { (_: Double) -> Double in Double(e.frame) }
        let start: Double? = got[0].map { (g: Double) -> Double in g - Double(hours) }
        guard let want, let start else {
            #expect(want == nil && start == nil, "got \(String(describing: start)), should be \(String(describing: want))")
            return
        }
        #expect(abs(start - want) < 0.011, "got \(start), should be \(want)")
    }

    /// As far as a CMTime goes, a unit more or less still counts.
    @Test func placesAreComparedWithoutRoundingOrOverflow() {
        let scale = Int32.max, far = Int64.max / 4
        func at(_ v: Int64) -> CMTime { CMTime(value: v, timescale: scale) }
        let map = CMTimeMapping(source: CMTimeRange(start: at(far), duration: at(far)), target: CMTimeRange(start: at(-far), duration: at(far)))
        let before: [Bool] = [-1, 0, 1].map { (d: Int64) -> Bool in FrameTimes.isMoment(at(-5), through: map, before: at(far * 2 - 5 + d)) }
        #expect(before == [false, false, true])
        let back: [Bool] = [-1, 0, 1].map { (d: Int64) -> Bool in FrameTimes.isMoment(at(-far - 7), through: map, before: at(far - 7 + d)) }
        #expect(back == [false, false, true], "also before the start of the clip")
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
