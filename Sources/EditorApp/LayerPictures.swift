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
    /// states, so a short render can go by without a word: these are looked at with each one.
    private(set) var due: Set<EntityID> = []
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
            (walk, ahead, looking, looks, asked, due) = (nil, [], [:], [:], [], [])
        }
        func layers(_ p: Project?) -> [EntityID: CodeLayer] { Dictionary((p?.media ?? []).compactMap { a in a.layer.map { (a.id, $0) } }) { first, _ in first } }
        let now = layers(p), before = same ? layers(old) : [:]
        for id in before.keys where now[id] == nil {
            looking.removeValue(forKey: id)?.cancel()
            due.remove(id)
            put(nil, for: id)
        }
        let changed = (p?.media ?? []).map(\.id).filter { now[$0] != nil && now[$0] != before[$0] }
        due.formUnion(changed)
        lookAhead(changed)
    }

    /// Looks at one that is in view, or that was just rendered.
    func look(_ id: EntityID) {
        ahead.removeAll { $0 == id }
        looking[id]?.cancel()
        looking[id] = Task { [weak self] in
            await self?.find(id)
            if !Task.isCancelled { self?.looking[id] = nil }
        }
    }

    func lookAhead(_ ids: [EntityID]) {
        ahead += ids.filter { !ahead.contains($0) }
        guard walk == nil, !ahead.isEmpty else { return }
        walk = Task { [weak self] in
            while let self, !Task.isCancelled, let id = ahead.first {
                ahead.removeFirst()
                guard looking[id] == nil, looks[id] != nil || looks.count < Self.most else { continue }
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
        guard !Task.isCancelled else { return }
        let fps = max(1, asset.info.video?.frameRate ?? 1), middle = asset.info.duration.seconds * fps / 2
        let failed = if case .failed = owner.layerStates[id] { true } else { false }
        func away(_ q: LayerHost.Piece) -> Double { abs(Double(q.from + q.to) / 2 - middle) }
        guard let part = pieces.filter({ $0.current != nil || $0.stale != nil && !failed }).min(by: { away($0) < away($1) }),
              let url = part.current ?? part.stale else {
            // What it was before the change that fails now is not how it looks.
            if failed { put(nil, for: id) }
            return
        }
        if layer.output == .audio {
            var file = asset
            file.path = url.path
            file.fingerprint = file.path
            guard let levels = try? await AnalysisTools.levels.envelope(for: file).peakDB, !Task.isCancelled else { return }
            if part.current != nil { due.remove(id) }
            put(Look(levels: Self.few(levels)), for: id)
        } else {
            guard let image = await Filmstrips.picture(of: url, at: Double(part.to - part.from) / (2 * fps)), !Task.isCancelled else { return }
            if part.current != nil { due.remove(id) }
            put(Look(picture: image), for: id)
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
