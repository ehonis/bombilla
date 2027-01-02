import AVFoundation
import CryptoKit
import EditorCore
import EditorKit
import Foundation

/// A stretch of a file heard at another speed, which gets a sound file of its
/// own. Clips that carry on from each other at one speed (a split) are one
/// run, so a cut changes no sound and makes no file.
///
/// Where a run meets other sound the two waves do not fit each other, which
/// clicks. So its file fades in and out within 2 ms, and so does a clip at its
/// own speed beside it. A volume ramp cannot do that: the mixer needs 25 ms
/// from silence to full, and short ramps come out differently from one read to
/// the next (measured). What such a clip gets instead is made as well.
struct SpeedRun: Hashable, Sendable {
    enum Part: String, Sendable {
        /// At another speed.
        case run
        /// 2 ms at the start or end of a clip at its own speed: laid over its
        /// sound, it takes away just what a fade would.
        case edge
        /// All of such a clip, for a file that is not 48 kHz. AVFoundation plays
        /// those up to 70 samples off, so nothing fits over them (measured).
        case copy
    }

    var path: String
    /// The file as it is there now: a project may remember an older one.
    var stamp: String
    /// As many as AVFoundation would give, up to two: made stereo, one
    /// channel would measure 3 LU louder than the same clip at its own speed.
    var channels: Int
    var sourceStart: Time
    var sourceDuration: Time
    var duration: Time
    var part = Part.run
    var fadesIn = true, fadesOut = true

    /// Long enough for a deep tone not to click, short enough for a word at the cut.
    static let fade = Time(seconds: 0.002)
    /// The same for what the stretcher is given, in the time it is heard: it
    /// smears a hard edge over the 20 ms around it, where no fade reaches.
    private static let fadeBefore = Time(seconds: 0.0015)
    /// A longer clip is not copied, and keeps its hard edge: 115 MB in stereo.
    static let longestCopy = Time(seconds: 300)
    private static let sample = Time.ticksPerSecond / Int64(PitchStretcher.rate)
    /// On a whole sample: from between two, AVFoundation plays one too many at the end.
    static func onSample(_ t: Time) -> Time { Time(ticks: t.ticks / sample * sample) }

