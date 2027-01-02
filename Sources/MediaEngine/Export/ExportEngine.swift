import AVFoundation
import CryptoKit
import EditorCore
import EditorKit
import Foundation
import VideoToolbox

/// Exports a project (architecture section 14).
///
/// The timeline is cut into segments of a few seconds. Each segment is
/// rendered through the same compositor as the player, encoded on its own
/// (so it starts with a keyframe) and kept in a cache under a hash of
/// everything that affects its frames. Segments already in the cache are not
/// rendered again: an interrupted export continues where it stopped and
/// after an edit only changed segments are rendered. The audio is
/// rendered in one pass, and the segments and the audio are joined into the
/// output without re-encoding.
public enum ExportEngine {
    public struct Report: Codable, Sendable {
        public var path: String
        public var preset: ExportPreset
        public var width: Int
        public var height: Int
        public var frameRate: Int
        public var dynamicRange: String
        public var duration: Double
        public var frames: Int
        public var segments: Int
        public var rendered: Int
        public var reused: Int
        public var renderSeconds: Double
        public var totalSeconds: Double
        public var projectRevision: Int
        /// What to look at before showing the file to anyone.
        public var warnings: [String]?
        /// The Mac it was rendered on, when not this one.
        public var on: String?
        /// Tells the finished file from any other at its path (`Editor.mark`), as it was put there.
        public var mark: String?
    }

    struct Segment: Sendable {
        var index: Int
        var number: Int { index + 1 }
        var start: Time
        var end: Time
        var frames: Int
        var hash: String
        var url: URL
    }

    /// Where segments of a project are kept.
    public static func cacheFolder(project: EntityID) -> URL {
        cacheRoot.appendingPathComponent(project.raw, isDirectory: true)
    }

    public static var cacheRoot: URL {
        Caches.folder("export")
    }

    /// Changes whenever the way frames are rendered or encoded changes, so
    /// old cached segments are not reused.
    static let engineVersion = "export-5"

    public static func run(project source: Project, revision: Int, preset: ExportPreset, options: ExportOptions,
                           to output: URL, media: MediaContext, cacheFolder: URL? = nil,
                           progress: @escaping @Sendable (_ done: Int, _ total: Int, _ message: String) async throws -> Void) async throws -> Report {
        let t0 = Date()
        let issues = preset.problems()
        guard issues.isEmpty else { throw EditorError.invalid("export settings: " + issues.joined(separator: "; ")) }
        // Footage is read where it is on this Mac.
        var p = source.here(package: await media.editor.session?.url)
        p.settings = preset.settings(for: source.settings)
        guard p.duration.ticks > 0 else { throw EditorError.invalid("the timeline is empty") }
        if !p.luts.isEmpty {
            guard let package = await media.editor.session?.url else { throw EditorError(.conflict, "the project was closed") }
            try p.checkLUTs(package: package)
        }
        // HyperFrames compositions in use: render what is missing first, and
        // let their slice hashes stand for their content in the segment hashes.
        var hfDigest: [EntityID: String] = [:]
        let used = Set(p.tracks.flatMap { $0.clips.map(\.asset) })
        for a in p.media where a.isHyperFrames && used.contains(a.id) {
            guard let package = await media.editor.session?.url else { break }
            try media.editor.checkMayRun(a, package: package)
            let c = try HyperFramesHost.composition(a, package: package)
            _ = try await media.hyperframes.render(c, project: p.id) { done, total, _ in
                try await progress(0, 1, "HyperFrames \(a.name): slice \(done) of \(total) rendered")
            }
            hfDigest[a.id] = try await media.hyperframes.slices(c, project: p.id).map(\.hash).joined(separator: ",")
        }
        // Code layers in use, the same way.
        if p.media.contains(where: { $0.layer != nil && used.contains($0.id) }) {
            guard let package = await media.editor.session?.url else { throw EditorError(.conflict, "the project was closed") }
            try await media.layers.finish(p, package: package) { done, total, name in
                try await progress(0, 1, "layer \(name): piece \(done) of \(total) rendered")
            }
            for a in p.media where used.contains(a.id) {
                guard let layer = a.layer else { continue }
                hfDigest[a.id] = layer.isNative ? LayerHost.digest(a, params: layer.params)
                    : await media.layers.pieces(a, in: p, package: package).map(\.hash).joined(separator: ",")
            }
        }
        // Person mattes of footage in use: make the chunks the timeline shows,
        // and let their hashes stand for them in the segment hashes.
        var matteDigest: [EntityID: [(start: Double, end: Double, hash: String)]] = [:]
        let matteSettings = media.editor.settings.current.matte
        for a in p.media where a.matte != nil && used.contains(a.id) {
            let package = await media.editor.session?.url
            let needed = MatteStore.needed(p, asset: a.id, chunkSeconds: matteSettings.chunkSeconds)
            _ = try await media.mattes.generate(a, package: package, only: needed) { done, total, _ in
                try await progress(0, 1, "matte of \(a.name): chunk \(done) of \(total) made")
            }
            matteDigest[a.id] = try await media.mattes.chunks(a, package: package).map { ($0.start, $0.end, $0.hash) }
        }
        let built = try await media.composition(for: p)
        let fps = p.settings.frameRate
        let frame = fps.frameDuration
        // A clip at 0 s with no room for its lead-in: the picture comes from
        // the timeline built later, where it has. The sound needs none.
        let picture = built.preroll?.built ?? built
        let preroll = built.preroll?.shift ?? .zero
        let totalFrames = Int((Double(p.duration.ticks) / Double(frame.ticks)).rounded())
        let segFrames = max(1, Int((options.segmentSeconds * Double(fps.fps)).rounded()))
        let folder = cacheFolder ?? Self.cacheFolder(project: p.id)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("tmp"), withIntermediateDirectories: true)

