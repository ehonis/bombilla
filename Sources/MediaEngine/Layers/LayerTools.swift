import CoreGraphics
import EditorCore
import EditorKit
import Foundation

/// Making and changing layers: what the tools and the source editor in the
/// app both go through.
public enum LayerEdit {
    /// What a layer is to become. Nil leaves a part as it is.
    public struct Change: Sendable {
        public var name: String?
        /// Path in the layer to new content; nil removes the file.
        public var files: [String: Data?] = [:]
        /// Replaces every file with those of this folder.
        public var folder: URL?
        public var entry: String?
        public var command: [String]?
        public var params: [LayerParam]?
        public var values: [String: ParamValue] = [:]
        public var output: CodeLayer.Output?
        public var width: Int?
        public var height: Int?
        public var fps: Int?
        public var duration: Time?
        /// A finished file the layer shows as long as nothing in it changes.
        public var finished: URL?

        public init() {}
    }

    /// The layer after a change, its files kept in the project. `from` nil
    /// makes a new one.
    static func asset(_ change: Change, engine: CodeLayer.Engine, id: EntityID, from old: MediaAsset?, in p: Project, package: URL,
                      prober: any MediaProber) async throws -> MediaAsset {
        let store = ProjectFiles(package: package)
        var done: MediaInfo?, stored: String?
        if let f = change.finished {
            done = try await prober.probe(f)
            stored = try store.store(file: f)
        }
        let shape: CodeLayer.Output? = done.map { i in i.video == nil ? .audio : i.duration == MediaAsset.stillDuration ? .still : .video }
        let output = change.output ?? shape ?? old?.layer?.output ?? (engine == .text || engine == .shape ? .still : .frames)
        if let shape, shape != output, !(shape == .video && output == .frames) {
            throw EditorError.invalid("the finished file is \(shape == .audio ? "a sound" : shape == .still ? "a picture" : "a video"), not \(output.rawValue)", parameter: "finished")
        }
        var layer = old?.layer ?? CodeLayer(engine: engine, output: output)
        layer.output = output
        if let f = change.folder { layer.files = try store.store(folder: f) }
        for (path, data) in change.files {
            if let data { layer.files[path] = try store.store(data, as: path) } else if layer.files.removeValue(forKey: path) == nil {
                throw EditorError(.notFound, "the layer has no file \(path); it has: \(layer.files.keys.sorted().joined(separator: ", "))")
            }
        }
        if engine == .html { layer.entry = change.entry ?? layer.entry ?? "index.html" }
        if let c = change.command { layer.command = c.isEmpty ? nil : c }
        switch engine {
        case .text: if old == nil { layer.params = CodeLayer.textParams }
        case .shape: if old == nil { layer.params = CodeLayer.shapeParams }
        case .html, .script:
            if let new = change.params {
                // A control that stays keeps what it was set to.
                layer.params = new.map { p in
                    guard let was = layer.params.first(where: { $0.name == p.name && $0.kind == p.kind }), old != nil,
                          let v = try? p.checked(was.value, files: layer.files) else { return p }
                    var p = p
                    (p.value, p.marker) = (v, was.marker)
                    return p
                }
            }
        }
        for (name, v) in change.values {
            guard let i = layer.params.firstIndex(where: { $0.name == name }) else {
                throw EditorError.invalid("the layer has no control \"\(name)\"; it has: \(layer.params.map(\.name).joined(separator: ", "))", parameter: name)
            }
            layer.params[i].value = try layer.params[i].checked(v, files: layer.files)
            layer.params[i].marker = nil
        }

        let size = done?.video ?? old?.info.video
        let w = change.width ?? size?.width ?? p.settings.width, h = change.height ?? size?.height ?? p.settings.height
        let known = size.map { $0.frameRate > 0 ? $0.frameRate : Double(p.settings.frameRate.fps) }
        var rate = change.fps.map(Double.init) ?? known ?? Double(p.settings.frameRate.fps)
        if output == .frames { rate = rate.rounded() }   // pages and pieces count whole frames a second
        guard (1...16384).contains(w), (1...16384).contains(h), w * h <= 8192 * 8192 else { throw EditorError.invalid("width and height must be 1 to 16384", parameter: "width") }
        guard rate >= 1, rate <= 240 else { throw EditorError.invalid("fps must be 1 to 240", parameter: "fps") }
        var info: MediaInfo
        if output == .still {
            info = MediaInfo(duration: MediaAsset.stillDuration, video: VideoInfo(width: w, height: h, frameRate: 0, codec: "layer"), audio: nil)
        } else {
            guard let length = change.duration ?? done?.duration ?? old?.info.duration, length.ticks > 0, length != MediaAsset.stillDuration else {
                throw EditorError.invalid("give the layer a duration in seconds", parameter: "duration")
            }
            // Whole frames, so its last frame is a whole one.
            let whole = output == .audio || change.duration == nil && done != nil ? length : Time(seconds: max(1, (length.seconds * rate).rounded()) / rate)
            info = MediaInfo(duration: whole, video: output == .audio ? nil : VideoInfo(width: w, height: h, frameRate: rate, codec: "layer"),
                             audio: done?.audio ?? old?.info.audio ?? (output == .audio ? AudioInfo(sampleRate: 48_000, channels: 2, codec: "layer") : nil))
            if output == .frames { info.audio = nil }
            if info.video != nil, let v = done?.video {
                info.video!.transfer = v.transfer
                info.video!.primaries = v.primaries
            }
        }
        var a = old ?? MediaAsset(id: id, path: "", name: "", fingerprint: "", info: info, kind: .layer)
        a.name = change.name ?? (a.name.isEmpty ? engine.rawValue : a.name)
        a.info = info
        a.layer = layer
        if let stored { a.layer!.baked = .init(file: stored, of: LayerHost.digest(a, params: p.resolvedParams(a))) }
        try a.layer!.validate()
        return a
    }