    /// Changes with anything that changes the samples. The stretcher is part
    /// of macOS, so its version counts as well.
    static let version: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "stretch-3|\(v.majorVersion).\(v.minorVersion)"
    }()

    var speed: Double { Double(sourceDuration.ticks) / Double(duration.ticks) }
    var key: String {
        let all = "\(Self.version)|\(path)|\(stamp)|\(channels)|\(sourceStart.ticks)|\(sourceDuration.ticks)|\(duration.ticks)|\(part.rawValue)|\(fadesIn)|\(fadesOut)"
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

    /// What a clip plays of a file: from where in it, and from when on.
    struct Place { var run: SpeedRun, offset = Time.zero, start: Time, length: Time }

    struct Source { var path: String, stamp: String, channels: Int, rate: Double }

    /// What the clips of a track play from made files, by clip: one at another
    /// speed its run, one beside it its edges or a copy. Muted clips have
    /// nothing, and neither has a speed the stretcher cannot do (a held frame, say).
    /// One without any, but in here, starts on a whole sample like those it carries on with.
    static func places(_ clips: [Clip], file: (EntityID) -> Source?) -> [EntityID: [Place]] {
        // Clips that carry on from each other, as one.
        var chains: [(run: SpeedRun, members: [(clip: Clip, offset: Time)])] = []
        for c in clips where !c.muted && c.duration.ticks > 0 && PitchStretcher.speeds.contains(c.speed) {
            guard let f = file(c.asset) else { continue }
            let part = c.sourceDuration != c.duration ? Part.run : f.rate == PitchStretcher.rate ? .edge : .copy
            if let (r, members) = chains.last, let l = members.last?.clip, r.part == part, l.asset == c.asset, l.end == c.start, l.sourceEnd == c.sourceStart {
                let all = (source: r.sourceDuration + c.sourceDuration, film: r.duration + c.duration)
                let split = Double(r.duration.ticks) * (Double(all.source.ticks) / Double(all.film.ticks))
                // A split rounds the source to a tick: less than a sample, and no change of speed.
                if abs(split - Double(r.sourceDuration.ticks)) < Double(sample) {
                    chains[chains.count - 1].members.append((c, r.duration))
                    (chains[chains.count - 1].run.sourceDuration, chains[chains.count - 1].run.duration) = all
                    continue
                }
            }
            chains.append((SpeedRun(path: f.path, stamp: f.stamp, channels: f.channels, sourceStart: c.sourceStart, sourceDuration: c.sourceDuration, duration: c.duration, part: part), [(c, .zero)]))
        }
        var out: [EntityID: [Place]] = [:]
        for (i, chain) in chains.enumerated() {
            var run = chain.run
            let start = chain.members[0].clip.start, end = start + run.duration
            if run.part != .run {
                run.fadesIn = i > 0 && chains[i - 1].run.part == .run && chains[i - 1].members.last!.clip.end == start
                run.fadesOut = i + 1 < chains.count && chains[i + 1].run.part == .run && chains[i + 1].members[0].clip.start == end
                guard run.fadesIn || run.fadesOut else { continue }
            }
            switch run.part {
            case .run: break
            case .copy: if run.duration > longestCopy { continue }
            case .edge:
                for m in chain.members { out[m.clip.id] = [] }
                func add(to c: Clip, in fadesIn: Bool) {
                    let length = onSample(Time.min(fade, Time(ticks: c.duration.ticks / 2))), inside = fadesIn ? .zero : c.duration - length
                    guard length > .zero else { return }
                    let e = SpeedRun(path: run.path, stamp: run.stamp, channels: run.channels, sourceStart: onSample(c.sourceStart) + inside, sourceDuration: length, duration: length,
                                     part: .edge, fadesIn: fadesIn, fadesOut: !fadesIn)
                    out[c.id]!.append(Place(run: e, start: c.start + inside, length: length))
                }
                if run.fadesIn { add(to: chain.members[0].clip, in: true) }
                if run.fadesOut { add(to: chain.members.last!.clip, in: false) }
                continue
            }
            for m in chain.members { out[m.clip.id] = [Place(run: run, offset: m.offset, start: m.clip.start, length: m.clip.duration)] }
        }
        return out
    }

    // MARK: making its file

    /// How loud sample `i` of `length` is: nothing outside and where it fades to, all of it once the fade is over.
    private func level(_ i: Int, of length: Double, fade: Double) -> Float {
        guard i >= 0, Double(i) < length else { return 0 }
        let n = min(fade, part == .edge ? length : length / 2)
        let near = min(fadesIn ? Double(i) : .infinity, fadesOut ? length - Double(i) : .infinity)
        return near >= n ? 1 : near <= 0 ? 0 : Float(0.5 - 0.5 * cos(.pi * near / n))
    }

    /// Fades sound whose first sample is sample `first` of `length`. An edge
    /// becomes what its clip has too much of.
    private func soften(_ sound: UnsafeMutableAudioBufferListPointer, _ frames: Int, from first: Int, of length: Double, fade: Double) {
        // Nothing to do in the middle, which is nearly all of it.
        let n = Int(fade.rounded(.up)), middle = n..<max(n, Int(length) - n)
        var i = 0
        while i < frames {
            let at = first + i
            if middle.contains(at) { i = middle.upperBound - first; continue }
            var by = level(at, of: length, fade: fade)
            if part == .edge, at >= 0, Double(at) < length { by -= 1 }
            for b in sound { b.mData!.assumingMemoryBound(to: Float.self)[i] *= by }
            i += 1
        }
    }

    /// Writes the run's sound as 48 kHz float. Before and after the run the
    /// stretcher is given silence: sound that was cut away must not be heard
    /// at the edges, which it would be, as the unit looks some 20 ms around.
    func write(to url: URL) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EditorError(.io, "\(path) has no sound") }
        let rate = PitchStretcher.rate
        let from = Time(ticks: sourceStart.ticks - Int64((Double(PitchStretcher.lead) * speed / rate * Double(Time.ticksPerSecond)).rounded()))
        let has = try await track.load(.timeRange)
        let a = Time.max(sourceStart, time(has.start)), b = Time.min(sourceStart + sourceDuration, time(has.end))
        var source: ClipSound?
        if b > a {
            let plain = AVMutableComposition()
            let ct = plain.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            // With a little around it, which is cut off again: converting another
            // sample rate goes wrong for the first and last half millisecond.
            let around = Time(seconds: 0.01), first = Time.max(a - around, time(has.start)), last = Time.min(b + around, time(has.end))
            try ct.insertTimeRange(CMTimeRange(start: cm(first), end: cm(last)), of: track, at: .zero)
            source = try ClipSound(try await AudioReader.open(plain), after: Int(((first - (part == .run ? from : sourceStart)).seconds * rate).rounded()))
        }
        try write(source, to: url)
    }

    private func write(_ source: ClipSound?, to url: URL) throws {
        defer { source?.close() }
        let format = AVAudioFormat(standardFormatWithSampleRate: PitchStretcher.rate, channels: AVAudioChannelCount(channels))!
        // Counted from where the run starts, in what the stretcher is given.
        var given = -Int((Double(PitchStretcher.lead) * speed).rounded())
        let taken = sourceDuration.seconds * PitchStretcher.rate, soft = Self.fadeBefore.seconds * PitchStretcher.rate * speed
        let stretcher = part == .run ? try PitchStretcher(speed: speed, format: format) { into, frames in
            try source?.next(into, frames)
            soften(into, frames, from: given, of: taken, fade: soft)
            given += frames
        } : nil
        let heard = duration.seconds * PitchStretcher.rate, fade = Self.fade.seconds * PitchStretcher.rate
        func saved<T>(_ work: () throws -> T) throws -> T {
            do { return try work() } catch { throw SoundFailure.saving(error, in: url.deletingLastPathComponent(), needs: bytes) }
        }
        let file = try saved { try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false) }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)!
        var skip = part == .run ? PitchStretcher.lead : 0
        var left = frames
        while left > 0 {
            try Task.checkCancellation()
            if let stretcher { try stretcher.fill(buffer) } else {
                buffer.frameLength = buffer.frameCapacity
                let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                for b in list { memset(b.mData!, 0, Int(b.mDataByteSize)) }
                try source?.next(list, Int(buffer.frameLength))
            }
            let n = Int(buffer.frameLength), drop = min(skip, n), keep = min(left, n - drop)
            skip -= drop
            guard keep > 0 else { continue }
            if drop > 0 { for c in 0..<Int(format.channelCount) { memmove(buffer.floatChannelData![c], buffer.floatChannelData![c] + drop, keep * 4) } }
            buffer.frameLength = AVAudioFrameCount(keep)
            soften(UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), keep, from: frames - left, of: heard, fade: fade)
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
