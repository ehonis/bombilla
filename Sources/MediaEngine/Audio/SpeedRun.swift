import AVFoundation
import CryptoKit
import EditorCore
import EditorKit
import Foundation

/// A stretch of a file heard at another speed, which gets a sound file of its
/// own. Clips that carry on from each other at one speed (a split) are one
/// run, so a cut changes no sound and makes no file.
struct SpeedRun: Hashable, Sendable {
    var path: String
    /// The file as it is there now: a project may remember an older one.
    var stamp: String
    /// As many as AVFoundation would give, up to two: made stereo, one
    /// channel would measure 3 LU louder than the same clip at its own speed.
    var channels: Int
    var sourceStart: Time
    var sourceDuration: Time
    var duration: Time

    /// Changes with anything that changes the samples. The stretcher is part
    /// of macOS, so its version counts as well.
    static let version: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "stretch-2|\(v.majorVersion).\(v.minorVersion)"
    }()

    var speed: Double { Double(sourceDuration.ticks) / Double(duration.ticks) }
    var key: String {
        let all = "\(Self.version)|\(path)|\(stamp)|\(channels)|\(sourceStart.ticks)|\(sourceDuration.ticks)|\(duration.ticks)"
        return SHA256.hash(data: Data(all.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// How many samples its file has: its length, and a little more at the
    /// end that no clip reaches.
    var frames: Int { Int((duration.seconds * PitchStretcher.rate).rounded(.up)) + 4_800 }
    /// Without the file's header.
    var bytes: Int { frames * 4 * channels }

    /// Whether a file is this run's, whole: a shorter one would end the sound
    /// early without a word. A header takes 4 KB.
    func isHeld(by url: URL) -> Bool {
        guard let s = FileStamp(url.path) else { return false }
        return Int(s.size) >= bytes && Int(s.size) < bytes + 65_536
    }

    /// Where in its run a clip's sound starts.
    struct Place { var run: SpeedRun, offset: Time }

    /// The runs of a track's clips, by clip. Muted clips have none, and
    /// neither has a speed the stretcher cannot do (a held frame, say).
    static func places(_ clips: [Clip], file: (EntityID) -> (path: String, stamp: String, channels: Int)?) -> [EntityID: Place] {
        var out: [EntityID: Place] = [:], run: SpeedRun?, members: [(id: EntityID, offset: Time)] = [], last: Clip?
        func close() {
            if let run { for m in members { out[m.id] = Place(run: run, offset: m.offset) } }
            (run, members, last) = (nil, [], nil)
        }
        for c in clips {
            guard c.sourceDuration != c.duration, !c.muted, let f = file(c.asset), c.duration.ticks > 0, PitchStretcher.speeds.contains(c.speed) else { close(); continue }
            if let l = last, var r = run, l.asset == c.asset, l.end == c.start, l.sourceEnd == c.sourceStart {
                let before = r.duration
                r.duration = r.duration + c.duration
                let split = Double(before.ticks) * (Double((r.sourceDuration + c.sourceDuration).ticks) / Double(r.duration.ticks))
                // A split rounds the source to a tick: less than a sample, and no change of speed.
                if abs(split - Double(r.sourceDuration.ticks)) < Double(Time.ticksPerSecond) / PitchStretcher.rate {
                    r.sourceDuration = r.sourceDuration + c.sourceDuration
                    members.append((c.id, before))
                    (run, last) = (r, c)
                    continue
                }
            }
            close()
            run = SpeedRun(path: f.path, stamp: f.stamp, channels: f.channels, sourceStart: c.sourceStart, sourceDuration: c.sourceDuration, duration: c.duration)
            (members, last) = ([(c.id, .zero)], c)
        }
        close()
        return out
    }

    // MARK: making its file

    /// Writes the run's sound as 48 kHz float. Before and after the run the
    /// stretcher is given silence: sound that was cut away must not be heard
    /// at the edges, which it would be, as the unit looks some 20 ms around.
    func write(to url: URL) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EditorError(.io, "\(path) has no sound") }
        let rate = PitchStretcher.rate
        let from = Time(ticks: sourceStart.ticks - Int64((Double(PitchStretcher.lead) * speed / rate * Double(Time.ticksPerSecond)).rounded()))
        let has = try await track.load(.timeRange)
        let a = Time.max(sourceStart, time(has.start)), b = Time.min(sourceEnd, time(has.end))
        var source: ClipSound?
        if b > a {
            let plain = AVMutableComposition()
            let ct = plain.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            try ct.insertTimeRange(CMTimeRange(start: cm(a), end: cm(b)), of: track, at: .zero)
            source = try ClipSound(try await AudioReader.open(plain), after: Int(((a - from).seconds * rate).rounded()))
        }
        try stretch(source, to: url)
    }

    private var sourceEnd: Time { sourceStart + sourceDuration }

    private func stretch(_ source: ClipSound?, to url: URL) throws {
        defer { source?.close() }
        let format = AVAudioFormat(standardFormatWithSampleRate: PitchStretcher.rate, channels: AVAudioChannelCount(channels))!
        let stretcher = try PitchStretcher(speed: speed, format: format) { into, frames in try source?.next(into, frames) }
        func saved<T>(_ work: () throws -> T) throws -> T {
            do { return try work() } catch { throw SoundFailure.saving(error, in: url.deletingLastPathComponent(), needs: bytes) }
        }
        let file = try saved { try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false) }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)!
        var skip = PitchStretcher.lead
        var left = frames
        while left > 0 {
            try Task.checkCancellation()
            try stretcher.fill(buffer)
            let n = Int(buffer.frameLength), drop = min(skip, n), keep = min(left, n - drop)
            skip -= drop
            guard keep > 0 else { continue }
            if drop > 0 { for c in 0..<Int(format.channelCount) { memmove(buffer.floatChannelData![c], buffer.floatChannelData![c] + drop, keep * 4) } }
            buffer.frameLength = AVAudioFrameCount(keep)
            try saved { try file.write(from: buffer) }
            left -= keep
        }
    }
}