    /// Changes a layer as one step. Its new code may run when the code it
    /// replaces might: changing one line of a stranger's layer does not make
    /// the rest of it known.
    @discardableResult
    public static func write(_ change: Change, to id: EntityID, editor: Editor, ifRevision: Int? = nil, dryRun: Bool = false) async throws -> ApplyResult {
        let session = try await editor.requireSession(), p = await session.project
        let old = try LayerTools.layer(id, in: p)
        if ifRevision == nil { try await session.checkSeen() }
        let new = try await asset(change, engine: old.layer!.engine, id: id, from: old, in: p, package: session.url, prober: editor.prober)
        let known = old.layer!.codeID.map(editor.trust.allows) ?? true   // nil: it held no code
        let r = try await session.apply([PutLayer(id: id, layer: new.layer!, info: new.info, name: change.name)], ifRevision: ifRevision, dryRun: dryRun)
        if !dryRun, known, let code = new.layer!.codeID { try editor.trust.allow([code]) }
        return r
    }
}

/// Tools for layers made by code.
public enum LayerTools {
    static func layer(_ id: EntityID, in p: Project) throws -> MediaAsset {
        guard let a = p.media.first(where: { $0.id == id }), a.layer != nil else {
            let names = p.media.filter { $0.layer != nil }.map(\.id.raw)
            throw EditorError(.notFound, "no layer \(id)" + (names.isEmpty ? "; the project has none yet (layer_create)" : "; layers: \(names.joined(separator: ", "))"))
        }
        return a
    }

    private static func layer(_ editor: Editor, _ args: Args) async throws -> (session: EditorSession, project: Project, asset: MediaAsset) {
        let s = try await editor.requireSession(), p = await s.project
        return (s, p, try layer(EntityID(try args.requiredString("id")), in: p))
    }

    // MARK: arguments

