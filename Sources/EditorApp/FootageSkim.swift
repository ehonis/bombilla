import AppKit
import AVFoundation
import EditorKit

/// One generator for the current hover. Coalesce moves while a read is
/// running, but always show its result before going on to the latest move.
@MainActor
final class FootageSkim {
    private var wanted: Double?
    private var work: Task<Void, Never>?
    // The loop is the sole reader. Only AVFoundation’s cancellation
    // method can run concurrently with an outstanding image request.
    private final class Reader: @unchecked Sendable {
        let generator: AVAssetImageGenerator
        init(_ path: String) {
            generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 256, height: 256)
        }
    }
    private var reader: Reader?
    var active: Bool { reader != nil }

    func show(_ tile: FootageTile, at seconds: Double, path: String) {
        wanted = seconds
        guard work == nil else { return }
        if reader == nil { reader = Reader(path) }
        guard let reader else { return }
        work = Task {
            var exact = false
            while let seconds = wanted, !Task.isCancelled {
                let t = CMTime(seconds: seconds, preferredTimescale: 60_000)
                let slack = exact ? CMTime.zero : CMTime(seconds: 0.12, preferredTimescale: 600)
                reader.generator.requestedTimeToleranceBefore = slack
                reader.generator.requestedTimeToleranceAfter = slack
                let image = try? await MediaReads.pictures.run { try await reader.generator.image(at: t).image }
                guard !Task.isCancelled else { return }
                if let image {
                    tile.image = image
                    tile.needsDisplay = true
                }
                if wanted == seconds, exact { break }
                if wanted == seconds { try? await Task.sleep(for: .milliseconds(35)) }
                exact = wanted == seconds
            }
            if !Task.isCancelled { work = nil }
        }
    }

    func stop() {
        wanted = nil
        work?.cancel()
        work = nil
        reader?.generator.cancelAllCGImageGeneration()
        reader = nil
    }
}