        // Plan: segments with their hashes.
        var hasher = SegmentHasher(project: p, preset: preset, hyperframes: hfDigest)
        if options.speedOverQuality { hasher.encoder = Data("speedOverQuality".utf8) }
        hasher.mattes = matteDigest
        if !matteDigest.isEmpty || !hfDigest.isEmpty {
            // In one order: a run of the program must name them as the last one did.
            let enc = JSONEncoder()
            enc.outputFormatting = .sortedKeys
            hasher.matteSettings = try enc.encode(matteSettings)
        }
        var segments: [Segment] = []
        var first = 0
        while first < totalFrames {
            let n = min(segFrames, totalFrames - first)
            let start = Time(ticks: frame.ticks * Int64(first)), end = Time(ticks: frame.ticks * Int64(first + n))
            let h = hasher.hash(start: start, end: end)
            segments.append(Segment(index: segments.count, start: start, end: end, frames: n, hash: h,
                                    url: folder.appendingPathComponent(h + ".mov")))
            first += n
        }
        let missing = segments.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
        let reused = segments.count - missing.count
        try await progress(reused, segments.count, "\(reused) of \(segments.count) segments already rendered")

        // Render what is missing, a few at a time.
        let renderStart = Date()
        let settings = Unchecked(videoSettings(preset, p.settings, speedOverQuality: options.speedOverQuality))
        let parallel = max(1, options.parallelSegments)
        let counter = Counter(reused)
        let total = segments.count
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            func launch() {
                let s = missing[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    let tmp = folder.appendingPathComponent("tmp/\(UUID().uuidString).mov")
                    let n = try await renderSegmentWithRetry(picture, s, offset: preroll, settings: settings.value, to: tmp,
                                                             stallLimit: max(0.01, options.stallSeconds))
                    guard n == s.frames else {
                        throw EditorError(.io, "segment \(s.number) gave \(n) frames instead of \(s.frames)")
                    }
                    try FileManager.default.moveItem(at: tmp, to: s.url)
                    let done = await counter.add()
                    try await progress(done, total, "segment \(s.number) of \(total) rendered")
                }
            }
            for _ in 0..<min(parallel, missing.count) { launch() }
            do {
                while try await group.next() != nil {
                    if next < missing.count { launch() }
                }
            } catch {
                throw await segmentFailure(error, cancelling: &group)
            }
        }
        let renderSeconds = Date().timeIntervalSince(renderStart)
        try Task.checkCancellation()

        // Audio in one pass, then the join.
        try await progress(segments.count, segments.count, "rendering the sound")
        let audioURL: URL? = try await renderAudio(built, preset, to: folder.appendingPathComponent("tmp/\(UUID().uuidString).\(preset.audioCodec == .pcm ? "caf" : "m4a")"))
        defer { if let audioURL { try? FileManager.default.removeItem(at: audioURL) } }
        try await progress(segments.count, segments.count, "joining")
        try await join(segments.map(\.url), audio: audioURL, duration: Time(ticks: frame.ticks * Int64(totalFrames)),
                       container: preset.container, to: output)

        return Report(path: output.path, preset: preset, width: p.settings.width, height: p.settings.height,
                      frameRate: fps.fps, dynamicRange: p.settings.dynamicRange.rawValue,
                      duration: Double(totalFrames) / Double(fps.fps), frames: totalFrames,
                      segments: segments.count, rendered: missing.count, reused: reused,
                      renderSeconds: renderSeconds, totalSeconds: Date().timeIntervalSince(t0), projectRevision: revision)
    }

    private actor Counter {
        var value: Int
        init(_ v: Int) { value = v }
        func add() -> Int { value += 1; return value }
    }

    // MARK: encoding settings

    static func color(_ range: DynamicRange) -> [String: Any] {
        range == .hlg ? [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
        ] : [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }

    static func videoSettings(_ preset: ExportPreset, _ s: ProjectSettings, speedOverQuality: Bool = false) -> [String: Any] {
        var out: [String: Any] = [
            AVVideoWidthKey: s.width, AVVideoHeightKey: s.height,
            AVVideoColorPropertiesKey: color(s.dynamicRange),
        ]
        let bitrate = Int((preset.videoBitrateMbps ?? ExportPreset.usualMbps) * 1_000_000)
        switch preset.videoCodec {
        case .hevc:
            out[AVVideoCodecKey] = AVVideoCodecType.hevc
            out[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: s.frameRate.fps,
                AVVideoMaxKeyFrameIntervalKey: s.frameRate.fps,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String: speedOverQuality,
            ] as [String: Any]
        case .h264:
            out[AVVideoCodecKey] = AVVideoCodecType.h264
            out[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: s.frameRate.fps,
                AVVideoMaxKeyFrameIntervalKey: s.frameRate.fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String: speedOverQuality,
            ] as [String: Any]
        case .prores422hq:
            out[AVVideoCodecKey] = AVVideoCodecType.proRes422HQ
        case .prores4444:
            out[AVVideoCodecKey] = AVVideoCodecType.proRes4444
        }
        return out
    }

    // MARK: video

    /// Renders and encodes one segment from a composition whose timeline
    /// is `offset` later than the project's. Reading starts where in-order
    /// decoding is safe (see DecodeStart) and frames before the segment are
    /// dropped. Returns the number of frames written.
    /// A segment whose reader takes longer than `ExportOptions.stallSeconds`
    /// for one frame is read again from earlier. AVFoundation can wait
    /// forever for a frame it cannot decode from where reading started
    /// (open-GOP video in a strongly slowed clip, measured); reading from a
    /// few seconds before gets past it.
    struct Stalled: Error {}

    /// Renders a segment; if reading stalls, again from 4 s earlier, then
    /// from the start of the timeline. `firstLimit`, for tests, replaces the
    /// stall limit of the first attempt.
    static func renderSegmentWithRetry(_ built: BuiltComposition, _ s: Segment, offset: Time = .zero,
                                       settings: [String: Any], to url: URL, stallLimit: Double,
                                       firstLimit: Double? = nil) async throws -> Int {
        let starts: [Time?] = [nil, Time.max(.zero, s.start + offset - Time(seconds: 4)), .zero]
        for (i, from) in starts.enumerated() {
            do {
                return try await renderSegment(built, s, offset: offset, settings: settings, to: url, readFrom: from,
                                               stallLimit: i == 0 ? firstLimit ?? stallLimit : stallLimit)
            } catch is Stalled {
                continue
            }
        }
        throw EditorError(.io, "segment \(s.number) could not be read: no frame came for \(stallLimit) s, even reading from the start of the timeline. Raise export.stallSeconds in the settings if the machine is just slow.")
    }

    typealias AppendFrame = @Sendable (AVAssetWriterInputPixelBufferAdaptor, CVPixelBuffer, CMTime, AVAssetWriter) -> Bool

    static func renderSegment(_ built: BuiltComposition, _ s: Segment, offset: Time = .zero, settings: [String: Any], to url: URL,
                              readFrom earlier: Time? = nil, stallLimit: Double,
                              append: AppendFrame = { adaptor, buffer, time, _ in adaptor.append(buffer, withPresentationTime: time) }) async throws -> Int {
        let reader = try AVAssetReader(asset: built.composition)
        let tracks = try await built.composition.loadTracks(withMediaType: .video)
        // Starting a composition reader without video raises an Objective-C exception.
        guard !tracks.isEmpty, let video = built.videoComposition else {
            throw EditorError(.io, "Cannot render segment \(s.number). Show a picture track and try again.")
        }
        let out = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf])
        out.videoComposition = video
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw EditorError(.io, "Cannot read the picture for segment \(s.number).") }
        reader.add(out)
        let readFrom = built.safeStart(earlier ?? (s.start + offset))
        reader.timeRange = CMTimeRange(start: cm(readFrom), end: cm(s.end + offset))

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Finish cleanup before a stalled read can be retried at the same URL.
        // The abandoned reader's queue never owns the writer or its file.
        var finished = false
        defer {
            if !finished {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: url)
            }
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard reader.startReading() else { throw EditorError(.io, "cannot read the timeline: \(reader.error?.localizedDescription ?? "")") }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw writerError(segment: s.number, step: .start, status: writer.status, error: writer.error)
        }
        writer.startSession(atSourceTime: cm(s.start))

        let state = Unchecked(SegmentState())
        let guarded = GuardedReader(reader, out)
        let box = Unchecked((guarded, writer, input, adaptor))
        let startTime = cm(s.start + offset), endTime = cm(s.end + offset), shift = cm(offset)
        let half = CMTime(value: 1, timescale: 240_000 / max(1, Int32(built.frameRate.frameDuration.ticks / 2)))
        // The watchdog: a single read longer than `stallLimit` is given up.
        // It never touches the reader itself (see GuardedReader).
        let watchdog = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(0.0001, min(1, stallLimit / 4)) * 1e9))
                if guarded.abandonIfStalled(after: stallLimit) { return }
            }
        }
        defer { watchdog.cancel() }
        do {
            try await Self.pumpVideo(box, segment: s.number, state: state, from: startTime, to: endTime, half: half, shift: shift, append: append)
        } catch {
            if !(error is Stalled) { guarded.cancel() }
            if error is CancellationError, writer.status == .failed {
                throw writerError(segment: s.number, step: .frame(state.value.frames + 1), status: writer.status, error: writer.error)
            }
            throw error
        }
        writer.endSession(atSourceTime: endTime)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writerError(segment: s.number, step: .finish, status: writer.status, error: writer.error)
        }
        finished = true
        return state.value.frames
    }

    typealias VideoPipe = Unchecked<(GuardedReader, AVAssetWriter, AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor)>

    /// Feeds a segment's frames to the encoder: a plain loop that waits a
    /// moment whenever the encoder is full. AVFoundation's callback
    /// (requestMediaDataWhenReady) is not used: in a release build Swift
    /// treats that closure as main-actor code and traps when AVFoundation
    /// runs it on its own queue (found exporting from the app and bombilla).
    static func pumpVideo(_ box: VideoPipe, segment: Int, state: Unchecked<SegmentState>, from startTime: CMTime, to endTime: CMTime,
                          half: CMTime, shift: CMTime, append: AppendFrame) async throws {
        let (reader, writer, input, adaptor) = box.value
        func failure() -> EditorError {
            writerError(segment: segment, step: .frame(state.value.frames + 1), status: writer.status, error: writer.error)
        }
        while true {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw failure() }
            let sample = try await reader.next()
            try Task.checkCancellation()
            // Reading can take long enough for the writer to fail or fill up.
            // Keep this frame until the input will take it.
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw failure() }
                try await Task.sleep(nanoseconds: 500_000)
            }
            guard writer.status == .writing else { throw failure() }
            guard let sb = sample, let pb = CMSampleBufferGetImageBuffer(sb) else {
                input.markAsFinished()
                return
            }
            let t = CMSampleBufferGetPresentationTimeStamp(sb)
            // Frames before the segment come from the in-order lead; skip them.
            if t < startTime - half || t >= endTime - half { continue }
            guard append(adaptor, pb, t - shift, writer) else { throw failure() }
            state.value.frames += 1
        }
    }

    /// The sound goes into the cache before the join, so a full disk there is the same as in a segment.
    static func soundError(_ error: Error?) -> EditorError {
        if let error, isOutOfSpace(error) { return cacheFull }
        return EditorError(.io, "sound not written: \(error?.localizedDescription ?? "The writer gave no error.")")
    }

    /// The sound's counterpart of `pumpVideo`.
    static func pumpAudio(_ box: Unchecked<(AVAssetReader, AVAssetReaderAudioMixOutput, AVAssetWriterInput, AVAssetWriter)>,
                          append: @Sendable (AVAssetWriterInput, CMSampleBuffer) -> Bool) async throws {
        let (reader, out, input, writer) = box.value
        while true {
            try Task.checkCancellation()
            // A writer that stopped never gets ready for more.
            guard writer.status == .writing else { throw soundError(writer.error) }
            guard input.isReadyForMoreMediaData else { try await Task.sleep(nanoseconds: 500_000); continue }
            guard let sb = out.copyNextSampleBuffer() else {
                input.markAsFinished()
                if reader.status == .failed { throw reader.error ?? EditorError(.io, "reading sound failed") }
                return
            }
            guard append(input, sb) else { throw soundError(writer.error) }
        }
    }

    final class SegmentState: @unchecked Sendable {
        var frames = 0
    }

    /// Reads one output on a serial queue of its own, so every call into the
    /// reader (copyNextSampleBuffer, cancelReading, status) runs on that
    /// queue, one after another. AVFoundation forbids cancelReading while
    /// copyNextSampleBuffer runs (AVAssetReader.h); a watchdog that cancelled
    /// from another thread crashed inside the read. A read that takes longer
    /// than the stall limit is given up instead: `next` throws `Stalled`, the
    /// queue cancels the reader once that read returns, and if it never does,
    /// the queue's thread and the reader stay parked (one per stall).
    final class GuardedReader: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderOutput
        private let queue = DispatchQueue(label: "bombilla.export.read")
        private let lock = NSLock()
        private var pending: CheckedContinuation<Unchecked<CMSampleBuffer?>, Error>?
        private var since: Date?
        private var abandoned = false

        /// Reads given up, and how many of those have returned since: a
        /// given-up read that never returns keeps its reader's decoder.
        nonisolated(unsafe) private static var counts = (given: 0, returned: 0)
        private static let countLock = NSLock()
        static var givenUp: (given: Int, returned: Int) { countLock.withLock { counts } }

        init(_ reader: AVAssetReader, _ output: AVAssetReaderOutput) {
            self.reader = reader
            self.output = output
        }

        /// The next sample, nil at the end; throws when reading failed or
        /// was given up.
        func next() async throws -> CMSampleBuffer? {
            let got = try await withCheckedThrowingContinuation { (c: CheckedContinuation<Unchecked<CMSampleBuffer?>, Error>) in
                let ok = lock.withLock { () -> Bool in
                    guard !abandoned else { return false }
                    pending = c
                    since = Date()
                    return true
                }
                guard ok else { c.resume(throwing: Stalled()); return }
                queue.async {
                    let sb = self.output.copyNextSampleBuffer()
                    if self.lock.withLock({ self.abandoned }) { Self.countLock.withLock { Self.counts.returned += 1 } }
                    let failed = sb == nil && self.reader.status == .failed ? (self.reader.error ?? EditorError(.io, "reading failed")) : nil
                    let c = self.lock.withLock { () -> CheckedContinuation<Unchecked<CMSampleBuffer?>, Error>? in
                        defer { self.pending = nil; self.since = nil }
                        return self.pending
                    }
                    if let failed { c?.resume(throwing: failed) } else { c?.resume(returning: Unchecked(sb)) }
                }
            }
            return got.value
        }

        /// Gives up a read that has run longer than `limit`: its caller gets
        /// `Stalled`. True when it did.
        func abandonIfStalled(after limit: Double) -> Bool {
            let c = lock.withLock { () -> CheckedContinuation<Unchecked<CMSampleBuffer?>, Error>? in
                guard let s = since, Date().timeIntervalSince(s) > limit else { return nil }
                abandoned = true
                defer { pending = nil; since = nil }
                return pending
            }
            guard let c else { return false }
            Self.countLock.withLock { Self.counts.given += 1 }
            c.resume(throwing: Stalled())
            cancel()
            return true
        }

        /// Stops reading, after any read in progress.
        func cancel() { queue.async { self.reader.cancelReading() } }
    }

    // MARK: audio

    /// The whole timeline's sound in one pass, with gains, fades and speed
    /// as in the player. Nil when the timeline has no sound.
    static func renderAudio(_ built: BuiltComposition, _ preset: ExportPreset, to url: URL,
                            append: @escaping @Sendable (AVAssetWriterInput, CMSampleBuffer) -> Bool = { $0.append($1) }) async throws -> URL? {
        let tracks = try await built.composition.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let reader = try AVAssetReader(asset: built.composition)
        let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false])
        out.audioMix = built.audioMix
        out.audioTimePitchAlgorithm = .spectral
        reader.add(out)
        let settings: [String: Any] = preset.audioCodec == .pcm ? [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ] : [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: preset.audioBitrateKbps * 1000,
        ]
        let writer = try AVAssetWriter(outputURL: url, fileType: preset.audioCodec == .pcm ? .caf : .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        // Stopped, or the disk filled up: a half-made file would take the space the next try needs.
        var finished = false
        defer {
            if !finished {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: url)
            }
        }
        guard reader.startReading() else { throw EditorError(.io, "cannot read the sound: \(reader.error?.localizedDescription ?? "")") }
        guard writer.startWriting() else { throw soundError(writer.error) }
        writer.startSession(atSourceTime: .zero)
        let box = Unchecked((reader, out, input, writer))
        try await MediaReads.sound.run { try await Self.pumpAudio(box, append: append) }
        await writer.finishWriting()
        guard writer.status == .completed else { throw soundError(writer.error) }
        finished = true
        return url
    }

    // MARK: join

    /// Copies the segments and the sound into one file, without re-encoding.
    static func join(_ parts: [URL], audio: URL?, duration: Time, container: ExportPreset.Container, to output: URL) async throws {
        let joined = AVMutableComposition()
        let video = joined.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        var cursor = CMTime.zero
        for url in parts {
            let a = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let t = try await a.loadTracks(withMediaType: .video).first else { throw EditorError(.io, "segment \(url.lastPathComponent) has no picture") }
            let r = try await t.load(.timeRange)
            try video.insertTimeRange(r, of: t, at: cursor)
            cursor = cursor + r.duration
        }
        if let audio {
            let a = AVURLAsset(url: audio, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            if let t = try await a.loadTracks(withMediaType: .audio).first {
                let track = joined.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
                let r = try await t.load(.timeRange)
                try track.insertTimeRange(CMTimeRange(start: r.start, duration: CMTimeMinimum(r.duration, cm(duration))), of: t, at: .zero)
            }
        }
        let tmp = output.deletingLastPathComponent().appendingPathComponent(".bombilla-export-\(UUID().uuidString).\(container.rawValue)")
        guard let session = AVAssetExportSession(asset: joined, presetName: AVAssetExportPresetPassthrough) else {
            throw EditorError(.io, "cannot join the segments")
        }
        // The index in front: Instagram asks for it, and any player on the web starts sooner.
        session.shouldOptimizeForNetworkUse = true
        // Stopped or failed: nothing half-made stays beside the film.
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await session.export(to: tmp, as: container == .mp4 ? .mp4 : .mov)
        try FileManager.default.moveItem(at: tmp, to: output)
    }
}