    private static let contentParameters: [Parameter] = [
        Parameter("files", .object, "Source and assets by path in the layer: text, or {\"copy\": \"/path/on/disk\"} for a font, picture or library, or {\"base64\": \"...\"}. In layer.write null removes a file"),
        Parameter("folder", .string, "Take all files from this folder (copied into the project; replaces what the layer had)"),
        Parameter("entry", .string, "Page of an html layer; default index.html"),
        Parameter("command", .array(.string), "Program of a script layer and its arguments, run without a shell in a folder with the layer's files. {out} is where to write: the folder for frames (one picture per frame, in name order) or the file; {params} a JSON file of the controls; also {from} {to} {frames} {fps} {width} {height} {duration}. With {from} in it the command is asked for short stretches: frames from up to and without to"),
        Parameter("params", .array(.object), "Controls the person gets in the inspector and the code reads: {name, kind, value, label?, min?, max?, choices?}, kind text, number, color, time (seconds from the layer's start), choice, file or toggle. The page reads window.layer.params.name, var(--name) in CSS, or data-param=\"name\" on an element"),
        Parameter("values", .object, "Values of controls by name"),
        Parameter("output", .oneOf(CodeLayer.Output.allCases.map(\.rawValue)), "frames (pictures with transparency, default), video (a movie file), still, or audio"),
        Parameter("width", .integer, "Picture width; default the canvas"),
        Parameter("height", .integer, "Picture height; default the canvas"),
        Parameter("fps", .integer, "Frames per second; default the project's"),
        Parameter("duration", .seconds, "Length; not for stills"),
        Parameter("finished", .string, "A finished video, picture or sound this layer already has as its result (copied into the project). It is shown until something in the layer changes; then its code makes it again"),
    ]

