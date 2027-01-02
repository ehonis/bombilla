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
    var fingerprint: String
    var sourceStart: Time
    var sourceDuration: Time
    var duration: Time

    /// Changes with anything that changes the samples. The stretcher is part
    /// of macOS, so its version counts as well.
    static let version: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "stretch-1|\(v.majorVersion).\(v.minorVersion)"
    }()

    var speed: Double { Double(sourceDuration.ticks) / Double(duration.ticks) }
    var key: String {
        let all = "\(Self.version)|\(path)|\(fingerprint)|\(sourceStart.ticks)|\(sourceDuration.ticks)|\(duration.ticks)"
        return SHA256.hash(data: Data(all.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Where in its run a clip's sound starts.
    struct Place { var run: SpeedRun, offset: Time }

    /// The runs of a track's clips, by clip. Muted clips have none, and
    /// neither has a speed the stretcher cannot do (a held frame, say).
    static func places(_ clips: [Clip], file: (EntityID) -> (path: String, fingerprint: String)?) -> [EntityID: Place] {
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
            run = SpeedRun(path: f.path, fingerprint: f.fingerprint, sourceStart: c.sourceStart, sourceDuration: c.sourceDuration, duration: c.duration)
            (members, last) = ([(c.id, .zero)], c)
        }
        close()
        return out
    }

    // MARK: making its file

    /// Writes the run's sound: 48 kHz float stereo whatever the source is, as
    /// these files share a composition track, and a little more at the end
    /// that no clip reaches.
    func write(to url: URL) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EditorError(.io, "\(path) has no sound") }
        let lead = PitchStretcher.lead(at: speed), rate = PitchStretcher.rate
        // Real sound before and after, so the run starts and ends as if it were longer.
        let from = Time(ticks: sourceStart.ticks - Int64((Double(lead) * speed / rate * Double(Time.ticksPerSecond)).rounded()))
        let to = sourceEnd + Time(seconds: 0.4 * max(1, speed))
        let has = try await track.load(.timeRange)
        let a = Time.max(.zero, Time.max(from, time(has.start))), b = Time.min(to, time(has.end))
        var source: ClipSound?
        if b > a {
            let plain = AVMutableComposition()
            let ct = plain.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            try ct.insertTimeRange(CMTimeRange(start: cm(a), end: cm(b)), of: track, at: .zero)
            source = try ClipSound(try await AudioReader.open(plain), after: Int(((a - from).seconds * rate).rounded()))
        }
        try stretch(source, lead: lead, to: url)
    }

    private var sourceEnd: Time { sourceStart + sourceDuration }

    private func stretch(_ source: ClipSound?, lead: Int, to url: URL) throws {
        defer { source?.close() }
        let format = AVAudioFormat(standardFormatWithSampleRate: PitchStretcher.rate, channels: 2)!
        let stretcher = try PitchStretcher(speed: speed, format: format) { into, frames in try source?.next(into, frames) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)!
        var skip = lead + PitchStretcher.lag(at: speed)
        var left = Int((duration.seconds * PitchStretcher.rate).rounded(.up)) + 4_800
        while left > 0 {
            try Task.checkCancellation()
            try stretcher.fill(buffer)
            let n = Int(buffer.frameLength), drop = min(skip, n), keep = min(left, n - drop)
            skip -= drop
            guard keep > 0 else { continue }
            if drop > 0 { for c in 0..<Int(format.channelCount) { memmove(buffer.floatChannelData![c], buffer.floatChannelData![c] + drop, keep * 4) } }
            buffer.frameLength = AVAudioFrameCount(keep)
            try file.write(from: buffer)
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
    private var seed: UInt32 = 73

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
                // Before the first sample of a file. After pure silence the unit
                // puts slowed sound up to 1,200 samples late, for seconds
                // (measured); -80 dB of noise, which is thrown away, is enough.
                if at < 0 {
                    for i in 0..<n {
                        seed = seed &* 1_664_525 &+ 1_013_904_223
                        for b in into { b.mData!.assumingMemoryBound(to: Float.self)[done + i] = (Float(seed) / Float(UInt32.max) - 0.5) * 2e-4 }
                    }
                }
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
