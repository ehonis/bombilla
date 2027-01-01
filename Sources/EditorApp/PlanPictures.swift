import AppKit
import AVFoundation
import EditorCore
import EditorKit
import ImageIO

/// Unlike a film strip, a board needs one precise frame, even for a take
/// shorter than the time between two thumbnails.
@MainActor
final class PlanPictures {
    struct Frame: Hashable {
        var path: String
        var fingerprint: String
        var start: Time?
    }

    var changed: (() -> Void)?
    private var pictures: [Frame: NSImage] = [:]
    private var waiting: Set<Frame> = []
    private var failed: Set<Frame> = []

    private let retryDelay: Duration
    private var retry: Task<Void, Never>?
    private var generation = 0

    init(retryDelay: Duration = .seconds(5)) { self.retryDelay = retryDelay }

    func reset() {
        generation += 1
        retry?.cancel()
        retry = nil
        waiting.removeAll()
        pictures.removeAll()
        failed.removeAll()
    }

    /// A disk can come back at the same path. Give all misses one wake-up,
    /// then let the next draw retry just the pictures still in sight.
    private func missed(_ frame: Frame) {
        failed.insert(frame)
        guard retry == nil else { return }
        retry = Task { [weak self, retryDelay] in
            do { try await Task.sleep(for: retryDelay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            retry = nil
            failed.removeAll()
            changed?()
        }
    }

    func picture(_ card: PlanCard, owner: MainWindowController) -> NSImage? {
        let take = card.takes.first { $0.suggested == nil } ?? (card.suggested != nil ? card.takes.first : nil)
        let asset = take.flatMap { try? owner.project?.asset($0.asset) }
        let frame: Frame
        if let ref = card.reference { frame = Frame(path: ref, fingerprint: "", start: nil) }
        else if let asset, asset.info.video != nil, asset.layer == nil {
            frame = Frame(path: asset.path, fingerprint: asset.fingerprint, start: asset.isImage ? nil : take?.from)
        } else { return nil }
        if let image = pictures[frame] { return image }
        guard !failed.contains(frame), waiting.count < 4, waiting.insert(frame).inserted else { return nil }
        let package = owner.window?.representedURL
        Task { [weak self, generation] in
            let image = await Task.detached(priority: .utility) {
                let path = card.reference ?? asset?.here(package: package, small: true).path ?? frame.path
                return await Self.read(path, frame.start)
            }.value
            guard let self, generation == self.generation else { return }
            waiting.remove(frame)
            if let image {
                if pictures.count >= 96, let key = pictures.keys.first { pictures[key] = nil }
                pictures[frame] = NSImage(cgImage: image, size: .zero)
            } else { missed(frame) }
            changed?()
        }
        return nil
    }

    nonisolated private static func read(_ path: String, _ start: Time?) async -> CGImage? {
        guard !Disks.isLeaving(path) else { return nil }
        let url = URL(fileURLWithPath: path)
        if let start {
            let reader = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            reader.appliesPreferredTrackTransform = true
            reader.maximumSize = CGSize(width: 660, height: 660)
            reader.requestedTimeToleranceBefore = .zero
            reader.requestedTimeToleranceAfter = .zero
            return try? await reader.image(at: CMTime(value: start.ticks, timescale: CMTimeScale(Time.ticksPerSecond))).image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 660] as CFDictionary)
    }
}

extension NSImage {
    func planFrame(in rect: NSRect) {
        let factor = min(size.width / rect.width, size.height / rect.height)
        let w = rect.width * factor, h = rect.height * factor
        let crop = NSRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
        draw(in: rect, from: crop, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
