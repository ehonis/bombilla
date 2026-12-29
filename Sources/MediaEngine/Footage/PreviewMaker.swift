import AVFoundation
import EditorCore
import EditorKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Makes the small stand-in for a file (see `Previews`): the same frames at
/// the same times, in the same colours and the same way up, with a keyframe
/// twice a second and no frame that needs a later one, so it scrubs well.
public enum PreviewMaker {
    /// Longest side of a picture's preview.
    static let pictureSize = 2048

    /// Writes the preview of `a` (its file read at `a.path`) to `to`.
    public static func make(_ a: MediaAsset, to: URL, settings s: UserSettings.FootageSettings,
                            progress: @escaping @Sendable (Double) async throws -> Void = { _ in }) async throws {
        let fm = FileManager.default, from = URL(fileURLWithPath: a.path)
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = to.deletingLastPathComponent().appendingPathComponent(".new-\(UUID().uuidString).\(to.pathExtension)")
        do {
            if a.kind == .image { try picture(from, to: tmp) }
            else if try await worthMaking(a, from, s) { try await movie(from, to: tmp, a, s, progress) }
            // A small file is its own preview; so is one with transparency, which a preview would lose.
            else { try fm.copyItem(at: from, to: tmp) }
            _ = try? fm.removeItem(at: to)
            try fm.moveItem(at: tmp, to: to)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Makes the previews that are not in `folder` yet, a few at a time.
    /// Returns what went wrong with those that failed; the rest are there.
    static func makeAll(_ assets: [MediaAsset], in folder: URL, settings s: UserSettings.FootageSettings,
                        progress: @escaping @Sendable (Double, String) async throws -> Void) async -> [EntityID: String] {
        let missing = assets.map { ($0, folder.appendingPathComponent(Previews.name($0.path, fingerprint: $0.fingerprint, picture: $0.kind == .image))) }
            .filter { !FileManager.default.fileExists(atPath: $0.1.path) }
        guard !missing.isEmpty else { return [:] }
        // Weighed by length: one long clip is most of the work.
        let weights = missing.map { min(36_000, max(1, $0.0.info.duration.seconds)) }, total = weights.reduce(0, +)
        let parts = Parts(missing.count)
        return await withTaskGroup(of: (EntityID, String?).self) { group in
            var next = 0, out: [EntityID: String] = [:]
            func launch() {
                let i = next, (a, to) = missing[i]
                next += 1
                group.addTask {
                    do {
                        try await make(a, to: to, settings: s) { f in
                            let sum = await parts.set(i, f * weights[i])
                            try await progress(sum / total, "preview of \(a.name)")
                        }
                        _ = await parts.set(i, weights[i])
                        return (a.id, nil)
                    } catch { return (a.id, (error as? EditorError)?.message ?? error.localizedDescription) }
                }
            }
            for _ in 0..<min(max(1, s.parallel), missing.count) { launch() }
            while let (id, why) = await group.next() {
                if let why { out[id] = why }
                if next < missing.count, !Task.isCancelled { launch() }
            }
            return out
        }
    }

    private actor Parts {
        var done: [Double]
        init(_ n: Int) { done = Array(repeating: 0, count: n) }
        func set(_ i: Int, _ v: Double) -> Double { done[i] = v; return done.reduce(0, +) }
    }

    private static func worthMaking(_ a: MediaAsset, _ url: URL, _ s: UserSettings.FootageSettings) async throws -> Bool {
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let mbps = Double(bytes) * 8 / 1e6 / max(0.1, a.info.duration.seconds)
        guard let v = a.info.video else { return mbps > 0.5 }
        if ["ap4h", "ap4x", "muxa"].contains(v.codec) { return false }
        return max(v.width, v.height) > s.previewSize || mbps > s.previewMbps * 1.5
    }

    private static func picture(_ from: URL, to: URL) throws {
        guard let src = CGImageSourceCreateWithURL(from as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pictureSize] as CFDictionary),
              let out = CGImageDestinationCreateWithURL(to as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw EditorError(.io, "cannot read the picture \(from.lastPathComponent)")
        }
        CGImageDestinationAddImage(out, img, nil)
        guard CGImageDestinationFinalize(out) else { throw EditorError(.io, "cannot write \(to.path)") }
    }

    private static func movie(_ from: URL, to: URL, _ a: MediaAsset, _ s: UserSettings.FootageSettings,
                              _ progress: @escaping @Sendable (Double) async throws -> Void) async throws {
        let asset = AVURLAsset(url: from, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let video = try await asset.loadTracks(withMediaType: .video).first, audio = try await asset.loadTracks(withMediaType: .audio).first
        let reader = try AVAssetReader(asset: asset), writer = try AVAssetWriter(outputURL: to, fileType: .mov)
        var pumps: [Pump] = []
        var end = CMTime.zero
        if let video {
            let p = try await picturePump(video, a, s, writer)
            reader.add(p.output)
            writer.add(p.input)
            pumps.append(p)
            end = try await video.load(.timeRange).end
        }
        if let audio {
            let p = try await soundPump(audio)
            if reader.canAdd(p.output), writer.canAdd(p.input) {
                reader.add(p.output)
                writer.add(p.input)
                pumps.append(p)
                end = CMTimeMaximum(end, try await audio.load(.timeRange).end)
            }
        }
        guard !pumps.isEmpty, reader.startReading() else { throw reader.error ?? EditorError(.io, "cannot read \(from.lastPathComponent)") }
        guard writer.startWriting() else { throw writer.error ?? EditorError(.io, "cannot write the preview of \(from.lastPathComponent)") }
        writer.startSession(atSourceTime: .zero)
        let length = max(0.001, end.seconds), all = Unchecked(pumps), io = Unchecked((reader, writer)), stop = Flag()
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for i in all.value.indices { group.addTask { await all.value[i].run(until: stop) } }
                group.addTask {
                    // The pumps report through their last time; asked for now and then.
                    while all.value.contains(where: { !$0.done.isSet }) {
                        try await progress(min(1, (all.value.map(\.at.value).max() ?? 0) / length))
                        try await Task.sleep(for: .milliseconds(200))
                    }
                }
                do { try await group.waitForAll() } catch { stop.set(); throw error }
            }
        } onCancel: { stop.set() }
        if stop.isSet {
            io.value.0.cancelReading()
            io.value.1.cancelWriting()
            throw CancellationError()
        }
        guard io.value.0.status == .completed else {
            io.value.1.cancelWriting()
            throw EditorError(.io, "\(from.lastPathComponent) cannot be read to its end: \(io.value.0.error?.localizedDescription ?? "damaged")")
        }
        io.value.1.endSession(atSourceTime: end)
        await io.value.1.finishWriting()
        guard io.value.1.status == .completed else { throw EditorError(.io, "the preview of \(from.lastPathComponent) failed: \(io.value.1.error?.localizedDescription ?? "")") }
    }

