import EditorCore
import EditorKit
import Foundation

/// `bombilla footage` and `bombilla export`: for a person or a script at a
/// terminal on a Mac without the window.
public enum HeadlessCommands {
    private static func line(_ f: Footage.File) -> String {
        let v = f.info?.video, size = v.map { "\($0.width)×\($0.height)" } ?? ""
        let length = f.kind == .picture ? "" : f.info.map { String(format: "%.1f s", $0.duration.seconds) } ?? ""
        let more = f.problem ?? [v.map { $0.frameRate > 0 ? String(format: "%g fps", $0.frameRate) : "" } ?? "", v?.codec ?? "", (v?.bitDepth ?? 8) > 8 ? "10-bit" : ""].filter { !$0.isEmpty }.joined(separator: " ")
        let when = f.recorded.formatted(.iso8601.year().month().day().dateSeparator(.dash).dateTimeSeparator(.space).time(includingFractionalSeconds: false))
        return [when, f.name.padding(toLength: max(28, f.name.count), withPad: " ", startingAt: 0), length, size, more, "\(f.bytes / 1_000_000) MB"].joined(separator: "  ")
    }

    /// Prints what a card or folder holds; without one, what is connected.
    public static func footage(_ folder: String?) async throws {
        guard let folder else {
            let cards = Footage.cards()
            if cards.isEmpty { print("no card, camera or disk is connected") }
            for c in cards { print("\(c.path)\(c.camera ? "  (camera)" : "")  \(c.bytes / 1_000_000_000) GB") }
            return
        }
        let l = try await Footage.list(folder)
        for f in l.files { print(line(f)) }
        for (kind, n) in l.others.sorted(by: { $0.key < $1.key }) { print("\(n) other \(kind.isEmpty ? "files" : kind)") }
    }

    /// Exports a project that is not open anywhere.
    public static func export(_ project: String, to path: String, preset name: String, footage: [String], draft: Bool, replace: Bool, settings: UserSettingsStore,
                              say: @escaping @Sendable (String) -> Void) async throws -> ExportEngine.Report {
        let presets = settings.current.exportPresets
        guard let preset = presets[name] else { throw EditorError(.notFound, "no export preset \(name); there is \(presets.keys.sorted().joined(separator: ", "))") }
        var out = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        if out.pathExtension.isEmpty { out.appendPathExtension(preset.container.rawValue) }
        guard out.pathExtension.lowercased() == preset.container.rawValue else { throw EditorError.invalid("preset \(name) makes a .\(preset.container.rawValue) file") }
        guard replace || !FileManager.default.fileExists(atPath: out.path) else { throw EditorError(.conflict, "\(out.path) exists; add --overwrite to replace it") }
        let runtime = await MainActor.run { EditorRuntime(settings: settings) }, media = await MainActor.run { runtime.media }
        let url = Editor.packageURL(project)
        let session = try await runtime.editor.openProject(at: url.path)
        var p = await session.project
        let digest = try p.renderDigest()
        // Originals somewhere else on this Mac; the project itself is not changed.
        let gone = p.mediaOnTimeline.filter { Previews.fits($0) && $0.original(package: url) == nil }
        for (id, path) in Footage.find(gone, in: footage) {
            if let i = p.media.firstIndex(where: { $0.id == id }) { p.media[i].path = path }
        }
        let last = Said()
        let report: ExportEngine.Report
        do {
            report = try await ExportTools.run(p, revision: await session.revision, preset: preset, options: settings.current.export, to: out, replace: replace, draft: draft, media: media) { f, message in
                if last.isNew("\(Int(f * 100))% \(message)") { say("\(Int(f * 100))% \(message)") }
            }
        } catch {
            try? await runtime.editor.closeProject()
            throw error
        }
        ExportTools.keep(report, project: p, package: url, preset: name, format: preset, digest: digest, settings: settings)
        try await runtime.editor.closeProject()
        return report
    }

    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var last = ""
        func isNew(_ s: String) -> Bool { lock.withLock { defer { last = s }; return s != last } }
    }
}
