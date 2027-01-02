import AVFoundation
import EditorCore
@testable import EditorKit
import Foundation
import IOKit.pwr_mgt
@testable import MediaEngine
import Testing

/// What is left of an export when it is through: its record, its still, and the Mac's sleep.
@Suite("After an export", .serialized)
struct ExportEndTests {
    typealias Bench = LayerTests.Bench

    /// What keeps this Mac awake, by the names this process gave.
    static func awake() -> [String] {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let d = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return (d[NSNumber(value: getpid())] ?? []).filter { ($0[kIOPMAssertionTypeKey] as? String)?.contains("UserIdleSystemSleep") == true }.compactMap { $0[kIOPMAssertionNameKey] as? String }
    }

    /// White in an HLG film is at 75% of its signal. In a picture it is white.
    @MainActor @Test func theStillOfAnHDRFilmShowsWhiteAsWhite() async throws {
        for (signal, want) in [(0.75, 244.0...255), (0.5, 120...160), (0, 0...3)] {
            let url = try await SourceColorTests.file(RGB(signal, signal, signal), hlg: true)
            defer { try? FileManager.default.removeItem(at: url) }
            let p = ColorTools.Pixels(try await FinishedStill.make(url.path, size: 160))
            let c = FaceTests.at(p, 0.5, 0.5)
            #expect(want.contains(c.0 * 255) && abs(c.0 - c.2) < 0.02, "\(signal): \(c)")
        }
        let plain = try await SourceColorTests.file(RGB(1, 1, 1), hlg: false)
        defer { try? FileManager.default.removeItem(at: plain) }
        let p = ColorTools.Pixels(try await FinishedStill.make(plain.path, size: 160))
        #expect(FaceTests.at(p, 0.5, 0.5).0 > 0.97)
    }

    @MainActor @Test func anExportIsRememberedAndKeepsTheMacAwake() async throws {
        let b = try await Bench()
        let film = try await SourceColorTests.file(RGB(0.5, 0.5, 0.5), hlg: false)
        defer { try? FileManager.default.removeItem(at: film) }
        try await b.call("media.import", ["paths": .array([.string(film.path)])])
        let p = try await b.project
        try await b.call("clip.add", ["track": .string(p.tracks[0].id.raw), "asset": .string(p.media[0].id.raw), "start": .number(0)])
        let out = b.dir.appendingPathComponent("out.mp4"), why = "Exporting out.mp4"
        let digest = try await b.project.renderDigest()
        #expect(!Self.awake().contains(why))
        let job = try #require(try await b.call("export.start", ["path": .string(out.path), "preset": .string("reel")])["jobId"]?.stringValue)
        // A cut while it runs is not in the film.
        try await b.call("track.set", ["id": .string(p.tracks[0].id.raw), "muted": .bool(true)])
        var held = false
        while try await b.runtime.jobs.info(job).state == .running {
            if Self.awake().contains(why) { held = true }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(held && !Self.awake().contains(why))
        let done = try await b.runtime.jobs.info(job), book = ExportBook(directory: b.editor.settings.directory)
        let r = try #require(book.recent(of: p.id.raw).first, "\(done)")
        let mark = try Editor.fingerprint(out), cut = try await b.project
        #expect(r.path == out.path && r.preset == "reel" && r.digest == digest && r.fingerprint == mark)
        let whole = try Editor.mark(out)
        #expect(r.changed(at: cut) && book.record(of: out.path) == r && r.mark == whole)
        // The job tells which file it placed, and of which cut.
        #expect(done.result?["mark"]?.stringValue == whole && done.result?["renderDigest"]?.stringValue == digest)
        try await b.call("history.undo")
        let back = try await b.project
        #expect(!r.changed(at: back))
        // S10: asked with the cut and the preset as the export takes them, and a no leaves nothing.
        let jobs = await b.runtime.jobs.list().count, preset = b.editor.settings.current.exportPresets["reel"]
        var asks = EditContext.current
        asks.check = { cut, named in throw EditorError(.conflict, "\(cut == back) \(named == preset)") }
        let other = b.dir.appendingPathComponent("other.mp4"), start = try #require(b.runtime.tool("export.start"))
        await #expect { _ = try await EditContext.$current.withValue(asks) { try await start.call(b.editor, arguments: .object(["path": .string(other.path), "preset": .string("reel")])) } } throws: { "\($0)".contains("true true") }
        #expect(await b.runtime.jobs.list().count == jobs && !FileManager.default.fileExists(atPath: other.path))
        // One that is stopped leaves no record, and lets the Mac sleep.
        let stopped = try #require(try await b.call("export.start", ["path": .string(out.path), "preset": .string("story"), "overwrite": .bool(true)])["jobId"]?.stringValue)
        try await b.runtime.jobs.cancel(stopped)
        #expect(try await b.runtime.jobs.wait(stopped, timeout: 60).state == .cancelled)
        #expect(book.all(of: p.id.raw).count == 1 && !Self.awake().contains(why))
        await b.clean()
    }
}
