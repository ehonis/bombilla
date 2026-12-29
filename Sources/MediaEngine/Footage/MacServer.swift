import EditorCore
import EditorKit
import Foundation

/// The other end of `MacLink`: `bombilla remote`, started by ssh. Reads one
/// request, answers it and ends. Closing its input stops it.
public enum MacServer {
    static var work: URL { Caches.folder("remote") }

    public static func run(settings: UserSettingsStore) async -> Int32 {
        guard let line = readLine(strippingNewline: true), let r = try? JSONDecoder().decode(MacRequest.self, from: Data(line.utf8)) else {
            say(MacAnswer(error: "this is for another Mac's Bombilla: see mac.set"))
            return 2
        }
        // The other side went away: nobody is waiting for this any more.
        Thread.detachNewThread { while readLine() != nil {}; exit(1) }
        do {
            say(MacAnswer(result: try await answer(r, settings)))
            return 0
        } catch {
            say(MacAnswer(error: (error as? EditorError)?.message ?? error.localizedDescription))
            return 1
        }
    }

    private static let lock = NSLock()
    private static func say(_ a: MacAnswer) {
        guard let d = try? JSONEncoder().encode(a) else { return }
        lock.withLock { try? FileHandle.standardOutput.write(contentsOf: d + [0x0A]) }
    }

    @Sendable private static func progress(_ f: Double, _ message: String) { say(MacAnswer(progress: f, message: message)) }

    private static func answer(_ r: MacRequest, _ settings: UserSettingsStore) async throws -> JSONValue {
        switch r.act {
        case .hello:
            try FileManager.default.createDirectory(at: try folder(r.id), withIntermediateDirectories: true)
            let free = try? work.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            return try JSONValue(encoding: MacHello(app: Editor.version, version: MacRequest.version, work: work.path, free: Int(free ?? 0)))
        case .cards:
            return try JSONValue(encoding: Footage.cards())
        case .list:
            return try JSONValue(encoding: try await Footage.list(r.path ?? "") { progress(Double($0) / Double(max(1, $1)), "\($0) of \($1) files read") })
        case .previews:
            return try JSONValue(encoding: try await previews(r))
        case .find:
            let media = r.media ?? [], here = media.filter { FileManager.default.fileExists(atPath: $0.path) }
            var out = Footage.find(media.filter { a in !here.contains { $0.id == a.id } }, in: r.folders ?? [])
            for a in here { out[a.id] = a.path }
            return try JSONValue(encoding: Dictionary(uniqueKeysWithValues: out.map { ($0.key.raw, $0.value) }))
        case .export:
            return try JSONValue(encoding: try await export(r, settings))
        case .clear:
            let folder = try folder(r.id)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            return .object(["cleared": .bool(true)])
        }
    }

    /// Where a project's exports work; without one, all of it.
    private static func folder(_ id: String?) throws -> URL {
        guard let id else { return work }
        guard ProjectFolder.safe(id) else { throw EditorError.invalid("not a project id") }
        return work.appendingPathComponent(id)
    }

    private static func previews(_ r: MacRequest) async throws -> MacPreviews {
        let paths = try Footage.expand(r.paths ?? [])
        let (assets, failed) = await Footage.assets(paths)
        // Kept, so files asked for again are only sent again.
        let kept = work.appendingPathComponent("previews"), batch = work.appendingPathComponent("batches/\(UUID().uuidString)")
        let fm = FileManager.default
        for old in (try? fm.contentsOfDirectory(at: batch.deletingLastPathComponent(), includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            if let d = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate, d.timeIntervalSinceNow < -86_400 { try? fm.removeItem(at: old) }
        }
        try fm.createDirectory(at: batch, withIntermediateDirectories: true)
        let made = await PreviewMaker.makeAll(assets, in: kept, settings: r.footage ?? .init()) { progress($0, $1) }
        for a in assets where made[a.id] == nil {
            let n = Previews.name(a.path, fingerprint: a.fingerprint, picture: a.kind == .image)
            try fm.linkItem(at: kept.appendingPathComponent(n), to: batch.appendingPathComponent(n))
        }
        var all = failed
        for a in assets { if let why = made[a.id] { all[a.path] = "no preview: \(why)" } }
        return MacPreviews(assets: assets.filter { made[$0.id] == nil }, failed: all, folder: batch.path)
    }

    /// Exports a project another Mac sent. Its settings and caches come with
    /// it (`BOMBILLA_HOME`, `BOMBILLA_CACHES`): nothing of this Mac's own is
    /// read or changed.
    private static func export(_ r: MacRequest, _ settings: UserSettingsStore) async throws -> MacExport {
        guard let path = r.path, let preset = r.preset else { throw EditorError.invalid("export needs path and preset") }
        let folder = URL(fileURLWithPath: path)
        guard settings.directory.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") else { throw EditorError.invalid("export runs with the settings that were sent") }
        try ProjectFolder.arrive(folder)
        let runtime = await MainActor.run { EditorRuntime(settings: settings) }, editor = runtime.editor, media = await MainActor.run { runtime.media }
        let session = try await editor.openProject(at: folder.appendingPathComponent(ProjectFolder.project).path)
        let p = await session.project
        // The sender already refused what its person had not allowed.
        try editor.trust.allow(editor.trust.foreign(in: p, package: session.url).map(\.code))
        let out = folder.appendingPathComponent("out.\(preset.container.rawValue)")
        try? FileManager.default.removeItem(at: out)
        let report = try await ExportTools.run(p, revision: 0, preset: preset, options: editor.settings.current.export, to: out, replace: true, draft: r.draft ?? false, media: media) { progress($0, $1) }
        try await editor.closeProject()
        return MacExport(report: report, file: out.path)
    }
}
