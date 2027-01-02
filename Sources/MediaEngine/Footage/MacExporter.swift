import EditorCore
import EditorKit
import Foundation

/// Exports the open project on another Mac: what is made by code is rendered
/// here, the project goes there with it, the originals stay there, and the
/// finished file comes back.
enum MacExporter {
    /// Exports going on, by Mac and project: a second one would change the first's files.
    private static let busy = Busy()

    static func run(_ source: Project, package: URL, revision: Int, preset: ExportPreset, to target: URL, replace: Bool, draft: Bool, on link: MacLink, media: MediaContext,
                    progress: @escaping @Sendable (Double, String) async throws -> Void) async throws -> ExportEngine.Report {
        let t0 = Date(), key = "\(link.name)/\(source.id.raw)"
        guard ProjectFolder.safe(source.id.raw) else { throw EditorError.invalid("this project's id cannot name a folder; save a copy of it with project.duplicate") }
        guard await busy.begin(key) else { throw EditorError(.conflict, "\(link.name) is exporting this project already") }
        do {
            let r = try await go(source, package: package, revision: revision, preset: preset, to: target, replace: replace, draft: draft, on: link, media: media, since: t0, progress: progress)
            await busy.end(key)
            return r
        } catch {
            await busy.end(key)
            throw error
        }
    }

    private static func go(_ source: Project, package: URL, revision: Int, preset: ExportPreset, to target: URL, replace: Bool, draft: Bool, on link: MacLink, media: MediaContext, since t0: Date,
                           progress: @escaping @Sendable (Double, String) async throws -> Void) async throws -> ExportEngine.Report {
        guard source.duration.ticks > 0 else { throw EditorError.invalid("the timeline is empty") }
        try await progress(0, "asking \(link.name)")
        let there = try await link.hello(project: source.id)
        // The other versions of the film are not exported and may name anything.
        var p = source
        (p.versions, p.version) = ([], nil)

        // Which originals are there, which are sent, which are nowhere.
        let used = p.mediaOnTimeline.filter { Previews.fits($0) }
        var ask = MacRequest(.find)
        (ask.media, ask.folders) = (used, link.mac.footage)
        let found = used.isEmpty ? [:] : try await link.ask(ask, as: [String: String].self)
        var own: [EntityID: URL] = [:], previews: [URL] = [], lost: [MediaAsset] = []
        for a in used {
            guard let i = p.media.firstIndex(where: { $0.id == a.id }) else { continue }
            if let path = found[a.id.raw] { p.media[i].path = path }
            else if let here = a.original(package: package) {
                own[a.id] = URL(fileURLWithPath: here)
                p.media[i].path = "\(ProjectFolder.marker)/\(a.id.raw).\((here as NSString).pathExtension)"
            } else if draft, let small = Previews.made(a, package: package) { previews.append(small) } else { lost.append(a) }
        }
        guard lost.isEmpty else { throw ExportTools.notHere(lost, "on \(link.name) or on this Mac") }

        // Everything made by code is made here, where its programs are.
        for a in p.mediaOnTimeline where a.isHyperFrames {
            try media.editor.checkMayRun(a, package: package)
            _ = try await media.hyperframes.render(try HyperFramesHost.composition(a, package: package), project: p.id) { done, total, _ in
                try await progress(0.02, "HyperFrames \(a.name): slice \(done) of \(total) rendered")
            }
        }
        try await media.layers.finish(p, package: package) { done, total, name in
            try await progress(0.02 + 0.13 * Double(done) / Double(max(1, total)), "layer \(name): piece \(done) of \(total) rendered")
        }

        let stage = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-send-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stage) }
        try await ProjectFolder.pack(p, package: package, own: own, previews: previews, into: stage, media: media)
        let folder = "\(there.work)/\(p.id.raw)"
        try await progress(0.15, "sending the project to \(link.name)" + (own.isEmpty ? "" : " with \(own.count) media file\(own.count == 1 ? "" : "s") it does not have"))
        try await link.send(stage, to: "\(folder)/sent")

        var r = MacRequest(.export)
        (r.path, r.preset, r.draft) = (folder, preset, draft)
        var environment = ["BOMBILLA_HOME": "\(folder)/sent/home", "BOMBILLA_CACHES": "\(folder)/caches"]
        if p.mediaOnTimeline.contains(where: \.isHyperFrames) { environment["BOMBILLA_HF_VERSION"] = await media.hyperframes.hfVersion() }
        let made = try await link.ask(r, as: MacExport.self, environment: environment) { try await progress(0.2 + 0.7 * $0, "\(link.name): \($1)") }
        try await progress(0.9, "fetching the file from \(link.name)")
        let placed = try await ExportTools.place(at: target, replace: replace) { try await link.fetch(file: made.file, to: $0) }
        var report = made.report
        (report.path, report.projectRevision, report.totalSeconds, report.on) = (target.path, revision, Date().timeIntervalSince(t0), link.name)
        report.mark = placed.mark
        return report
    }

    private actor Busy {
        private var on: Set<String> = []
        func begin(_ k: String) -> Bool { on.insert(k).inserted }
        func end(_ k: String) { on.remove(k) }
    }
}
