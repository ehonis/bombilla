import AppKit
import AVFoundation
import EditorCore
import ImageIO
import EditorKit

/// The little pictures on the timeline's clips. They are read in the
/// background, a few at a time and only the ones on screen; until one is
/// there the nearest picture already read stands in for it. While the film
/// plays they come one by one, so they never take from playback.
@MainActor
final class Filmstrips {
    /// A picture of a file: the `index`th of those 2^level seconds apart.
    struct Key: Hashable { var url: URL, level: Int, index: Int }
    /// New pictures can be drawn.
    var onNew: (() -> Void)?
    var playing = false

    /// What was read. Two lists of the same files share one, so the second one starts with pictures.
    @MainActor final class Shelf {
        fileprivate var pictures: [Key: (image: CGImage, used: Int)] = [:]
        /// Files no picture can be read from.
        fileprivate var blank = Set<URL>()
        fileprivate var pass = 0
        /// Goes up when all of it is forgotten: what is still being read then is not kept.
        fileprivate var film = 0
        var count: Int { pictures.count }

        /// Another film is open.
        func clear() { (pictures, blank, film) = ([:], [], film + 1) }
    }

    private(set) var shelf = Shelf()
    func share(_ other: Filmstrips) { shelf = other.shelf }

    private var shape: [URL: CGFloat] = [:]
    private var wanted: [Key] = []
    private var work: Task<Void, Never>?

    /// Where pictures of a file lie apart when one covers `seconds` of it.
    static func level(_ seconds: Double) -> Int { max(-3, min(12, Int(log2(max(0.001, seconds)).rounded(.down)))) }
    nonisolated private static func seconds(_ level: Int) -> Double { pow(2, Double(level)) }

    /// The part of a file's pictures that has something on it, from 0 to 1: a
    /// title on an empty picture is shown close up.
    private var drawn: [URL: CGRect] = [:]

    /// Width over height of the pictures of a file, once one is read.
    func aspect(_ url: URL) -> CGFloat? { shape[url].map { s in drawn[url].map { s * $0.width / max(0.01, $0.height) } ?? s } }
    func part(_ url: URL) -> CGRect { drawn[url] ?? CGRect(x: 0, y: 0, width: 1, height: 1) }

    /// A drawing pass: what it asks for is read next, what no pass asks for any more is not.
    func begin() { shelf.pass += 1; wanted.removeAll(keepingCapacity: true) }

    /// The picture at `t` seconds of the file, or the nearest one there is.
    func picture(_ url: URL, at t: Double, level: Int, still: Bool = false) -> CGImage? {
        guard !shelf.blank.contains(url) else { return nil }
        let key = still ? Key(url: url, level: 0, index: 0) : Key(url: url, level: level, index: max(0, Int(t / Self.seconds(level))))
        if let p = shelf.pictures[key] { shelf.pictures[key]!.used = shelf.pass; return p.image }
        if !wanted.contains(key), !Disks.isLeaving(url.path) { wanted.append(key) }
        guard !still else { return nil }
        for l in [level + 1, level + 2, level - 1, level + 3, level + 4, level - 2, level + 5] {
            if let p = shelf.pictures[Key(url: url, level: l, index: max(0, Int(t / Self.seconds(l))))] { return p.image }
        }
        return nil
    }

    func stop() {
        wanted.removeAll()
        work?.cancel()
    }

    /// Reads what the pass asked for.
    func end() {
        guard work == nil, !wanted.isEmpty else { return }
        work = Task { [weak self] in
            while let self, !Task.isCancelled, let first = wanted.first {
                if playing { try? await Task.sleep(nanoseconds: 250_000_000) }
                let some = Array(wanted.filter { $0.url == first.url && $0.level == first.level }.prefix(playing ? 1 : 6))
                wanted.removeAll { some.contains($0) }
                await read(some)
                if !Task.isCancelled { onNew?() }
            }
            self?.work = nil
            self?.end()
        }
    }

