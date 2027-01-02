import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// What every layer of the film looks like: its picture, or the levels of its
/// sound. Kept for the library in Edit and for Footage, so that neither starts
/// with symbols, also for a layer that was not in view when it was rendered.
///
/// Only what there is already is read: looking through a library never runs a
/// script or opens a page. Titles and shapes, which the app draws itself, are drawn.
@MainActor
final class LayerPictures {
    struct Look {
        var picture: CGImage?
        /// The loudest of each part, in dB.
        var levels: [Float]?
    }

    /// At most 256 by 256 points each: 50 MB. What nobody asked for the longest goes first.
    static let most = 200
    private(set) var looks: [EntityID: Look] = [:]
    /// The last one asked for at the end.
    private var asked: [EntityID] = []
    private var looking: [EntityID: Task<Void, Never>] = [:]
    /// Not in view: read one after the other, so they never hold up what is.
    private var ahead: [EntityID] = []
    private var walk: Task<Void, Never>?
    /// Changed, and not seen yet as they are now. A busy window hears only the last of several
    /// states, so a short render can go by without a word: with each one these are looked at in
    /// their turn. One that failed, or that there is no room for, is not waited for.
    private(set) var due: Set<EntityID> = []
    /// How many looks were begun, and what holds one up, both for the self-test.
    private(set) var begun: [EntityID: Int] = [:]
    var beforeReading: (() async -> Void)?
    /// A layer looks different now.
    var onNew: ((EntityID) -> Void)?
    weak var pool: MediaPoolPanel?

    subscript(id: EntityID) -> Look? {
        guard let look = looks[id] else { return nil }
        asked.removeAll { $0 == id }
        asked.append(id)
        return look
    }

    /// The film changed. Nothing stays of another one, or of a layer that is gone. One that was
    /// changed is looked at again, and stands as it was until there is something newer.
    func follow(_ p: Project?, from old: Project?) {
        let same = p?.id == old?.id
        if !same {
            walk?.cancel()
            looking.values.forEach { $0.cancel() }
            (walk, ahead, looking, looks, asked, due, begun) = (nil, [], [:], [:], [], [], [:])
        } else if p?.media == old?.media, p?.media.contains(where: { $0.layer.map(Given.hasMarker) == true }) != true { return }
        func layers(_ p: Project?) -> [EntityID: Given] { Dictionary((p?.media ?? []).compactMap { a in Given(a, p).map { (a.id, $0) } }) { first, _ in first } }
        let now = layers(p), before = same ? layers(old) : [:]
        for id in before.keys where now[id] == nil {
            looking.removeValue(forKey: id)?.cancel()
            due.remove(id)
            begun[id] = nil
            put(nil, for: id)
        }
        let changed = (p?.media ?? []).map(\.id).filter { now[$0] != nil && now[$0] != before[$0] }
        // A look that began before the change would keep what it was.
        for id in changed { looking.removeValue(forKey: id)?.cancel() }
        due.formUnion(changed)
        lookAhead(changed)
    }

    /// What a layer is drawn from. Only a time on a marker hangs on the tracks as well.
    private struct Given: Equatable {
        let layer: CodeLayer, info: MediaInfo, times: [LayerParam]

        init?(_ a: MediaAsset, _ p: Project?) {
            guard let layer = a.layer else { return nil }
            (self.layer, info, times) = (layer, a.info, Self.hasMarker(layer) ? p?.resolvedParams(a) ?? [] : [])
        }

        static func hasMarker(_ l: CodeLayer) -> Bool { l.params.contains { $0.marker != nil } }
    }

    /// Its render is there or has failed: news, or said again while it is still due.
    func rendered(_ id: EntityID, isNew: Bool) {
        if isNew {
            looking.removeValue(forKey: id)?.cancel()
            due.insert(id)
        }
        let seen = [pool?.browser.grid, pool?.full?.grid].contains { $0?.tiles.values.contains { $0.item.id == id } == true }
        if seen, looking[id] == nil { look(id) } else { lookAhead([id]) }
    }