/// Sound read as it is asked for, a channel at a time, with silence before and after it.
private final class ClipSound {
    let channels: Int
    private let reader: AVAssetReader
    private let out: AVAssetReaderOutput
    private var samples: [Float] = []
    /// First sample of `samples`, and the next one to hand over, in frames.
    private var start = 0, at: Int
    private var ended = false

    init(_ open: AudioReader.Open, after silence: Int) throws {
        at = -silence
        (reader, out, channels) = (open.reader, open.out, open.channels)
        guard reader.startReading() else { throw reader.error ?? EditorError(.io, "cannot read sound") }
    }

    func close() { reader.cancelReading() }

    func next(_ into: UnsafeMutableAudioBufferListPointer, _ frames: Int) throws {
        var done = 0
        while done < frames {
            let have = start + samples.count / channels
            if at >= have {
                guard !ended, try read() else { break }
                continue
            }
            if at < start {
                let n = min(start - at, frames - done)
                at += n
                done += n
                continue
            }
            let n = min(have - at, frames - done), first = (at - start) * channels
            for (c, b) in into.enumerated() {
                let p = b.mData!.assumingMemoryBound(to: Float.self) + done, c = min(c, channels - 1)
                for i in 0..<n { p[i] = samples[first + i * channels + c] }
            }
            at += n
            done += n
        }
        at += frames - done
    }

    private func read() throws -> Bool {
        guard let sb = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sb) else {
            ended = true
            if reader.status == .failed { throw reader.error ?? EditorError(.io, "cannot read sound") }
            return false
        }
        let n = CMBlockBufferGetDataLength(block) / 4
        samples = [Float](repeating: 0, count: n)
        _ = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!) }
        start = Int((CMSampleBufferGetPresentationTimeStamp(sb).seconds * AudioReader.rate).rounded())
        return true
    }
}
