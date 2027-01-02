import AudioToolbox
import AVFoundation
import EditorCore
import EditorKit

/// Changes the speed of sound and keeps its pitch, with the system's
/// NewTimePitch unit driven by hand. The same sound in gives the same samples
/// out, every time.
///
/// On its own the unit is not exact: it rounds its speed, and a minute at
/// 1.22 ended 1,250 samples off (measured). But it says how much source it has
/// taken, so the speed is corrected a little all the way, and it never drifts.
final class PitchStretcher {
    /// What the unit can do. Faster or slower than this there is no sound.
    static let speeds = 1.0 / 32...32.0
    static let rate = 48_000.0
    private static let block = 512

    /// How late the unit is, in samples of its output, measured with clicks at
    /// speeds from 0.25 to 8 on macOS 27. Slowed down, it puts a click over
    /// noise earlier than one over silence (by 650 samples at half speed), so
    /// this is the middle between the two.
    static func lag(at speed: Double) -> Int {
        Int((speed < 1 ? -300 * (1 / speed - 1) : 400 * (1 - 1 / speed)).rounded())
    }

    /// Output to make and throw away before the part that is wanted: the unit
    /// fills its window, and its speed settles.
    static func lead(at speed: Double) -> Int { 8192 + max(0, -lag(at: speed)) }

    /// Gives the next samples of the source, one buffer per channel.
    typealias Source = (_ into: UnsafeMutableAudioBufferListPointer, _ frames: Int) throws -> Void

    private final class Feed {
        let source: Source
        var taken = 0
        var failure: Error?
        init(_ source: @escaping Source) { self.source = source }
    }

    private let unit: AudioUnit
    private let feed: Feed
    private let format: AVAudioFormat
    private let speed: Double
    private var made = 0
    /// How far ahead of its output the unit reads once its window is full.
    private var ahead = 0.0

    init(speed: Double, format: AVAudioFormat, source: @escaping Source) throws {
        var what = AudioComponentDescription(componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_NewTimePitch,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard let found = AudioComponentFindNext(nil, &what), AudioComponentInstanceNew(found, &made) == noErr, let made else {
            throw EditorError(.io, "macOS gave no time-pitch unit")
        }
        unit = made
        feed = Feed(source)
        self.format = format
        self.speed = speed
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var stream = format.streamDescription.pointee, most = UInt32(4096), offline = UInt32(1)
        var callback = AURenderCallbackStruct(inputProc: { ref, _, _, _, frames, list in
            let feed = Unmanaged<Feed>.fromOpaque(ref).takeUnretainedValue()
            guard let list else { return noErr }
            let into = UnsafeMutableAudioBufferListPointer(list)
            for b in into { if let data = b.mData { memset(data, 0, Int(b.mDataByteSize)) } }
            if feed.failure == nil { do { try feed.source(into, Int(frames)) } catch { feed.failure = error } }
            feed.taken += Int(frames)
            return noErr
        }, inputProcRefCon: Unmanaged.passUnretained(feed).toOpaque())
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, &stream, size)
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, &stream, size)
        try set(kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, &most, 4)
        // Without this it works as for a live player, and its sound is 70 to 130 ms late (measured).
        try set(kAudioUnitProperty_OfflineRender, kAudioUnitScope_Global, &offline, 4)
        try set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        try check(AudioUnitInitialize(unit))
        try setSpeed(speed)
    }

    deinit {
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    private func check(_ s: OSStatus) throws {
        if s != noErr { throw EditorError(.io, "the time-pitch unit refused (\(s))") }
    }

    private func set(_ id: AudioUnitPropertyID, _ scope: AudioUnitScope, _ value: UnsafeRawPointer, _ size: UInt32) throws {
        try check(AudioUnitSetProperty(unit, id, scope, 0, value, size))
    }

    private func setSpeed(_ v: Double) throws {
        try check(AudioUnitSetParameter(unit, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, Float(v), 0))
    }

    /// Fills `out`, whose capacity is a whole number of blocks, with the next samples.
    func fill(_ out: AVAudioPCMBuffer) throws {
        out.frameLength = out.frameCapacity
        let whole = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        let part = AudioBufferList.allocate(maximumBuffers: whole.count)
        defer { free(part.unsafeMutablePointer) }
        for at in stride(from: 0, to: Int(out.frameCapacity), by: Self.block) {
            for (i, b) in whole.enumerated() {
                part[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(Self.block * 4), mData: b.mData! + at * 4)
            }
            var flags = AudioUnitRenderActionFlags(), time = AudioTimeStamp()
            time.mFlags = .sampleTimeValid
            time.mSampleTime = Double(made)
            try check(AudioUnitRender(unit, &flags, &time, 0, UInt32(Self.block), part.unsafeMutablePointer))
            if let e = feed.failure { throw e }
            made += Self.block
            let now = Double(made) * speed - Double(feed.taken)
            if made <= Self.block * 8 { ahead = now } else {
                // At most 1% off, which nobody hears and a rounded speed never needs.
                try setSpeed(speed * (1 + min(0.01, max(-0.01, 4 * (now - ahead) / Self.rate))))
            }
        }
    }
}