    /// Looks at one that is in view. One that is being looked at already is left alone.
    func look(_ id: EntityID) {
        guard looking[id] == nil else { return }
        ahead.removeAll { $0 == id }
        begun[id, default: 0] += 1
        looking[id] = Task { [weak self] in
            await self?.find(id)
            if !Task.isCancelled { self?.looking[id] = nil }
        }
    }

    private func lookAhead(_ ids: [EntityID]) {
        ahead += ids.filter { !ahead.contains($0) }
        guard walk == nil, !ahead.isEmpty else { return }
        walk = Task { [weak self] in
            while let self, !Task.isCancelled, let id = ahead.first {
                ahead.removeFirst()
                // That look may have begun before the render was there: then it is still due.
                await looking[id]?.value
                guard !Task.isCancelled, due.contains(id) else { continue }
                guard looks[id] != nil || looks.count < Self.most else { due.remove(id); continue }
                look(id)
                await looking[id]?.value
                try? await Task.sleep(for: .milliseconds(pool?.owner?.runtime.player.isPlaying == true ? 250 : 5))
            }
            if !Task.isCancelled { self?.walk = nil }
        }
    }

    private func find(_ id: EntityID) async {
        guard let owner = pool?.owner, let p = owner.project, let package = owner.window?.representedURL,
              let asset = p.media.first(where: { $0.id == id }), let layer = asset.layer else { return }
        let engine = await owner.runtime.media.layers
        if layer.isNative {
            let drawn = try? await engine.frame(asset, params: p.resolvedParams(asset), at: 0, project: p.id, package: package)
            if !Task.isCancelled { due.remove(id); put(drawn.flatMap { Self.small($0.0) }.map { Look(picture: $0) }, for: id) }
            return
        }
        let pieces = await engine.pieces(asset, in: p, package: package)
        await beforeReading?()
        guard !Task.isCancelled else { return }
        let fps = max(1, asset.info.video?.frameRate ?? 1), middle = asset.info.duration.seconds * fps / 2
        let failed = if case .failed = owner.layerStates[id] { true } else { false }
        func away(_ q: LayerHost.Piece) -> Double { abs(Double(q.from + q.to) / 2 - middle) }
        // A part that no clip shows is never rendered again: an old one must not stand for the new ones.
        let current = pieces.filter { $0.current != nil }
        guard let part = (current.isEmpty && !failed ? pieces.filter { $0.stale != nil } : current).min(by: { away($0) < away($1) }),
              let url = part.current ?? part.stale else {
            // What it was before the change that fails now is not how it looks.
            if failed { due.remove(id); put(nil, for: id) }
            return
        }
        if layer.output == .audio {
            var file = asset
            file.path = url.path
            file.fingerprint = file.path
            let levels = try? await AnalysisTools.levels.envelope(for: file).peakDB
            guard !Task.isCancelled else { return }
            if part.current != nil { due.remove(id) }
            if let levels { put(Look(levels: Self.few(levels)), for: id) }
        } else {
            let image = await Filmstrips.picture(of: url, at: Double(part.to - part.from) / (2 * fps))
            guard !Task.isCancelled else { return }
            if part.current != nil { due.remove(id) }
            if let image { put(Look(picture: image), for: id) }
        }
    }

    private func put(_ look: Look?, for id: EntityID) {
        asked.removeAll { $0 == id }
        if look != nil { asked.append(id) }
        looks[id] = look
        if looks.count > Self.most { looks[asked.removeFirst()] = nil }
        onNew?(id)
    }

    /// No more than a tile can show, however long the sound is.
    private static func few(_ levels: [Float]) -> [Float] {
        let n = 512
        guard levels.count > n else { return levels }
        return (0..<n).map { i in levels[(i * levels.count / n)..<((i + 1) * levels.count / n)].max() ?? -120 }
    }

    private static func small(_ image: CGImage) -> CGImage? {
        let scale = min(1, 256 / CGFloat(max(image.width, image.height)))
        let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }
}

extension LayerHost.State {
    /// Why there is no finished picture of it, in a word or two.
    var word: String? {
        switch self {
        case .ready: nil
        case .rendering(let f): "Rendering \(Int(f * 100))%"
        case .failed: "Failed"
        case .notAllowed: "Not allowed yet"
        }
    }
}