/// The hash of everything that affects the frames of one stretch of the
/// timeline: output format, and every clip seen in it with its file, look,
/// effects (plug-in code included) and keyframes.
struct SegmentHasher {
    let project: Project
    let preset: ExportPreset
    let base: Data
    let visual: [(track: Track, look: Look?)]
    var effectCode: [String: String] = [:]
    let hyperframes: [EntityID: String]
    /// Matte chunks per footage file (source range and hash).
    var mattes: [EntityID: [(start: Double, end: Double, hash: String)]] = [:]
    /// How mattes are drawn (cut, edge), when any are in use.
    var matteSettings = Data()
    /// Encoder options that change the frames.
    var encoder = Data()

    init(project p: Project, preset: ExportPreset, hyperframes: [EntityID: String] = [:]) {
        project = p
        self.preset = preset
        self.hyperframes = hyperframes
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        var b = Data(ExportEngine.engineVersion.utf8)
        b += (try? enc.encode(p.settings)) ?? Data()
        b += Data("\(preset.videoCodec.rawValue)|\(preset.videoBitrateMbps ?? 0)".utf8)
        base = b
        visual = p.tracks.filter { $0.kind != .audio && !$0.hidden }
            .map { t in (t, t.look.flatMap { id in p.looks.first { $0.id == id } }) }
        for t in p.tracks {
            for c in t.clips {
                for e in c.effects where effectCode[e.effect] == nil {
                    effectCode[e.effect] = Self.code(e.effect)
                }
            }
        }
    }

