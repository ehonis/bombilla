import AVFoundation
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// Stall handling in segment export. A stall limit of zero makes the
/// watchdog give up reads while copyNextSampleBuffer runs; when it cancelled
/// the reader from its own thread, this crashed inside the read (SIGSEGV in
/// FigVisualContextGetEarliestSequentialImageTime) on every run.
@Suite("Export stalls", .serialized)
struct ExportStallTests {
    let preset = ExportPreset(width: 320, height: 240, frameRate: .fps30, dynamicRange: .sdr,
                              videoCodec: .h264, videoBitrateMbps: 4, container: .mp4)
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-stall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func setup() async throws -> (BuiltComposition, Unchecked<[String: Any]>) {
        var p = try await OpenGOPTests().project()
        p.settings = preset.settings(for: p.settings)
        let built = try await CompositionBuilder().build(p)
        return (built, Unchecked(ExportEngine.videoSettings(preset, p.settings, speedOverQuality: true)))
    }

    /// Segment k of the 53-frame fixture timeline, 15 frames long.
    func segment(_ k: Int, _ name: String) -> ExportEngine.Segment {
        ExportEngine.Segment(index: k, start: Time(ticks: Int64(k) * 15 * 8000), end: Time(ticks: Int64(k + 1) * 15 * 8000),
                             frames: 15, hash: "x", url: dir.appendingPathComponent(name + ".mov"))
    }

    /// 3 rounds always; `BOMBILLA_STALL_ROUNDS` (60 found the crash) for a
    /// stress run, which belongs in a process of its own: run with the whole
    /// suite, the reads it gave up never returned (about 200 parked) and
    /// every later export in the process stalled (measured).
    @Test func givingUpReadsUnderLoadDoesNotCrash() async throws {
        let (built, settings) = try await setup()
        var stalled = 0
        let rounds = Int(ProcessInfo.processInfo.environment["BOMBILLA_STALL_ROUNDS"] ?? "") ?? 3
        for r in 0..<rounds {
            try await withThrowingTaskGroup(of: Bool.self) { g in
                for k in 0..<3 {
                    let s = segment(k, "\(r)-\(k)")
                    g.addTask {
                        do {
                            _ = try await ExportEngine.renderSegment(built, s, settings: settings.value, to: s.url, stallLimit: 0)
                            return false
                        } catch is ExportEngine.Stalled { return true }
                    }
                }
                for try await st in g where st { stalled += 1 }
            }
        }
        #expect(stalled > 0, "a zero limit gives reads up")
        // Every read given up must still return, or its reader keeps a
        // decoder and later exports in the process starve.
        var waited = 0
        while ExportEngine.GuardedReader.givenUp.returned < ExportEngine.GuardedReader.givenUp.given, waited < 100 {
            try await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        let n = ExportEngine.GuardedReader.givenUp
        print("given up \(n.given), returned \(n.returned)")
        #expect(n.returned == n.given, "\(n.given - n.returned) given-up reads never returned")
    }

    @Test func aStalledFirstReadIsReadAgainFromEarlier() async throws {
        let (built, settings) = try await setup()
        for k in 0..<3 {
            let s = segment(k, "retry-\(k)")
            let n = try await ExportEngine.renderSegmentWithRetry(built, s, settings: settings.value, to: s.url,
                                                                   stallLimit: 20, firstLimit: 0)
            #expect(n == 15, "segment \(k) gave \(n) frames")
        }
    }

    @Test func everyAttemptStalledIsAnError() async throws {
        let (built, settings) = try await setup()
        let s = segment(1, "fail")
        await #expect {
            _ = try await ExportEngine.renderSegmentWithRetry(built, s, settings: settings.value, to: s.url, stallLimit: 0)
        } throws: { ($0 as? EditorError)?.message.hasPrefix("segment 2 could not be read") == true }
    }
}
