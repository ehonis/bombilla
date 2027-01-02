@testable import EditorCore
import Foundation
import Testing
@testable import EditorKit

@Suite struct ExportBookTests {
    private func film(_ id: EntityID = "project_a") -> Project {
        let end = Time(seconds: 4)
        var p = Project(id: id, name: "Film", settings: .init(width: 320, height: 180, frameRate: .fps30, dynamicRange: .sdr))
        p.media = [MediaAsset(id: "shot", path: "/shot.mov", name: "Shot", fingerprint: "one", info: MediaInfo(duration: end, video: nil, audio: nil))]
        p.tracks = [Track(id: "main", kind: .main, name: "Main")]
        p.tracks[0].clips = [Clip(id: "c", asset: "shot", start: .zero, duration: end, sourceStart: .zero, sourceDuration: end)]
        return p
    }

    private func file(_ name: String, _ text: String, in dir: URL) throws -> URL {
        let u = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: u)
        return u
    }

    private func record(_ p: Project, _ u: URL, package: URL? = nil, date: Date = Date()) throws -> ExportRecord {
        ExportRecord(project: p, package: package, path: u.path, date: date, preset: "reel", format: nil, digest: try p.renderDigest(), fingerprint: try Editor.fingerprint(u))
    }

    @Test func theLastTenOfEachProjectStayForTheNextSession() throws {
        let dir = tempDir(), a = film(), b = film("project_b")
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<12 { try ExportBook(directory: dir).add(record(a, file("a\(i).mp4", "film \(i)", in: dir))) }
        try ExportBook(directory: dir).add(record(b, file("b.mp4", "other", in: dir)))
        // The same place again: only the newest describes that file.
        try ExportBook(directory: dir).add(record(a, file("a11.mp4", "film 11 again", in: dir)))
        let book = ExportBook(directory: dir), names = book.recent(of: a.id.raw).map { ($0.path as NSString).lastPathComponent }
        #expect(names == (2...11).reversed().map { "a\($0).mp4" })
        #expect(book.recent(of: b.id.raw).count == 1)
        #expect(book.recent(of: a.id.raw)[0].preset == "reel")
        #expect(book.all(of: "../../settings").isEmpty)
    }

    @Test func aCutMadeAfterTheExportMakesItsFileOld() throws {
        let dir = tempDir(), p = film(), book = ExportBook(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = try file("film.mp4", "film", in: dir)
        try book.add(record(p, u))
        #expect(book.outdated(u.path, open: p) == nil)
        var cut = p
        cut.tracks[0].clips[0].duration = Time(seconds: 2)
        #expect(book.outdated(u.path, open: cut)?.path == u.path)
        // Moved by the person, it is still that export.
        let moved = dir.appendingPathComponent("renamed.mp4")
        try FileManager.default.moveItem(at: u, to: moved)
        #expect(book.outdated(moved.path, open: cut)?.path == u.path)
        // A file Bombilla did not make says nothing, at the old place too.
        let other = try file("film.mp4", "somebody else's film", in: dir)
        #expect(book.record(of: other.path) == nil && book.outdated(other.path, open: cut) == nil)
        #expect(book.outdated(dir.appendingPathComponent("none.mp4").path, open: cut) == nil)
    }

    @Test func aFileIsComparedWithTheVersionItWasMadeFrom() throws {
        let dir = tempDir(), book = ExportBook(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        var p = film()
        p.versions = [Version(id: "v1", name: "Long", state: p.versionState), Version(id: "v2", name: "Short", state: p.versionState)]
        p.version = "v1"
        let u = try file("long.mp4", "long", in: dir)
        try book.add(record(p, u))
        #expect(book.record(of: u.path)?.versionName == "Long")
        // Over to the other version, and a cut there.
        var other = try #require(p.showing("v2"))
        #expect(other.version == "v2")
        other.tracks[0].clips[0].duration = Time(seconds: 1)
        #expect(book.outdated(u.path, open: other) == nil)
        #expect(book.record(of: u.path)?.isShown(in: other) == false)
        // A cut in its own.
        p.tracks[0].clips[0].duration = Time(seconds: 1)
        #expect(book.outdated(u.path, open: p) != nil && book.record(of: u.path)?.isShown(in: p) == true)
    }

    @Test func aFormatThatLeftThingsOpenComesBackOverAPresetThatFilledThem() {
        let film = ProjectSettings(width: 320, height: 180, frameRate: .fps30, dynamicRange: .hlg)
        let was = ExportPreset(videoCodec: .hevc)
        let now = ExportPreset(width: 1920, height: 1080, frameRate: .fps60, dynamicRange: .sdr, videoCodec: .hevc, videoBitrateMbps: 5)
        let again = was.filled(where: now, for: film)
        #expect(again.settings(for: film) == film && again.videoBitrateMbps == ExportPreset.usualMbps)
        #expect(again.width == 320 && again.height == 180 && again.frameRate == .fps30 && again.dynamicRange == .hlg)
        // Where the preset leaves it open too, nothing is fixed.
        #expect(was.filled(where: was, for: film) == was)
        // What was said stays.
        #expect(now.filled(where: was, for: film) == now)
    }

    @Test func aClosedProjectIsReadFromItsFolder() async throws {
        struct NoProbe: MediaProber { func probe(_ url: URL) async throws -> MediaInfo { MediaInfo(duration: .zero, video: nil, audio: nil) } }
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(settings: try UserSettingsStore(directory: dir), prober: NoProbe()), book = ExportBook(directory: dir)
        let session = try await editor.createProject(at: dir.appendingPathComponent("Film").path, name: "Film", settings: film().settings)
        let u = try file("film.mp4", "film", in: dir)
        try book.add(record(await session.project, u, package: session.url))
        try await editor.closeProject()
        #expect(book.outdated(u.path, open: nil) == nil)
        #expect(book.outdated(u.path, open: film()) == nil)
        let again = try await editor.openProject(at: session.url.path)
        let main = await again.project.tracks[0].id
        _ = try await again.apply([SetTrack(id: main, solo: true)])
        // Open somewhere, its folder alone does not tell.
        #expect(book.outdated(u.path, open: nil) == nil)
        try await editor.closeProject()
        #expect(book.outdated(u.path, open: nil) != nil)
    }
}
