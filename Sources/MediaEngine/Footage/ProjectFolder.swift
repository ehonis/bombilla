import EditorCore
import EditorKit
import Foundation

/// A project packed for one export on another Mac:
///
///     <project id>/
///       sent/project.bombilla   the project as it is now, and what it keeps
///       sent/media/             files that Mac does not have, such as music
///       sent/home/              settings and effects of the sender
///       sent/layers/            layers made by code, rendered by the sender,
///       sent/hyperframes/       so nothing has to be installed or run there
///       sent/times.json         when files were changed, exactly
///       caches/                 made there and kept: export segments, mattes
///
/// Only what changed since the last export travels again.
enum ProjectFolder {
    static let project = "sent/project.bombilla"

    static func safe(_ id: String) -> Bool { !id.isEmpty && !id.hasPrefix(".") && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) } }

    /// Fills `stage` with links to everything that is sent.
    static func pack(_ p: Project, package: URL, own: [EntityID: URL], previews: [URL], into stage: URL, media: MediaContext) async throws {
        let fm = FileManager.default, sent = stage
        func link(_ to: URL, _ from: URL) throws {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: to, withDestinationURL: from.resolvingSymlinksInPath())
        }
        for f in ["media", "home", "layers", "hyperframes"] { try fm.createDirectory(at: sent.appendingPathComponent(f), withIntermediateDirectories: true) }
        let copy = sent.appendingPathComponent("project.bombilla")
        let session = try EditorSession.create(at: copy, project: p)
        try await session.close()
        try? fm.removeItem(at: copy.appendingPathComponent(".lock"))
        for item in try fm.contentsOfDirectory(at: package, includingPropertiesForKeys: nil)
        where !["project.json", "journal.jsonl", ".lock", "previews", "audio"].contains(item.lastPathComponent) {
            try link(copy.appendingPathComponent(item.lastPathComponent), item)
        }
        for u in previews { try link(Previews.folder(copy).appendingPathComponent(u.lastPathComponent), u) }
        for (id, u) in own { try link(sent.appendingPathComponent("media/\(id.raw).\(u.pathExtension)"), u) }

        var s = media.editor.settings.current
        (s.mcp.token, s.recentProjects, s.macs) = ("", [], [:])
        try JSONEncoder().encode(s).write(to: sent.appendingPathComponent("home/settings.json"))
        let effects = media.editor.settings.directory.appendingPathComponent("effects")
        if fm.fileExists(atPath: effects.path) { try link(sent.appendingPathComponent("home/effects"), effects) }

        let used = Set(p.tracks.flatMap { $0.clips.map(\.asset) })
        for a in p.media where used.contains(a.id) {
            if a.isHyperFrames {
                let c = try HyperFramesHost.composition(a, package: package)
                for u in try await media.hyperframes.slices(c, project: p.id).compactMap(\.current) { try link(sent.appendingPathComponent("hyperframes/\(p.id.raw)/\(a.id.raw)/\(u.lastPathComponent)"), u) }
            } else if a.layer != nil {
                for q in await media.layers.pieces(a, in: p, package: package) where !q.hash.hasPrefix("baked-") {
                    if let u = q.current { try link(sent.appendingPathComponent("layers/\(p.id.raw)/\(a.id.raw)/\(u.lastPathComponent)"), u) }
                }
            }
        }
        // rsync keeps whole seconds; some files are known by their exact time.
        let times = changed(p, package: package)
        try JSONEncoder().encode(times).write(to: sent.appendingPathComponent("times.json"))
    }

    private static func changed(_ p: Project, package: URL) -> [String: Double] {
        var times: [String: Double] = [:]
        for f in p.media.filter(\.isHyperFrames).map(\.path) {
            let root = package.appendingPathComponent(f).resolvingSymlinksInPath()
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for case let u as URL in e {
                let path = u.resolvingSymlinksInPath().path
                if path.hasPrefix(root.path + "/"), let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    times["project.bombilla/\(f)/\(path.dropFirst(root.path.count + 1))"] = d.timeIntervalSince1970
                }
            }
        }
        return times
    }

    /// Makes what arrived ready to open.
    static func arrive(_ folder: URL) throws {
        let fm = FileManager.default, sent = folder.appendingPathComponent("sent"), caches = folder.appendingPathComponent("caches")
        let times = try JSONDecoder().decode([String: Double].self, from: Data(contentsOf: sent.appendingPathComponent("times.json")))
        for (path, t) in times where !path.split(separator: "/").contains("..") {
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: t)], ofItemAtPath: sent.appendingPathComponent(path).path)
        }
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        for name in ["layers", "hyperframes"] {
            let link = caches.appendingPathComponent(name)
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == nil {
                try? fm.removeItem(at: link)
                try fm.createSymbolicLink(at: link, withDestinationURL: sent.appendingPathComponent(name))
            }
        }
        // Media that was sent along: where it is on this Mac.
        let file = sent.appendingPathComponent("project.bombilla/project.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        try text.replacingOccurrences(of: marker, with: JSONText.inside(sent.appendingPathComponent("media").path)).write(to: file, atomically: true, encoding: .utf8)
    }

    /// Stands for the folder of sent media until it has arrived.
    static let marker = "BOMBILLA-SENT-MEDIA"

    private enum JSONText {
        /// A path as it is written inside a JSON string.
        static func inside(_ s: String) -> String {
            let e = JSONEncoder()
            e.outputFormatting = .withoutEscapingSlashes
            return String(String(decoding: (try? e.encode(s)) ?? Data("\"\"".utf8), as: UTF8.self).dropFirst().dropLast())
        }
    }
}
