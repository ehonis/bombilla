import EditorCore
import EditorKit
import Foundation

/// Tools for footage on cards and other Macs: seeing what is there, making
/// previews, copying what the film uses, and the Macs that export.
public enum FootageTools {
    private static let on = Parameter("on", .string, "Another Mac (mac.set) whose card or folder this is; default this one")

    private static func place(_ s: String) -> URL { URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL }
    private static func short(_ e: Error) -> String { (e as? EditorError)?.message ?? error(e) }
    private static func error(_ e: Error) -> String { e.localizedDescription }
    private static func megabytes(_ bytes: Int) -> JSONValue { .number((Double(bytes) / 1e5).rounded() / 10) }

    /// A file as the lists show it.
    static func row(_ f: Footage.File, in p: Project?) -> JSONValue {
        var o: [String: JSONValue] = ["path": .string(f.path), "name": .string(f.name), "kind": .string(f.kind.rawValue), "megabytes": megabytes(f.bytes),
                                      "bytes": .number(Double(f.bytes)), "fingerprint": .string(f.fingerprint), "hasAudio": .bool(f.info?.audio != nil),
                                      "recorded": .string(ISO8601DateFormatter().string(from: f.recorded))]
        if let i = f.info {
            if f.kind != .picture { o["seconds"] = .number((i.duration.seconds * 100).rounded() / 100) }
            if let v = i.video {
                (o["width"], o["height"]) = (.number(Double(v.width)), .number(Double(v.height)))
                if f.kind == .video { (o["frameRate"], o["codec"]) = (.number(v.frameRate), .string(v.codec)) }
                if let b = v.bitDepth { o["bitDepth"] = .number(Double(b)) }
                if let t = v.transfer { o["transfer"] = .string(t) }
                if let t = v.transfer, t.contains("HLG") || t.contains("2084") { o["hdr"] = .bool(true) }
            }
        }
        if let why = f.problem { o["problem"] = .string(why) }
        if let a = p?.media.first(where: { $0.fingerprint == f.fingerprint && ($0.path as NSString).lastPathComponent == f.name || $0.path == f.path }) { o["media"] = .string(a.id.raw) }
        return .object(o)
    }

    /// Where a file of the project can be read from now.
    static func state(_ a: MediaAsset, package: URL) -> String {
        if a.original(package: package) != nil { return "here" }
        return Previews.made(a, package: package) == nil ? "missing" : "preview only"
    }