    private static func change(_ args: Args) throws -> LayerEdit.Change {
        var c = LayerEdit.Change()
        func file(_ k: String) throws -> URL? { try args.string(k).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } }
        c.name = try args.string("name")
        c.folder = try file("folder")
        c.finished = try file("finished")
        for u in [c.folder, c.finished] { if let u, !FileManager.default.fileExists(atPath: u.path) { throw EditorError(.notFound, "nothing at \(u.path)") } }
        if let v = args.values["files"] {
            guard let o = v.objectValue else { throw EditorError.invalid("files is an object: path in the layer to content", parameter: "files") }
            for (path, content) in o { c.files[path] = .some(try data(content, path)) }
        }
        c.entry = try args.string("entry")
        c.command = try args.strings("command")
        if let v = args.values["params"], v != .null {
            c.params = try params(v)
        }
        if let v = args.values["values"], v != .null {
            guard let o = v.objectValue else { throw EditorError.invalid("values is an object: control name to value", parameter: "values") }
            c.values = try o.mapValues(value)
        }
        if let o = try args.string("output") {
            guard let out = CodeLayer.Output(rawValue: o) else { throw EditorError.invalid("output is frames, video, still or audio", parameter: "output") }
            c.output = out
        }
        (c.width, c.height, c.fps, c.duration) = (try args.int("width"), try args.int("height"), try args.int("fps"), try args.time("duration"))
        return c
    }

    private static func data(_ v: JSONValue, _ path: String) throws -> Data? {
        if v == .null { return nil }
        if let s = v.stringValue { return Data(s.utf8) }
        if let from = v["copy"]?.stringValue {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: (from as NSString).expandingTildeInPath)) else { throw EditorError(.notFound, "cannot read \(from) for \(path)") }
            return d
        }
        if let b = v["base64"]?.stringValue, let d = Data(base64Encoded: b, options: .ignoreUnknownCharacters) { return d }
        throw EditorError.invalid("files[\"\(path)\"] is a text, {\"copy\": path}, {\"base64\": data} or null", parameter: "files")
    }

    private static func value(_ v: JSONValue) throws -> ParamValue {
        switch v {
        case .string(let s): .text(s)
        case .number(let n): .number(n)
        case .bool(let b): .flag(b)
        default: throw EditorError.invalid("a control's value is a text, a number, or true or false", parameter: "values")
        }
    }

    /// The controls of a layer from their JSON.
    public static func params(_ v: JSONValue) throws -> [LayerParam] {
        guard let list = v.arrayValue else { throw EditorError.invalid("params is a list of controls", parameter: "params") }
        return try list.map(param)
    }

    /// A control as an agent writes it; what is left out follows from the rest.
    static func param(_ v: JSONValue) throws -> LayerParam {
        guard let name = v["name"]?.stringValue else { throw EditorError.invalid("every control needs a name", parameter: "params") }
        let known: Set = ["name", "kind", "value", "label", "min", "max", "choices"]
        if let odd = v.objectValue?.keys.first(where: { !known.contains($0) }) {
            throw EditorError.invalid("control \(name) has an unknown field \(odd); it takes \(known.sorted().joined(separator: ", "))", parameter: "params")
        }
        let given = try v["value"].flatMap { $0 == .null ? nil : try value($0) }, choices = v["choices"]?.arrayValue?.compactMap(\.stringValue)
        let kind: LayerParam.Kind
        if let k = v["kind"]?.stringValue {
            guard let known = LayerParam.Kind(rawValue: k) else {
                throw EditorError.invalid("control \(name): kind is one of \(LayerParam.Kind.allCases.map(\.rawValue).joined(separator: ", "))", parameter: "params")
            }
            kind = known
        } else {
            kind = switch given {
            case .number: .number
            case .flag: .toggle
            case .text(let s): s.hasPrefix("#") && RGBA(s) != nil ? .color : choices != nil ? .choice : .text
            case nil: choices != nil ? .choice : .text
            }
        }
        let low = v["min"]?.doubleValue, high = v["max"]?.doubleValue
        let start: ParamValue = switch kind {
        case .text, .file: .text("")
        case .number, .time: .number(min(max(0, low ?? 0), high ?? .infinity))
        case .color: .text("#FFFFFF")
        case .choice: .text(choices?.first ?? "")
        case .toggle: .flag(false)
        }
        var p = LayerParam(name, kind, given ?? start, label: v["label"]?.stringValue, min: low, max: high, choices: choices)
        if kind == .color || kind == .text { p.value = try p.checked(p.value, files: [:]) }
        return p
    }

    /// Puts a new layer on the timeline: on the track given, else on the top
    /// overlay track (or an audio track) when it is free there, else on a new one.
    static func placing(_ a: MediaAsset, at start: Time, for length: Time?, track: EntityID?, in p: Project) -> [any EditorCommand] {
        let duration = length ?? (a.isImage ? Time(seconds: MediaAsset.stillDefaultSeconds) : a.info.duration)
        let kind: TrackKind = a.info.video == nil ? .audio : .overlay
        let range = TimeRange(start: start, duration: duration)
        var commands: [any EditorCommand] = []
        var on = track
        if on == nil {
            let fits = p.tracks.filter { $0.kind == kind && !$0.locked && !$0.hidden && $0.overlapping(range).isEmpty }
            on = kind == .audio ? fits.first?.id : fits.last.flatMap { $0.id == p.tracks.last(where: { $0.kind == .overlay })?.id ? $0.id : nil }
        }
        if on == nil {
            on = .random("track")
            commands.append(AddTrack(kind: kind, name: kind == .audio ? "Sound" : "Graphics", id: on))
        }
        return commands + [AddClip(track: on!, asset: a.id, start: start, sourceDuration: duration, id: .random("clip"))]
    }

    // MARK: results

    static func stateJSON(_ s: LayerHost.State) -> JSONValue {
        switch s {
        case .ready: .object(["state": .string("ready")])
        case .rendering(let f): .object(["state": .string("rendering"), "done": .number((f * 100).rounded() / 100)])
        case .failed(let why): .object(["state": .string("failed"), "error": .string(why)])
        case .notAllowed: .object(["state": .string("notAllowed"), "error": .string("this code came with the project; only the person can allow it, in the app or with `bombilla allow <project>`")])
        }
    }

    static func json(_ a: MediaAsset, in p: Project, state: LayerHost.State?) throws -> [String: JSONValue] {
        let l = a.layer!, resolved = p.resolvedParams(a)
        var o: [String: JSONValue] = [
            "id": .string(a.id.raw), "name": .string(a.name), "engine": .string(l.engine.rawValue), "output": .string(l.output.rawValue),
            "params": .array(try zip(l.params, resolved).map { own, now in
                guard case .object(var v) = try JSONValue(encoding: own) else { return .null }
                if own.marker != nil { v["now"] = try JSONValue(encoding: now.value) }
                return .object(v)
            }),
            "clips": .array(p.tracks.flatMap(\.clips).filter { $0.asset == a.id }.map { .object(["id": .string($0.id.raw), "start": .number($0.start.seconds), "end": .number($0.end.seconds)]) }),
        ]
        if let v = a.info.video { o["width"] = .number(Double(v.width)); o["height"] = .number(Double(v.height)); if v.frameRate > 0 { o["fps"] = .number(v.frameRate) } }
        if l.output != .still { o["duration"] = .number(a.info.duration.seconds) }
        if !l.files.isEmpty { o["files"] = .array(l.files.keys.sorted().map { .string($0) }) }
        if let e = l.entry { o["entry"] = .string(e) }
        if let c = l.command { o["command"] = .array(c.map { .string($0) }) }
        if let b = l.baked { o["finished"] = .string(b.of == LayerHost.digest(a, params: resolved) ? "shown" : "out of date") }
        if let state { o["render"] = stateJSON(state) }
        return o
    }

    // MARK: tools

    public static func make(_ media: MediaContext, jobs: JobCenter) -> [Tool] {
        let host = media.layers
        var tools: [Tool] = []
        tools.append(Tool("layer.create", .write, """
            Make a layer from code: text and shape are drawn by the editor (set them with values), html is a web page drawn frame by frame with transparency, script is any program that writes pictures, a movie, a still or a sound. The source, assets, command and controls are kept in the project, so it can always be changed and rendered again. With start it is also placed on the timeline.
            A page's clock stands still and moves frame by frame: CSS and web animations, requestAnimationFrame, timers and GSAP timelines in window.__timelines work, or define window.render(seconds). It has no network: put libraries and fonts in files.
            """, [
            Parameter("engine", .oneOf(CodeLayer.Engine.allCases.map(\.rawValue)), "text, shape, html or script", required: true),
            Parameter("name", .string, "Name"),
        ] + contentParameters + [
            Parameter("start", .seconds, "Place it on the timeline at this time"),
            Parameter("length", .seconds, "How long the placed clip is; default all of it, 5 s for a still"),
            Parameter("track", .id, "Track to place it on; default a free one"),
            Parameter("id", .id, "Id for the layer; one is made if omitted"),
        ] + ToolCatalog.writeOptions) { editor, args in
            let session = try await editor.requireSession(), p = await session.project
            let id = try args.string("id").map { EntityID($0) } ?? .random("layer")
            guard !p.containsID(id) else { throw EditorError(.conflict, "id \(id) is in use") }
            guard let engine = CodeLayer.Engine(rawValue: try args.requiredString("engine")) else {
                throw EditorError.invalid("engine is text, shape, html or script", parameter: "engine")
            }
            let ifRevision = try args.int("ifRevision"), dryRun = try args.bool("dryRun") ?? false
            if ifRevision == nil { try await session.checkSeen() }
            var c = try change(args)
            if engine == .text, c.name == nil { c.name = c.values["text"]?.string.map { String($0.prefix(40)) } }
            let a = try await LayerEdit.asset(c, engine: engine, id: id, from: nil, in: p, package: session.url, prober: editor.prober)
            var commands: [any EditorCommand] = [AddMedia(assets: [a])]
            if let start = try args.time("start") {
                commands += placing(a, at: start.snapped(to: p.settings.frameRate), for: try args.time("length"), track: try args.string("track").map { EntityID($0) }, in: p)
            }
            let r = try await session.apply(commands, ifRevision: ifRevision, dryRun: dryRun)
            if !dryRun, let code = a.layer!.codeID { try editor.trust.allow([code]) }
            var o: [String: JSONValue] = ["revision": .number(Double(r.revision)), "layer": .object(try json(a, in: dryRun ? p : await session.project, state: nil))]
            if dryRun { o["dryRun"] = .bool(true) }
            return .object(o)
        })
        tools.append(Tool("layer.write", .write, "Change a layer's code, files, command, controls, size or length, as one undoable step. What is left out stays. Controls that keep their name and kind keep their values. Only this layer renders again.", [
            Parameter("id", .id, "Layer id", required: true),
            Parameter("name", .string, "New name"),
        ] + contentParameters + ToolCatalog.writeOptions) { editor, args in
            let dryRun = try args.bool("dryRun") ?? false
            let id = EntityID(try args.requiredString("id"))
            let r = try await LayerEdit.write(try change(args), to: id, editor: editor, ifRevision: try args.int("ifRevision"), dryRun: dryRun)
            let p = await (try await editor.requireSession()).project
            var o: [String: JSONValue] = ["revision": .number(Double(r.revision)), "layer": .object(try json(try layer(id, in: p), in: p, state: nil))]
            if dryRun { o["dryRun"] = .bool(true) }
            return .object(o)
        })
        tools.append(Tool("layer.list", .read, "Every layer made by code: what it is, its controls, where it is on the timeline and whether its render is ready, being made, failed or not allowed.") { editor, _ in
            let p = await (try await editor.requireSession()).project
            var out: [JSONValue] = []
            for a in p.media where a.layer != nil { out.append(.object(try json(a, in: p, state: await host.state(a.id)))) }
            return .object(["layers": .array(out)])
        })
        tools.append(Tool("layer.read", .read, "A layer with its source: every text file, or one file, or all of them written to a folder.", [
            Parameter("id", .id, "Layer id", required: true),
            Parameter("path", .string, "Only this file"),
            Parameter("folder", .string, "Write all files here (a new or empty folder), for example to work on them with other programs; bring them back with layer.write folder"),
        ]) { editor, args in
            let (s, p, a) = try await layer(editor, args)
            let store = ProjectFiles(package: s.url), l = a.layer!
            var o = try json(a, in: p, state: await host.state(a.id))
            let log = await host.log(a.id)
            if !log.isEmpty { o["log"] = .array(log.map { .string($0) }) }
            if let f = try args.string("folder") {
                let dir = URL(fileURLWithPath: (f as NSString).expandingTildeInPath)
                guard (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty != false else { throw EditorError(.conflict, "\(dir.path) is not empty") }
                try store.write(l.files, to: dir)
                o["writtenTo"] = .string(dir.path)
                return .object(o)
            }
            var source: [String: JSONValue] = [:]
            if let path = try args.string("path") {
                guard let stored = l.files[path] else { throw EditorError(.notFound, "the layer has no file \(path); it has: \(l.files.keys.sorted().joined(separator: ", "))") }
                let d = try store.read(stored)
                source[path] = String(data: d, encoding: .utf8).map { .string($0) } ?? .object(["base64": .string(d.base64EncodedString())])
            } else {
                for (path, stored) in l.files {
                    let d = try store.read(stored)
                    source[path] = d.count <= 200_000 ? String(data: d, encoding: .utf8).map { .string($0) } ?? .object(["bytes": .number(Double(d.count))])
                        : .object(["bytes": .number(Double(d.count))])
                }
            }
            o["source"] = .object(source)
            return .object(o)
        })
        tools.append(Tool("layer.snapshot", .read, "One frame of a layer alone, with its transparency, as it is now.", [
            Parameter("id", .id, "Layer id", required: true),
            Parameter("time", .seconds, "Time in the layer; default 0"),
            Parameter("path", .string, "Also save the PNG to this file"),
        ]) { editor, args in
            let (s, p, a) = try await layer(editor, args)
            let t = try args.double("time") ?? 0
            let (image, log) = try await host.frame(a, params: p.resolvedParams(a), at: t, project: p.id, package: s.url)
            guard case .object(var o) = try MediaTools.imageResult(image, time: Time(seconds: t), path: try args.string("path")) else { return .null }
            if !log.isEmpty { o["log"] = .array(log.map { .string($0) }) }
            return .object(o)
        })
        tools.append(Tool("layer.check", .read, "Draws frames of an html layer twice and names those that come out different, and what the page wrote to its console.", [
            Parameter("id", .id, "Layer id", required: true),
        ]) { editor, args in
            let (s, p, a) = try await layer(editor, args)
            let odd = try await host.unsteadyFrames(a, params: p.resolvedParams(a), package: s.url)
            let (_, log) = try await host.frame(a, params: p.resolvedParams(a), at: a.layer!.output == .still ? 0 : a.info.duration.seconds / 2, project: p.id, package: s.url)
            return .object(["steady": .bool(odd.isEmpty), "differentFrames": .array(odd.map { .number(Double($0)) }), "log": .array(log.map { .string($0) })])
        })
        tools.append(Tool("layer.render", .manage, "Renders every layer the timeline shows, as a job, and tries failed ones again. Not needed before an export or a frame: both wait for the layers they show.") { editor, _ in
            let s = try await editor.requireSession(), p = await s.project
            await host.retry()
            let id = await jobs.start("layers") { ctx in
                try await host.finish(p, package: s.url) { done, total, name in
                    try ctx.checkCancelled()
                    await ctx.progress(Double(done) / Double(max(1, total)), "\(name): \(done) of \(total)")
                }
                return .object(["ready": .bool(true)])
            }
            return .object(["jobId": .string(id)])
        })
        tools.append(Tool("media.credits", .read, "Where music, sounds and stock clips came from and their licenses (media.setCredit), and which files on the timeline have none written down.") { editor, _ in
            let p = await (try await editor.requireSession()).project
            let used = Set(p.tracks.flatMap { $0.clips.map(\.asset) })
            func row(_ a: MediaAsset) throws -> JSONValue {
                guard case .object(var o) = try JSONValue(encoding: a.credit ?? Credit()) else { return .null }
                o["id"] = .string(a.id.raw); o["name"] = .string(a.name); o["used"] = .bool(used.contains(a.id))
                return .object(o)
            }
            return .object(["credits": .array(try p.media.filter { $0.credit != nil }.map(row)),
                            "withoutCredit": .array(try p.media.filter { $0.credit == nil && $0.layer == nil && !$0.isHyperFrames && used.contains($0.id) }.map(row))])
        })
        return tools + versionTools(media)
    }

    // MARK: versions and stills

    private static func versionTools(_ media: MediaContext) -> [Tool] {
        [
            Tool("version.list", .read, "The versions of the edit and which one is being edited. version.add makes one.") { editor, _ in
                let p = await (try await editor.requireSession()).project
                return .object(["editing": p.version.map { .string($0.raw) } ?? .null, "versions": .array(p.versions.map { v in
                    let q = p.showing(v.id) ?? p
                    return .object(["id": .string(v.id.raw), "name": .string(v.name), "duration": .number(q.duration.seconds),
                                    "clips": .number(Double(q.tracks.reduce(0) { $0 + $1.clips.count }))])
                })])
            },
            Tool("version.compare", .read, "The same moment of every version side by side, as one picture, and what differs in length, cuts and layer controls.", [
                Parameter("time", .seconds, "Timeline time", required: true),
                Parameter("ids", .array(.id), "Only these versions"),
                Parameter("frameWidth", .integer, "Width of each picture; default 360"),
                Parameter("path", .string, "Also save the PNG to this file"),
            ]) { editor, args in
                let s = try await editor.requireSession(), p = await s.project
                let only = try args.strings("ids").map { Set($0.map { EntityID($0) }) }
                let shown = p.versions.filter { only?.contains($0.id) ?? true }
                guard shown.count > 1 else { throw EditorError.invalid("there is nothing to compare: the project has \(p.versions.count) versions (version_add)") }
                var frames: [(Time, CGImage)] = [], rows: [JSONValue] = []
                let base = p.showing(shown[0].id)!
                for v in shown {
                    let q = p.showing(v.id)!
                    let t = Time.min(try args.time("time")!.snapped(to: q.settings.frameRate), q.duration - q.settings.frameRate.frameDuration)
                    guard t >= .zero else { continue }
                    try await media.layers.finish(q, package: s.url, during: TimeRange(start: t, duration: q.settings.frameRate.frameDuration))
                    frames.append((t, try await FrameCapture.timelineFrame(try await media.composition(for: q, sound: .pictures), at: t, maxWidth: try args.int("frameWidth") ?? 360)))
                    var changed: [String: JSONValue] = [:]
                    for a in q.media where a.layer != nil {
                        guard let was = base.media.first(where: { $0.id == a.id })?.layer, was != a.layer else { continue }
                        changed[a.name] = .object(Dictionary(a.layer!.params.filter { was[$0.name] != $0.value }.map { ($0.name, (try? JSONValue(encoding: $0.value)) ?? .null) }) { $1 })
                    }
                    rows.append(.object(["id": .string(v.id.raw), "name": .string(v.name), "duration": .number(q.duration.seconds),
                                         "cuts": .array(q.tracks.filter { $0.kind == .main }.flatMap(\.clips).map { .number($0.start.seconds) }),
                                         "layersUnlikeFirst": .object(changed)]))
                }
                guard let sheet = FrameCapture.sheet(frames, columns: min(4, frames.count)) else { throw EditorError(.io, "cannot draw the sheet") }
                guard case .object(var o) = try MediaTools.imageResult(sheet, time: nil, path: try args.string("path")) else { return .null }
                o["versions"] = .array(rows)
                return .object(o)
            },
            Tool("export.still", .manage, "Save the timeline frame at a time as a PNG or JPG in full quality, whole or cut to a shape: 4:5 and 3:4 for posts and grids, 9:16 for covers, 1:1.", [
                Parameter("time", .seconds, "Timeline time", required: true),
                Parameter("path", .string, "File to write, .png or .jpg", required: true),
                Parameter("aspect", .string, "Width:height, for example 4:5, 3:4, 9:16 or 1:1; default the whole canvas"),
                Parameter("x", .number, "Center of the cut across the canvas, 0 to 1; default 0.5"),
                Parameter("y", .number, "Center of the cut down the canvas, 0 to 1; default 0.5"),
                Parameter("width", .integer, "Scale to this width in pixels"),
                Parameter("quality", .number, "JPG quality, 0 to 1; default 0.95"),
                Parameter("overwrite", .boolean, "Replace an existing file (it goes to the Trash)"),
            ]) { _, args in
                let url = URL(fileURLWithPath: (try args.requiredString("path") as NSString).expandingTildeInPath)
                if FileManager.default.fileExists(atPath: url.path) {
                    guard try args.bool("overwrite") == true else { throw EditorError(.conflict, "\(url.path) exists; pass overwrite true to replace it") }
                }
                let at = try args.time("time")!
                let image = try await Still.capture(media, at: at, aspect: try args.string("aspect"), x: try args.double("x") ?? 0.5, y: try args.double("y") ?? 0.5, width: try args.int("width"))
                let data = try Still.encode(image, as: url.pathExtension, quality: try args.double("quality") ?? 0.95)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                try data.write(to: url, options: .atomic)
                return .object(["path": .string(url.path), "width": .number(Double(image.width)), "height": .number(Double(image.height)), "megabytes": .number((Double(data.count) / 1e4).rounded() / 100)])
            },
        ]
    }
}
