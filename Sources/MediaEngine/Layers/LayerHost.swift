import AVFoundation
import EditorCore
import EditorKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders the layers made by code and keeps what they render.
///
/// A render is found by a digest of all it depends on: the code, its files,
/// the controls, size, frame rate and length. Changing a control of one layer
/// makes that layer render again and nothing else, and going back to an
/// earlier state finds its render still there. The cache can be deleted at
/// any time; the project holds everything needed to make it again.
public actor LayerHost {
    /// A stretch of a layer that is rendered on its own.
    public struct Piece: Sendable {
        public var index: Int
        /// Frames, from `from` up to and without `to`.
        public var from: Int
        public var to: Int
        public var hash: String
        /// The render of the layer as it is now.
        public var current: URL?
        /// An older one, shown until the current one exists.
        public var stale: URL?
    }

    public enum State: Sendable, Equatable {
        case ready
        /// Part done, 0 to 1.
        case rendering(Double)
        case failed(String)
        /// Its code came from elsewhere and the person has not allowed it.
        case notAllowed
    }

    let settings: UserSettingsStore
    let trust: TrustStore
    private var onChange: (@Sendable () async -> Void)?
    private var watchers: [UUID: AsyncStream<[EntityID: State]>.Continuation] = [:]
    private var states: [EntityID: State] = [:]
    private var failures: [String: String] = [:]
    private var logs: [EntityID: [String]] = [:]

    private struct Job: Sendable {
        var asset: MediaAsset
        var params: [LayerParam]
        var piece: Piece
        var project: EntityID
        var package: URL
    }
    private var queue: [Job] = []
    private var running: [String: Task<Void, Never>] = [:]
    private var followed: (project: Project, package: URL)?
    private var announced = Date.distantPast
    /// A render the player does not show yet, and the task that will tell it.
    private var untold = false
    private var telling: Task<Void, Never>?
    /// Renders made so far: a composition built before the last one is old.
    private(set) var renders = 0
    /// Pieces a tool or an export waits for: a change of the project does not stop them.
    private var asked: [String: Task<Void, Error>] = [:]

    public init(settings: UserSettingsStore, trust: TrustStore) {
        self.settings = settings
        self.trust = trust
    }

    /// Called when new renders can be shown.
    public func setOnChange(_ f: @escaping @Sendable () async -> Void) { onChange = f }

    /// The state of every layer on the timeline, again after each change.
    public func changes() -> AsyncStream<[EntityID: State]> {
        let id = UUID()
        let (stream, c) = AsyncStream<[EntityID: State]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        watchers[id] = c
        c.yield(states)
        c.onTermination = { [weak self] _ in Task { await self?.drop(id) } }
        return stream
    }

    private func drop(_ id: UUID) { watchers[id] = nil }

    public static func cacheFolder(project: EntityID) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Bombilla/layers/\(project.raw)", isDirectory: true)
    }

    static func cacheFolder(project: EntityID, asset: EntityID) -> URL {
        cacheFolder(project: project).appendingPathComponent(asset.raw, isDirectory: true)
    }

    // MARK: what there is to render

    static let version = "layer-1"

    /// Names the picture or sound a layer makes as it is now.
    public static func digest(_ a: MediaAsset, params: [LayerParam]) -> String {
        guard let l = a.layer else { return "" }
        var parts = [version, l.engine.rawValue, l.output.rawValue, "\(a.info.video?.width ?? 0)x\(a.info.video?.height ?? 0)@\(a.info.video?.frameRate ?? 0)",
                     l.output == .still ? "" : "\(a.info.duration.ticks)", l.entry ?? ""]
        parts += ["command \(l.command?.count ?? -1)"] + (l.command ?? []) + ["files"]
        for (path, stored) in l.files.sorted(by: { $0.key < $1.key }) { parts += [path, stored] }
        parts.append("params")
        for p in params { parts += [p.name, "\(p.value)"] }
        return String(ProjectFiles.digest((try? JSONEncoder().encode(parts)) ?? Data()).prefix(32))
    }

    static func frames(_ a: MediaAsset) -> Int { max(1, Int((a.info.duration.seconds * fps(a)).rounded())) }
    static func fps(_ a: MediaAsset) -> Double { max(1, a.info.video?.frameRate ?? 1) }

    /// Whether the code renders any stretch it is asked for.
    static func inPieces(_ l: CodeLayer) -> Bool {
        l.output == .frames && (l.engine == .html || l.command?.contains { $0.contains("{from}") } == true)
    }

    public func pieces(_ a: MediaAsset, in p: Project, package: URL) -> [Piece] {
        pieces(a, params: p.resolvedParams(a), project: p.id, package: package)
    }

    private func pieces(_ a: MediaAsset, params: [LayerParam], project: EntityID, package: URL) -> [Piece] {
        guard let l = a.layer, !l.isNative else { return [] }
        let digest = Self.digest(a, params: params), total = l.output == .still ? 1 : Self.frames(a)
        let length = Self.inPieces(l) ? max(1, Int((settings.current.layers.chunkSeconds * Self.fps(a)).rounded())) : total
        if let b = l.baked, b.of == digest {
            return [Piece(index: 0, from: 0, to: total, hash: "baked-" + b.file, current: ProjectFiles(package: package).url(b.file))]
        }
        let ext = switch l.output { case .still: "png"; case .audio: "wav"; case .frames, .video: "mov" }
        let folder = Self.cacheFolder(project: project, asset: a.id)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return stride(from: 0, to: total, by: length).enumerated().map { i, from in
            let prefix = String(format: "%04d-", i), hash = "\(digest)-\(from)-\(min(total, from + length))-q\(settings.current.layers.quality)", name = prefix + hash + "." + ext
            let old = names.lazy.filter { $0.hasPrefix(prefix) && $0 != name && $0.hasSuffix(ext) }.map { folder.appendingPathComponent($0) }
                .max { Self.made($0) < Self.made($1) }
            return Piece(index: i, from: from, to: min(total, from + length), hash: hash,
                         current: names.contains(name) ? folder.appendingPathComponent(name) : nil, stale: old)
        }
    }

    private static func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }

    /// The pieces a project's timeline shows, nearest to `playhead` first.
    private func needed(_ p: Project, package: URL, playhead: Time = .zero, during: TimeRange? = nil) -> [(asset: MediaAsset, params: [LayerParam], pieces: [Piece])] {
        var ranges: [EntityID: [(Double, Double, Double)]] = [:]
        for t in p.tracks where !t.hidden || t.kind == .audio {
            for c in during.map { t.overlapping($0) } ?? t.clips {
                let away = playhead < c.start ? (c.start - playhead).seconds : playhead >= c.end ? 1000 + (playhead - c.end).seconds : 0
                let from = during.map { c.sourceTime(at: Time.max($0.start, c.start)) } ?? c.sourceStart
                let to = during.map { c.sourceTime(at: Time.min($0.end, c.end)) } ?? c.sourceEnd
                ranges[c.asset, default: []].append((from.seconds, to.seconds, away))
            }
        }
        return p.media.compactMap { a -> (Double, (MediaAsset, [LayerParam], [Piece]))? in
            guard let r = ranges[a.id], a.layer?.isNative == false else { return nil }
            let params = p.resolvedParams(a), fps = Self.fps(a), still = a.layer?.output == .still
            let shown = pieces(a, params: params, project: p.id, package: package).filter { q in
                still || r.contains { Double(q.from) / fps < $0.1 && Double(q.to) / fps > $0.0 }
            }
            return (r.map(\.2).min()!, (a, params, shown))
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: following the project

    /// Renders what the project shows and does not have yet. What is no longer needed is stopped.
    public func follow(_ p: Project?, package: URL?, playhead: Time = .zero) {
        guard let p, let package else {
            followed = nil
            queue = []
            for t in running.values { t.cancel() }
            publish([:])
            return
        }
        if followed?.project.id != p.id { (failures, logs) = ([:], [:]) }
        followed = (p, package)
        var jobs: [Job] = []
        for (a, params, shown) in needed(p, package: package, playhead: playhead) where allowed(a) {
            for q in shown where q.current == nil && failures[q.hash] == nil {
                jobs.append(Job(asset: a, params: params, piece: q, project: p.id, package: package))
            }
        }
        let wanted = Set(jobs.map(\.piece.hash))
        for (hash, t) in running where !wanted.contains(hash) { t.cancel() }
        queue = jobs.filter { running[$0.piece.hash] == nil }
        refresh()
        pump()
    }

    private func allowed(_ a: MediaAsset) -> Bool { a.layer?.runsCode != true || a.layer?.codeID.map(trust.allows) == true }

    private func pump() {
        while running.count < max(1, settings.current.layers.parallel), !queue.isEmpty {
            let job = queue.removeFirst()
            guard asked[job.piece.hash] == nil, !FileManager.default.fileExists(atPath: Self.target(job).path) else { continue }
            running[job.piece.hash] = Task { [weak self] in
                var failure: String?, stopped = false
                do { try await self?.make(job) } catch {
                    stopped = error is CancellationError || Task.isCancelled
                    if !stopped { failure = (error as? EditorError)?.message ?? "\(error)" }
                }
                await self?.finished(job, failure, stopped: stopped)
            }
        }
    }

    private func finished(_ job: Job, _ failure: String?, stopped: Bool) async {
        running[job.piece.hash] = nil
        if let failure { failures[job.piece.hash] = failure } else if !stopped { untold = true }
        // Stopped, and wanted again before it had ended.
        if stopped, let f = followed { follow(f.project, package: f.package) }
        refresh()
        pump()
        let idle = running.isEmpty
        if idle { prune() }
        guard untold, telling == nil else { return }
        // Each change rebuilds the player: not for every piece of a long
        // layer, but never later than the wait.
        let wait = idle ? 0 : max(0, 1.5 - Date().timeIntervalSince(announced))
        if wait > 0 {
            telling = Task { try? await Task.sleep(for: .seconds(wait)); await self.tell() }
        } else { await tell() }
    }

    private func tell() async {
        (untold, telling, announced) = (false, nil, Date())
        await onChange?()
    }

    /// Works out the state of every layer and tells the watchers.
    private func refresh() {
        guard let (p, package) = followed else { return }
        var out: [EntityID: State] = [:]
        for (a, _, shown) in needed(p, package: package) {
            let missing = shown.filter { $0.current == nil }
            if missing.isEmpty { out[a.id] = .ready }
            else if !allowed(a) { out[a.id] = .notAllowed }
            else if let why = missing.lazy.compactMap({ self.failures[$0.hash] }).first { out[a.id] = .failed(why) }
            else { out[a.id] = .rendering(Double(shown.count - missing.count) / Double(shown.count)) }
        }
        publish(out)
    }

    private func publish(_ s: [EntityID: State]) {
        guard s != states else { return }
        states = s
        for c in watchers.values { c.yield(s) }
    }

    public func state(_ id: EntityID) -> State? { states[id] }
    /// What the page of a layer wrote to its console when it last rendered.
    public func log(_ id: EntityID) -> [String] { logs[id] ?? [] }

    /// Tries failed layers again, for example after a missing program was installed.
    public func retry() {
        failures = [:]
        if let f = followed { follow(f.project, package: f.package) }
    }

    /// Renders everything a project shows and waits for it: what export does first.
    /// With `during`, only what that stretch of the timeline shows.
    public func finish(_ p: Project, package: URL, during: TimeRange? = nil,
                       progress: @Sendable (Int, Int, String) async throws -> Void = { _, _, _ in }) async throws {
        var jobs: [Job] = []
        for (a, params, shown) in needed(p, package: package, during: during) {
            let missing = shown.filter { $0.current == nil }
            guard !missing.isEmpty else { continue }
            guard allowed(a) else { throw Self.refusal(a) }
            jobs += missing.map { Job(asset: a, params: params, piece: $0, project: p.id, package: package) }
        }
        let total = jobs.count
        try await withThrowingTaskGroup(of: String.self) { group in
            var next = 0, done = 0
            func launch() {
                let job = jobs[next]
                next += 1
                group.addTask { try await self.once(job); return job.asset.name }
            }
            for _ in 0..<min(max(1, settings.current.layers.parallel), total) { launch() }
            while let name = try await group.next() {
                done += 1
                try await progress(done, total, name)
                if next < total { launch() }
            }
        }
        refresh()
        if total > 0 { await onChange?() }
    }

    /// The piece, waiting for a render of it that is already going.
    private func once(_ job: Job) async throws {
        let hash = job.piece.hash
        while !FileManager.default.fileExists(atPath: Self.target(job).path) {
            try Task.checkCancellation()
            if let t = running[hash] { await t.value; continue }
            if let t = asked[hash] { _ = await t.result; continue }
            let t = Task { try await self.make(job) }
            asked[hash] = t
            do { try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() } } catch {
                asked[hash] = nil
                // `pump` left this piece to us: say what went wrong with it, or hand it back.
                if !(error is CancellationError || Task.isCancelled) { failures[hash] = (error as? EditorError)?.message ?? "\(error)" }
                if let f = followed { follow(f.project, package: f.package) }
                throw error
            }
            asked[hash] = nil
        }
        failures[hash] = nil
    }

    static func refusal(_ a: MediaAsset) -> EditorError {
        EditorError(.conflict, "layer \(a.id) (\(a.name)) runs code that came with the project and was not allowed on this Mac. Only the person can allow it: the yellow bar in the app, or `bombilla allow <project>`")
    }

    /// Deletes the oldest renders once the project's cache is too large.
    private func prune() {
        guard let (p, package) = followed else { return }
        let limit = Int(settings.current.layers.cacheGB * 1e9), keep = Set(needed(p, package: package).flatMap { $0.pieces.compactMap { $0.current?.path } })
        guard let e = FileManager.default.enumerator(at: Self.cacheFolder(project: p.id), includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]) else { return }
        var files: [(url: URL, size: Int, date: Date)] = []
        for case let u as URL in e {
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            files.append((u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast))
        }
        var size = files.reduce(0) { $0 + $1.size }
        for f in files.sorted(by: { $0.date < $1.date }) where size > limit && !keep.contains(f.url.path) {
            try? FileManager.default.removeItem(at: f.url)
            size -= f.size
        }
    }

    // MARK: rendering

    private static func target(_ job: Job) -> URL {
        let ext = switch job.asset.layer!.output { case .still: "png"; case .audio: "wav"; case .frames, .video: "mov" }
        return cacheFolder(project: job.project, asset: job.asset.id).appendingPathComponent(String(format: "%04d-", job.piece.index) + job.piece.hash + "." + ext)
    }

    private func make(_ job: Job) async throws {
        guard allowed(job.asset) else { throw Self.refusal(job.asset) }
        let layer = job.asset.layer!, target = Self.target(job), s = settings.current.layers
        guard layer.engine == .html || layer.command != nil else {
            throw EditorError(.conflict, "layer \(job.asset.id) was changed after its finished file was imported, and it has no command to make a new one; give it one with layer.write or undo")
        }
        let work = target.deletingLastPathComponent().appendingPathComponent("work-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let made = work.appendingPathComponent("made." + target.pathExtension)
        if layer.engine == .html {
            logs[job.asset.id] = try await Self.draw(Self.page(job.asset, params: job.params, package: job.package), job.piece.from..<job.piece.to,
                                                     still: layer.output == .still, to: made, quality: s.quality)
        } else {
            try await Self.runScript(job, layer, in: work, to: made, settings: s)
        }
        if FileManager.default.fileExists(atPath: target.path) { return }
        try FileManager.default.moveItem(at: made, to: target)
        renders += 1
    }

    static func page(_ a: MediaAsset, params: [LayerParam], package: URL) -> WebLayer.Page {
        WebLayer.Page(files: a.layer!.files, entry: a.layer!.entry ?? "index.html", store: ProjectFiles(package: package), params: params,
                      width: a.info.video?.width ?? 1080, height: a.info.video?.height ?? 1920, fps: Int(fps(a)),
                      duration: a.layer!.output == .still ? 0 : a.info.duration.seconds)
    }

    /// Draws frames of a page into a file. Returns what the page logged.
    private static func draw(_ page: WebLayer.Page, _ frames: Range<Int>, still: Bool, to url: URL, quality: Double) async throws -> [String] {
        let web = try await WebLayer(page)
        do {
            if still {
                try await web.seek(0)
                try writePNG(try await web.picture(), to: url)
            } else {
                let movie = try AlphaMovie(url, width: page.width, height: page.height, fps: page.fps, quality: quality)
                do {
                    for f in frames {
                        try Task.checkCancellation()
                        try await web.seek(f)
                        try await movie.append(try await web.picture())
                    }
                    try await movie.finish()
                } catch { movie.cancel(); throw error }
            }
        } catch {
            let log = await web.log()
            await web.close()
            if var e = error as? EditorError, let last = log.last(where: { $0.hasPrefix("error") }) { e.message += ". " + last; throw e }
            throw error
        }
        let log = await web.log()
        await web.close()
        return log
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw EditorError(.io, "cannot write \(url.path)") }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw EditorError(.io, "cannot write \(url.path)") }
    }

    private static func runScript(_ job: Job, _ layer: CodeLayer, in work: URL, to made: URL, settings s: UserSettings.LayerSettings) async throws {
        let source = work.appendingPathComponent("source", isDirectory: true), a = job.asset
        try ProjectFiles(package: job.package).write(layer.files, to: source)
        let out = layer.output == .frames ? work.appendingPathComponent("frames", isDirectory: true) : made
        if layer.output == .frames { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        let params = work.appendingPathComponent("params.json")
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(Dictionary(job.params.map { ($0.name, $0.value) }) { $1 }).write(to: params)
        let fps = fps(a), sound = layer.output == .audio, count = job.piece.to - job.piece.from
        var facts = ["out": out.path, "params": params.path, "duration": "\(a.info.duration.seconds)"]
        if !sound {
            facts.merge(["from": "\(job.piece.from)", "to": "\(job.piece.to)", "frames": "\(count)", "fps": fps == fps.rounded() ? "\(Int(fps))" : "\(fps)",
                         "width": "\(a.info.video?.width ?? 0)", "height": "\(a.info.video?.height ?? 0)"]) { $1 }
        }
        let argv = layer.command!.map { arg in facts.reduce(arg) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) } }
        let r = try await Program.run(argv, in: source, environment: Dictionary(uniqueKeysWithValues: facts.map { ("BOMBILLA_" + $0.key.uppercased(), $0.value) }),
                                      log: work.appendingPathComponent("log.txt"), timeout: s.timeoutSeconds)
        func fail(_ what: String) -> EditorError {
            // Its files by their names in the layer, not where they lie now.
            let said = r.output.replacingOccurrences(of: source.path + "/", with: "").trimmingCharacters(in: .whitespacesAndNewlines).suffix(1200)
            return EditorError(.io, what + (said.isEmpty ? "" : ". It wrote: \(said)"))
        }
        guard r.status == 0 else { throw fail("\(argv[0]) ended with status \(r.status)") }
        switch layer.output {
        case .frames:
            let kinds: Set<String> = ["png", "jpg", "jpeg", "tif", "tiff", "webp", "heic"]
            let files = ((try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)) ?? [])
                .filter { kinds.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard files.count == count else { throw fail("the command wrote \(files.count) pictures into {out}, not \(count) (frames \(job.piece.from) to \(job.piece.to - 1))") }
            let movie = try AlphaMovie(made, width: a.info.video!.width, height: a.info.video!.height, fps: Int(fps), quality: s.quality)
            do {
                for f in files {
                    try Task.checkCancellation()
                    guard let src = CGImageSourceCreateWithURL(f as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw fail("\(f.lastPathComponent) is not a picture") }
                    try await movie.append(img)
                }
                try await movie.finish()
            } catch { movie.cancel(); throw error }
        case .still:
            guard let src = CGImageSourceCreateWithURL(made as CFURL, nil), CGImageSourceGetCount(src) > 0 else { throw fail("the command wrote no picture to {out}") }
        case .video, .audio:
            guard FileManager.default.fileExists(atPath: made.path) else { throw fail("the command wrote no file to {out}") }
            let m = AVURLAsset(url: made)
            guard let track = try? await m.loadTracks(withMediaType: sound ? .audio : .video).first, let range = try? await track.load(.timeRange) else {
                throw fail("the file in {out} has no \(sound ? "sound" : "picture") this Mac can read")
            }
            guard range.end.seconds >= a.info.duration.seconds - (sound ? 0.06 : 1 / fps + 0.001) else {
                throw fail(String(format: "the file in {out} lasts %.3f s and the layer %.3f s; make them the same (layer.write duration)", range.end.seconds, a.info.duration.seconds))
            }
        }
    }

    // MARK: single frames

    /// One frame of a layer as it is now, without waiting for its render.
    public func frame(_ a: MediaAsset, params: [LayerParam], at t: Double, project: EntityID, package: URL) async throws -> (CGImage, [String]) {
        guard let layer = a.layer, let video = a.info.video else { throw EditorError.invalid("media \(a.id) is not a layer with a picture", parameter: "id") }
        if layer.isNative {
            guard let i = NativeLayer.draw(layer, width: video.width, height: video.height) else { throw EditorError(.io, "cannot draw layer \(a.id)") }
            return (i, [])
        }
        guard allowed(a) else { throw Self.refusal(a) }
        let n = min(Self.frames(a) - 1, max(0, Int((t * Self.fps(a) + 1e-6).rounded(.down))))
        let all = pieces(a, params: params, project: project, package: package)
        if layer.engine == .html, all.first?.hash.hasPrefix("baked-") != true {
            let web = try await WebLayer(Self.page(a, params: params, package: package))
            do {
                try await web.seek(layer.output == .still ? 0 : n)
                let r = (try await web.picture(), await web.log())
                await web.close()
                return r
            } catch { await web.close(); throw error }
        }
        guard let piece = layer.output == .still ? all.first : all.first(where: { $0.from <= n && n < $0.to }) else { throw EditorError.invalid("the layer has no frame at \(t) s", parameter: "time") }
        var url = piece.current
        if url == nil {
            let job = Job(asset: a, params: params, piece: piece, project: project, package: package)
            try await once(job)
            url = Self.target(job)
        }
        if layer.output == .still {
            guard let src = CGImageSourceCreateWithURL(url! as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw EditorError(.io, "cannot read the picture of layer \(a.id)") }
            return (i, [])
        }
        return (try await FrameCapture.sourceFrame(path: url!.path, at: Time(seconds: (Double(n - piece.from) + 0.01) / Self.fps(a)), maxWidth: nil), [])
    }

    /// Draws frames of a page twice, the second time each in a page of its
    /// own. Returns those that came out different.
    public func unsteadyFrames(_ a: MediaAsset, params: [LayerParam], package: URL, count: Int = 6) async throws -> [Int] {
        guard a.layer?.engine == .html else { throw EditorError.invalid("only html layers are drawn by the editor; a script's result is kept as it was made", parameter: "id") }
        guard allowed(a) else { throw Self.refusal(a) }
        let page = Self.page(a, params: params, package: package), total = a.layer?.output == .still ? 1 : Self.frames(a)
        let frames = (0..<min(count, total)).map { $0 * max(1, total - 1) / max(1, min(count, total) - 1) }
        var first: [Int: Data] = [:]
        let web = try await WebLayer(page)
        do { for f in frames { try await web.seek(f); first[f] = try await web.picture().dataProvider?.data as Data? } } catch { await web.close(); throw error }
        await web.close()
        var out: [Int] = []
        for f in frames {
            let again = try await WebLayer(page)
            do { try await again.seek(f); if try await again.picture().dataProvider?.data as Data? != first[f] { out.append(f) } } catch { await again.close(); throw error }
            await again.close()
        }
        return out
    }
}