    /// `changed` tells the player that other files are read now.
    public static func make(_ media: MediaContext, jobs: JobCenter, changed: @escaping @Sendable () async -> Void) -> [Tool] {
        let editor = media.editor

        @Sendable func previews(_ assets: [MediaAsset], _ session: EditorSession, _ ctx: JobCenter.Context) async throws -> [String: String] {
            let failed = await PreviewMaker.makeAll(assets, in: Previews.folder(session.url), settings: editor.settings.current.footage) {
                try ctx.checkCancelled()
                await ctx.progress($0, $1)
            }
            try ctx.checkCancelled()
            await changed()
            return Dictionary(uniqueKeysWithValues: failed.map { ($0.key.raw, $0.value) })
        }

        return [
            Tool("footage.cards", .read, "Cards, cameras and disks that are connected, the ones a camera wrote first.", [on]) { _, args in
                let cards: [Footage.Card] = if let name = try args.string("on") { try await MacLink(name, settings: editor.settings.current).ask(MacRequest(.cards), as: [Footage.Card].self) } else { Footage.cards() }
                return .object(["cards": try JSONValue(encoding: cards)])
            },
            Tool("footage.list", .read, "Every clip, sound and picture on a card or in a folder and the folders in it, in the order recorded: length, size as it is seen (a vertical clip is taller than wide), format, and its media id when it is in the project already. Reads only; nothing is copied. Look at one with frame.captureSource after footage.import.", [
                Parameter("path", .string, "The card or folder", required: true), on,
            ]) { _, args in
                let path = try args.requiredString("path"), list: Footage.Listing
                if let name = try args.string("on") {
                    var r = MacRequest(.list)
                    r.path = path
                    list = try await MacLink(name, settings: editor.settings.current).ask(r, as: Footage.Listing.self)
                } else { list = try await Footage.list(path) }
                let p = await editor.session?.project, seconds = list.files.filter { $0.kind == .video }.compactMap { $0.info?.duration.seconds }.reduce(0, +)
                return .object(["folder": .string(list.folder), "files": .array(list.files.map { row($0, in: p) }), "otherFiles": try JSONValue(encoding: list.others),
                                "videoMinutes": .number((seconds / 6).rounded() / 10), "megabytes": megabytes(list.files.map(\.bytes).reduce(0, +))])
            },
            Tool("footage.import", .manage, "Add footage to the media pool from where it is and make a small preview of each file inside the project, as a job. With previews the card can be taken out: editing goes on with them, and export asks for the originals. From another Mac (on) the originals stay there and only the previews come over.", [
                Parameter("paths", .array(.string), "Files, or folders for all in them", required: true), on,
                Parameter("previews", .boolean, "Make previews; default true. From another Mac always"),
            ]) { _, args in
                let session = try await editor.requireSession()
                let paths = try args.strings("paths") ?? []
                guard !paths.isEmpty else { throw EditorError.invalid("paths must not be empty", parameter: "paths") }
                let link = try args.string("on").map { try MacLink($0, settings: editor.settings.current) }
                let wanted = try args.bool("previews") ?? true
                let id = await jobs.start("footage.import") { ctx in
                    let say: @Sendable (Double, String) async throws -> Void = { try ctx.checkCancelled(); await ctx.progress($0, $1) }
                    var assets: [MediaAsset] = [], failed: [String: String] = [:]
                    if let link {
                        var r = MacRequest(.previews)
                        (r.paths, r.footage) = (paths, editor.settings.current.footage)
                        let got = try await link.ask(r, as: MacPreviews.self) { try await say(0.9 * $0, "\(link.name): \($1)") }
                        (assets, failed) = (got.assets, got.failed)
                        if !assets.isEmpty {
                            try await say(0.9, "fetching the previews")
                            try FileManager.default.createDirectory(at: Previews.folder(session.url), withIntermediateDirectories: true)
                            try await link.fetch(folder: got.folder, to: Previews.folder(session.url))
                        }
                    } else {
                        (assets, failed) = await Footage.assets(try Footage.expand(paths))
                        try ctx.checkCancelled()
                    }
                    let pool = await session.project.media
                    let known = assets.compactMap { a in pool.first { $0.path == a.path } }
                    assets.removeAll { a in pool.contains { $0.path == a.path } }
                    if !assets.isEmpty {
                        let new = assets
                        _ = try await EditContext.recording { try await session.apply([AddMedia(assets: new)]) }
                    }
                    var bad: [String: String] = [:]
                    if link == nil, wanted { bad = try await previews(assets + known, session, ctx) } else { await changed() }
                    return .object(["added": .array(assets.map { a in
                        var o: [String: JSONValue] = ["id": .string(a.id.raw), "name": .string(a.name), "path": .string(a.path), "seconds": .number(a.isImage ? 0 : a.info.duration.seconds)]
                        if let v = a.info.video { (o["width"], o["height"]) = (.number(Double(v.width)), .number(Double(v.height))) }
                        return .object(o)
                    }), "alreadyInPool": try JSONValue(encoding: known.map(\.id)), "failed": try JSONValue(encoding: failed), "withoutPreview": try JSONValue(encoding: bad)])
                }
                return .object(["jobId": .string(id)])
            },
            Tool("footage.makePreviews", .manage, "Make the small previews of media that has none, as a job, while the originals are here.", [
                Parameter("ids", .array(.id), "Only these; default everything in the pool"),
                Parameter("again", .boolean, "Make them again, for example after changing footage.previewSize in the settings"),
            ]) { _, args in
                let session = try await editor.requireSession(), p = await session.project, again = try args.bool("again") ?? false
                let only = try args.strings("ids").map { try $0.map { try p.asset(EntityID($0)) } } ?? p.media
                let todo = only.filter { Previews.fits($0) && $0.original(package: session.url) != nil && (again || Previews.made($0, package: session.url) == nil) }
                let id = await jobs.start("footage.previews") { ctx in
                    if again { for a in todo { try? FileManager.default.removeItem(at: Previews.url(a, package: session.url)) } }
                    return .object(["made": .number(Double(todo.count)), "withoutPreview": try JSONValue(encoding: try await previews(todo, session, ctx))])
                }
                return .object(["jobId": .string(id), "files": .number(Double(todo.count))])
            },
            Tool("footage.status", .read, "Where the project's footage is: for each file whether the original is on this Mac, only its preview, or neither, and whether the film uses it.") { _, _ in
                let session = try await editor.requireSession(), p = await session.project, used = p.mediaInUse
                let files = p.media.filter(Previews.fits)
                var count: [String: Double] = ["here": 0, "preview only": 0, "missing": 0]
                let rows: [JSONValue] = files.map { a in
                    let s = state(a, package: session.url)
                    count[s, default: 0] += 1
                    return .object(["id": .string(a.id.raw), "name": .string(a.name), "path": .string(a.path), "original": .string(s),
                                    "preview": .bool(Previews.made(a, package: session.url) != nil), "used": .bool(used.contains(a.id))])
                }
                return .object(["files": .array(rows), "originals": try JSONValue(encoding: count)])
            },
            Tool("footage.copy", .manage, "Copy originals the film uses (on the timeline of any version, or attached to a card) off a card into a folder, as a job. Each copy is read back and compared, and the project then uses it; the card is not changed. Files already on the folder's own disk are left where they are unless named in ids. One undo points the project back at the card.", [
                Parameter("folder", .string, "Where to; made when it does not exist", required: true),
                Parameter("ids", .array(.id), "These media instead of what is used"),
                Parameter("dryRun", .boolean, "Only say what would be copied"),
            ]) { _, args in
                let session = try await editor.requireSession(), p = await session.project, folder = place(try args.requiredString("folder"))
                let named = try args.strings("ids").map { try $0.map { try p.asset(EntityID($0)) } }
                var (list, bytes, elsewhere) = ([(MediaAsset, URL)](), 0, [MediaAsset]())
                let used = p.mediaInUse, disk = Footage.volume(folder)
                for a in named ?? p.media.filter({ used.contains($0.id) }) where Previews.fits(a) {
                    guard let from = a.original(package: session.url).map({ URL(fileURLWithPath: $0) }) else { elsewhere.append(a); continue }
                    if named == nil, Footage.volume(from) == disk || from.path.hasPrefix(session.url.path + "/") { continue }
                    list.append((a, from))
                    bytes += try from.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                }
                var o: [String: JSONValue] = ["files": .array(list.map { .string($0.0.name) }), "megabytes": megabytes(bytes), "folder": .string(folder.path)]
                if !elsewhere.isEmpty { o["notHere"] = .array(elsewhere.map { .string($0.name) }) }
                if try args.bool("dryRun") ?? false || list.isEmpty { return .object(o) }
                if let free = Footage.free(folder), free < bytes + 500_000_000 {
                    throw EditorError(.io, "\(folder.path) has \(free / 1_000_000_000) GB free and the footage is \((bytes + 999_999_999) / 1_000_000_000) GB")
                }
                let todo = list, total = Double(max(1, bytes))
                o["jobId"] = .string(await jobs.start("footage.copy") { ctx in
                    var done = 0, moves: [SetMediaPath] = []
                    for (a, from) in todo {
                        let before = done
                        let meter = Meter()
                        let to = try await Footage.copy(from, into: folder) { n in
                            try ctx.checkCancelled()
                            await ctx.progress(Double(before + (await meter.add(n))) / total, "copying \(a.name)")
                        }
                        done += try from.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        let print = try Editor.fingerprint(to)
                        // Its preview is known by name and date: the copy's may differ on another kind of disk.
                        if let small = Previews.made(a, package: session.url) {
                            var b = a
                            (b.path, b.fingerprint) = (to.path, print)
                            let own = Previews.url(b, package: session.url)
                            if !FileManager.default.fileExists(atPath: own.path) { try? FileManager.default.copyItem(at: small, to: own) }
                        }
                        moves.append(SetMediaPath(id: a.id, path: to.path, name: a.name, fingerprint: print, info: a.info))
                    }
                    let all = moves
                    let r = try await EditContext.recording { try await session.apply(all) }
                    return .object(["copied": .number(Double(all.count)), "megabytes": megabytes(done), "folder": .string(folder.path), "revision": .number(Double(r.revision))])
                })
                return .object(o)
            },
            Tool("footage.find", .write, "Find media whose original is not where the project says, by name and size, in folders or on a card, and point the project at it.", [
                Parameter("folders", .array(.string), "Where to look, with the folders in them; default the connected cards and disks"),
            ] + ToolCatalog.writeOptions) { _, args in
                let session = try await editor.requireSession(), p = await session.project
                let gone = p.media.filter { Previews.fits($0) && $0.original(package: session.url) == nil }
                let found = Footage.find(gone, in: try args.strings("folders") ?? Footage.cards().map(\.path))
                var moves: [SetMediaPath] = []
                for a in gone {
                    guard let path = found[a.id] else { continue }
                    let print = try Editor.fingerprint(URL(fileURLWithPath: path))
                    if print != a.fingerprint, let small = Previews.made(a, package: session.url) {
                        var b = a
                        (b.path, b.fingerprint) = (path, print)
                        try? FileManager.default.copyItem(at: small, to: Previews.url(b, package: session.url))
                    }
                    moves.append(SetMediaPath(id: a.id, path: path, name: a.name, fingerprint: print, info: a.info))
                }
                var o: [String: JSONValue] = ["found": .array(moves.map { .object(["id": .string($0.id.raw), "path": .string($0.path)]) }),
                                              "stillMissing": .array(gone.filter { found[$0.id] == nil }.map { .object(["id": .string($0.id.raw), "name": .string($0.name), "path": .string($0.path)]) })]
                if !moves.isEmpty {
                    let r = try await session.apply(moves, ifRevision: try args.int("ifRevision"), dryRun: try args.bool("dryRun") ?? false)
                    o["revision"] = .number(Double(r.revision))
                }
                return .object(o)
            },
        ] + macTools(editor)
    }