    private static func picturePump(_ t: AVAssetTrack, _ a: MediaAsset, _ s: UserSettings.FootageSettings, _ writer: AVAssetWriter) async throws -> Pump {
        let (size, turn, scale, formats) = try await t.load(.naturalSize, .preferredTransform, .naturalTimeScale, .formatDescriptions)
        let deep = (a.info.video?.bitDepth ?? 8) > 8
        let output = AVAssetReaderTrackOutput(track: t, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: deep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        output.alwaysCopiesSampleData = false
        let k = min(1, Double(s.previewSize) / max(size.width, size.height))
        let even = { (x: CGFloat) in max(2, Int((x * k / 2).rounded()) * 2) }
        let w = even(size.width), h = even(size.height)
        var out: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(s.previewMbps * 1e6), AVVideoMaxKeyFrameIntervalDurationKey: 0.5, AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: (deep ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String,
                kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String: true,
            ] as [String: Any],
        ]
        // Tagged as the original is, so a grade on it is right for both.
        let ext = formats.first.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] } ?? [:]
        if let p = ext[kCMFormatDescriptionExtension_ColorPrimaries as String], let f = ext[kCMFormatDescriptionExtension_TransferFunction as String],
           let m = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] {
            var tagged = out
            tagged[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: p, AVVideoTransferFunctionKey: f, AVVideoYCbCrMatrixKey: m]
            if writer.canApply(outputSettings: tagged, forMediaType: .video) { out = tagged }
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: out)
        // Stored the way the camera held it, like the original.
        input.transform = CGAffineTransform(a: turn.a, b: turn.b, c: turn.c, d: turn.d, tx: turn.tx * CGFloat(w) / size.width, ty: turn.ty * CGFloat(h) / size.height)
        input.mediaTimeScale = scale
        return Pump(input, output)
    }

    private static func soundPump(_ t: AVAssetTrack) async throws -> Pump {
        let format = try await t.load(.formatDescriptions).first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let channels = min(2, max(1, Int(format?.mChannelsPerFrame ?? 2))), rate = min(48_000, max(8000, format?.mSampleRate ?? 48_000))
        let output = AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: channels, AVSampleRateKey: rate,
                                                                        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: channels, AVSampleRateKey: rate,
                                                                          AVEncoderBitRateKey: min(rate >= 44_100 ? 160_000 : 48_000, 96_000 * channels)])
        return Pump(input, output)
    }

    /// Moves samples from a reader to a writer on a queue of its own.
    private final class Pump: @unchecked Sendable {
        let input: AVAssetWriterInput, output: AVAssetReaderTrackOutput
        let at = Value(), done = Flag()

        init(_ i: AVAssetWriterInput, _ o: AVAssetReaderTrackOutput) {
            (input, output) = (i, o)
            i.expectsMediaDataInRealTime = false
        }

        func run(until stop: Flag) async {
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                input.requestMediaDataWhenReady(on: DispatchQueue(label: "bombilla.preview")) { [self] in
                    while input.isReadyForMoreMediaData, !done.isSet {
                        if !stop.isSet, let b = output.copyNextSampleBuffer() {
                            at.value = CMSampleBufferGetPresentationTimeStamp(b).seconds
                            if input.append(b) { continue }
                        }
                        done.set()
                        input.markAsFinished()
                        k.resume()
                    }
                }
            }
        }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isSet: Bool { lock.withLock { on } }
        func set() { lock.withLock { on = true } }
    }

    final class Value: @unchecked Sendable {
        private let lock = NSLock()
        private var v = 0.0
        var value: Double { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
    }
}