    private func read(_ keys: [Key]) async {
        guard let url = keys.first?.url else { return }
        let shelf = shelf, film = shelf.film
        guard let frames = try? await MediaReads.pictures.run({ await Self.frames(keys, url) }) else { return }
        guard !Task.isCancelled, shelf.film == film, !Disks.isLeaving(url.path) else { return }
        if frames.isEmpty { shelf.blank.insert(url) }
        for (key, image) in frames { keep(image, key) }
    }

    /// One picture of a file, `t` seconds in, for who keeps it.
    static func picture(of url: URL, at t: Double) async -> CGImage? {
        let level = level(max(t / 8, 0.125)), key = Key(url: url, level: level, index: max(0, Int(t / seconds(level))))
        return try? await MediaReads.pictures.run { await frames([key], url) }[key]
    }

    nonisolated private static func frames(_ keys: [Key], _ url: URL) async -> [Key: CGImage] {
        // The card may have left while this batch waited for a reader.
        guard !Disks.isLeaving(url.path) else { return [:] }
        if ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp", "gif"].contains(url.pathExtension.lowercased()) {
            return still(url).map { [keys[0]: $0] } ?? [:]
        }
        let reader = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        reader.appliesPreferredTrackTransform = true
        reader.maximumSize = CGSize(width: 256, height: 256)
        var frames: [Key: CGImage] = [:]
        let step = Self.seconds(keys[0].level)
        // Anywhere near is good enough, and a key frame is many times faster to read.
        let slack = CMTime(seconds: keys[0].level < -3 ? 0 : max(0.25, step / 2), preferredTimescale: 600)
        reader.requestedTimeToleranceBefore = slack
        reader.requestedTimeToleranceAfter = slack
        for k in keys {
            if Task.isCancelled || Disks.isLeaving(url.path) { break }
            let t = CMTime(seconds: (Double(k.index) + 0.5) * step, preferredTimescale: 600)
            if let r = try? await reader.image(at: t) { frames[k] = r.image; continue }
            if Task.isCancelled || Disks.isLeaving(url.path) { break }
            // Past the last frame: the last one there is.
            reader.requestedTimeToleranceBefore = .positiveInfinity
            if let r = try? await reader.image(at: t) { frames[k] = r.image }
        }
        return frames
    }

    private func keep(_ i: CGImage, _ k: Key) {
        shelf.pictures[k] = (i, shelf.pass)
        shape[k.url] = CGFloat(i.width) / CGFloat(max(1, i.height))
        if let r = Self.used(i) { drawn[k.url] = drawn[k.url].map { $0.union(r) } ?? r }
        // About 90 MB at most; what was drawn longest ago goes first.
        guard shelf.pictures.count > 700 else { return }
        for k in shelf.pictures.sorted(by: { $0.value.used < $1.value.used }).prefix(150).map(\.key) { shelf.pictures[k] = nil }
    }

    /// Forgets files that may have changed or come back.
    func lookAgain() { stop(); shelf.blank = [] }

    nonisolated private static func still(_ url: URL) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                          kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary)
    }

    /// Where a see-through picture is not empty, with a little room around it; nil for one that is solid.
    nonisolated private static func used(_ i: CGImage) -> CGRect? {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(i.alphaInfo) else { return nil }
        let w = 64, h = max(1, 64 * i.height / max(1, i.width))
        var a = [UInt8](repeating: 0, count: w * h)
        guard let c = CGContext(data: &a, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        var (x0, y0, x1, y1) = (w, h, -1, -1)
        for y in 0..<h { for x in 0..<w where a[y * w + x] > 12 { (x0, x1, y0, y1) = (min(x0, x), max(x1, x), min(y0, y), max(y1, y)) } }
        guard x1 >= 0 else { return nil }
        let r = CGRect(x: Double(x0) / Double(w), y: Double(y0) / Double(h), width: Double(x1 - x0 + 1) / Double(w), height: Double(y1 - y0 + 1) / Double(h))
        return r.insetBy(dx: -0.03, dy: -0.02).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}