    private actor Meter {
        private var n = 0
        func add(_ k: Int) -> Int { n += k; return n }
    }

    private static func macTools(_ editor: Editor) -> [Tool] {
        let name = Parameter("name", .string, "Name of the Mac", required: true)
        return [
            Tool("mac.set", .manage, "Set up another Mac with Bombilla on it, to read its footage (on in the footage tools) and to export there (export.start with on). It is reached with ssh, which must work without a password; nothing is installed or opened by this.", [
                name,
                Parameter("ssh", .string, "A name from ~/.ssh/config or user@host", required: true),
                Parameter("tool", .string, "Bombilla's command line there; default the installed app's, \(UserSettings.OtherMac.installedTool)"),
                Parameter("footage", .array(.string), "Folders there to look in for originals by name and size, when a project names them by another path"),
            ]) { _, args in
                let m = UserSettings.OtherMac(ssh: try args.requiredString("ssh"), tool: try args.string("tool") ?? UserSettings.OtherMac.installedTool, footage: try args.strings("footage") ?? [])
                let name = try args.requiredString("name").trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { throw EditorError.invalid("name must not be empty", parameter: "name") }
                try MacLink.check(m)
                try editor.settings.update { $0.macs[name] = m }
                return .object(["name": .string(name), "mac": try JSONValue(encoding: m)])
            },
            Tool("mac.list", .read, "The other Macs that were set up.") { _, _ in .object(["macs": try JSONValue(encoding: editor.settings.current.macs)]) },
            Tool("mac.check", .read, "Ask another Mac whether it answers: its Bombilla, and the free space there.", [name]) { _, args in
                let h = try await MacLink(try args.requiredString("name"), settings: editor.settings.current).hello()
                return .object(["ok": .bool(true), "version": .string(h.app), "freeGB": .number(Double(h.free / 1_000_000_000))])
            },
            Tool("mac.clear", .manage, "Delete what exports keep on another Mac (rendered segments, previews it made). Originals are not touched; the next export takes longer.", [name]) { _, args in
                _ = try await MacLink(try args.requiredString("name"), settings: editor.settings.current).ask(MacRequest(.clear), as: JSONValue.self)
                return .object(["cleared": .bool(true)])
            },
            Tool("mac.remove", .manage, "Forget another Mac. Nothing there changes.", [name]) { _, args in
                let n = try args.requiredString("name")
                try editor.settings.update { guard $0.macs.removeValue(forKey: n) != nil else { throw EditorError(.notFound, "no Mac named \(n)") } }
                return .object(["removed": .string(n)])
            },
        ]
    }
}
