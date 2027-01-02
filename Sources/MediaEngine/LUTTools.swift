import EditorCore
import EditorKit
import Foundation

/// Bringing `.cube` tables into a project: for a look, or to say how a
/// camera's flat (log) colors are read. The table is copied into the project
/// and checked before anything changes.
public enum LUTTools {
    static func bring(_ path: String, into session: EditorSession) throws -> LUTFile {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else {
            throw EditorError(.notFound, "no file at \(url.path)")
        }
        guard size < 64 << 20 else { throw EditorError.invalid("\(url.lastPathComponent) is too large for a .cube file", parameter: "path") }
        let data = try Data(contentsOf: url)
        _ = try ColorCube(data)
        return LUTFile(name: url.deletingPathExtension().lastPathComponent, file: try ProjectFiles(package: session.url).store(data, as: "lut.cube"))
    }

    public static func make() -> [Tool] {
        [
            Tool("look.setLUT", .write, "Give a look a LUT from a .cube file (1D or 3D), or take it away. It is copied into the project and runs after the look's sliders and before its curves; look.update lutAmount sets how much of it shows. For a camera's log-to-normal LUT use media.setInput instead.", [
                Parameter("look", .id, "Look id", required: true),
                Parameter("path", .string, "The .cube file; omit to remove the look's LUT"),
            ] + ToolCatalog.writeOptions) { editor, args in
                let session = try await editor.requireSession()
                let id = EntityID(try args.requiredString("look"))
                guard await session.project.looks.contains(where: { $0.id == id }) else { throw EditorError.notFound("look", id) }
                let lut = try args.string("path").map { try bring($0, into: session) }
                let r = try await session.apply([PutLookLUT(look: id, lut: lut)], ifRevision: try args.int("ifRevision"), dryRun: try args.bool("dryRun") ?? false)
                return .object(["look": .string(id.raw), "lut": lut.map { .string($0.name) } ?? .null, "revision": .number(Double(r.revision))])
            },
            Tool("media.setInput", .write, "Say how the colors of flat (log) footage are read, before any look: every clip of the file changes, and no cut is made again. dlogm is DJI's D-Log M by an approximate curve (DJI publishes none, and it is not checked against real footage); for the exact picture give the maker's own .cube with lut.", [
                Parameter("media", .array(.id), "Media asset ids", required: true),
                Parameter("input", .oneOf(["normal", "dlogm", "lut"]), "normal: as the file says; dlogm: DJI D-Log M; lut: through a .cube file", required: true),
                Parameter("path", .string, "The .cube file, for lut"),
            ] + ToolCatalog.writeOptions) { editor, args in
                let session = try await editor.requireSession()
                let ids = (try args.strings("media") ?? []).map { EntityID($0) }
                guard !ids.isEmpty else { throw EditorError.invalid("give at least one media id", parameter: "media") }
                let kind = try args.requiredString("input"), path = try args.string("path")
                guard kind == "lut" || path == nil else { throw EditorError.invalid("path goes with input \"lut\"", parameter: "path") }
                let input: InputColor?
                switch kind {
                case "normal": input = nil
                case "dlogm": input = InputColor(kind: .dlogm)
                case "lut":
                    guard let path else { throw EditorError.invalid("input \"lut\" needs path, a .cube file", parameter: "path") }
                    let p = await session.project
                    for id in ids { _ = try p.asset(id) }
                    input = InputColor(kind: .lut, lut: try bring(path, into: session))
                default: throw EditorError.invalid("input is normal, dlogm or lut", parameter: "input")
                }
                let r = try await session.apply([PutInputColor(media: ids, input: input)], ifRevision: try args.int("ifRevision"), dryRun: try args.bool("dryRun") ?? false)
                return .object(["media": .array(ids.map { .string($0.raw) }), "input": .string(input?.lut?.name ?? kind), "revision": .number(Double(r.revision))])
            },
        ]
    }
}