    static func code(_ id: String) -> String {
        guard let e = EffectCatalog.shared.entry(id) else { return "missing" }
        var d = Data()
        for f in ["manifest.json", "effect.metal"] {
            d += FileManager.default.contents(atPath: e.folder.appendingPathComponent(f).path) ?? Data()
        }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    func hash(start: Time, end: Time) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        var d = base
        d += Data("|\(start.ticks)-\(end.ticks)".utf8)
        d += matteSettings
        d += encoder
        let range = TimeRange(start: start, duration: end - start)
        for (i, v) in visual.enumerated() {
            d += Data("|track\(i)".utf8)
            if let l = v.look { d += (try? enc.encode(l)) ?? Data() }
            for c in v.track.overlapping(range) {
                // What a clip belongs to is not in the picture.
                var shown = c
                (shown.card, shown.anchor) = (nil, nil)
                d += (try? enc.encode(shown)) ?? Data()
                if let h = hyperframes[c.asset] { d += Data("hf:\(h)".utf8) }
                else if let a = project.media.first(where: { $0.id == c.asset }) { d += Data("\(a.fingerprint)|\(a.path)".utf8) }
                if let i = project.media.first(where: { $0.id == c.asset })?.input { d += (try? enc.encode(i)) ?? Data() }
                if let chunks = mattes[c.asset] {
                    // Only the chunks this stretch shows, in source time.
                    let s0 = c.sourceTime(at: Time.max(start, c.start)).seconds, s1 = c.sourceTime(at: Time.min(end, c.end)).seconds
                    for k in chunks where k.start <= s1 && k.end >= s0 { d += Data("matte:\(k.hash)".utf8) }
                }
                if let id = c.look, let l = project.looks.first(where: { $0.id == id }) { d += (try? enc.encode(l)) ?? Data() }
                for v in project.covers(on: c) {
                    // Only where it is in this stretch: moving it elsewhere renders nothing again.
                    let frame = project.settings.frameRate.frameDuration
                    var t = Time.max(start, c.start), places: [Box?] = []
                    while t < Time.min(end, c.end) { places.append(v.box(at: c.sourceTime(at: t))); t = t + frame }
                    guard places.contains(where: { $0 != nil }) else { continue }
                    d += Data(v.color.utf8) + ((try? enc.encode(places)) ?? Data())
                }
                for e in c.effects { d += Data((effectCode[e.effect] ?? "").utf8) }
            }
        }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
}
