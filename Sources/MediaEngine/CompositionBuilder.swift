import ImageIO
import Accelerate
import AVFoundation
import EditorCore
import EditorKit
import Foundation

/// A project turned into what AVFoundation plays and exports: the composition
/// (which frames and samples come from where), the video composition (how
/// layers are drawn) and the audio mix (gains and fades).
public struct BuiltComposition: @unchecked Sendable {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition?
    public let audioMix: AVAudioMix?
    public let duration: Time
    public let frameRate: FrameRate
    public let hdr: Bool
    /// An HLG project handed over as SDR, for preview only.
    public let sdrPreview: Bool
    /// How its SDR frames are read on screen; only the preview differs from `video`.
    public let buildSeconds: Double
    /// The looks, covers and input colors the compositor reads at every frame (see `LiveTable`).
    public let live: LiveTable
    /// Tells the player about pictures drawn from another moment's frame.
    let late: LateFrames
    /// Stretches whose frames come out right only when decoded in order from
    /// `from` (the first frames of clips with a lead-in; see `DecodeStart`).
    /// Jumping straight into them can give another frame of the file.
    public var inOrderOnly: [(start: Time, end: Time, from: Time)] = []
    /// Composition tracks carrying person mattes, by timeline track.
    public var matteTracks: [EntityID: CMPersistentTrackID] = [:]
    /// Set when a clip at 0 s must be decoded from an earlier keyframe and
    /// has no room for its lead-in: the same timeline built `shift` later,
    /// where it has. Frames in `stretches` are read from there.
    public var preroll: Preroll?
    /// The sound files of its clips at another speed.
    var sounds = StretchedSounds.Lease()
    /// Set when a clip's sound cannot be made; the rest plays.
    public var soundProblem: SoundProblem?

    public final class Preroll: @unchecked Sendable {
        public let shift: Time
        public let stretches: [(start: Time, end: Time)]
        public let built: BuiltComposition
        init(shift: Time, stretches: [(start: Time, end: Time)], built: BuiltComposition) {
            self.shift = shift
            self.stretches = stretches
            self.built = built
        }
    }

    /// Puts new colors and covers into this composition (and its
    /// pre-roll twin), for the frames drawn from now on.
    public func setLive(_ p: Project) {
        live.set(p)
        preroll?.built.setLive(p)
    }

    /// Where the frame at `t` must be read from, when this composition cannot give it.
    public func prerolled(at t: Time) -> (built: BuiltComposition, time: Time)? {
        guard let p = preroll, p.stretches.contains(where: { $0.start <= t && t < $0.end }) else { return nil }
        return (p.built, t + p.shift)
    }

    /// Where to start decoding in order so the frame at `t` is right, if a
    /// plain seek is not enough.
    public func inOrderStart(at t: Time) -> Time? {
        inOrderOnly.first { $0.start <= t && t < $0.end }.map { safeStart($0.from) }
    }

    /// `t`, or an earlier time where reading can start: never inside an
    /// in-order stretch. A reader that starts inside one waits forever for a
    /// frame the decoder cannot give (measured), so it starts at the lead-in
    /// instead, and earlier again if that lies inside another stretch.
    public func safeStart(_ t: Time) -> Time {
        var s = t
        for _ in 0..<64 {
            guard let r = inOrderOnly.first(where: { $0.start <= s && s < $0.end }) else { return s }
            s = r.from
        }
        return .zero
    }
}

public enum BuildError: Error, CustomStringConvertible {
    case missingFile(EntityID, String)
    case unreadable(EntityID, String)

    public var description: String {
        switch self {
        case .missingFile(let id, let path): "media \(id) is not here: \(path), and it has no preview. Connect the card or disk it is on, or find it with footage.find or media.relink"
        case .unreadable(let id, let why): "media \(id) cannot be read: \(why)"
        }
    }
}

/// Builds compositions from projects. Opened media files are kept between
/// builds, so rebuilding after an edit does not reopen them.
public actor CompositionBuilder {
    private struct Source {
        var fingerprint: String
        /// The file as it was when it was opened.
        var stamp: String?
        var asset: AVURLAsset
        var video: AVAssetTrack?
        var audio: AVAssetTrack?
        /// Of its sound, two at most.
        var channels: Int
        /// Zero when its parts differ.
        var rate: Double
        var rotation: Int
        var space: FrameSpace?
        var segments: [AVAssetTrackSegment] = []
    }

    private var sources: [EntityID: Source] = [:]
    /// Earlier decode starts by asset fingerprint and source start (see `DecodeStart`).
    private var decodeStarts: [String: (start: Time, keyframe: Time)?] = [:]

    /// A timeline track's video: the main composition track, spare tracks
    /// for clips that must be decoded from an earlier keyframe, and the
    /// stretches where a spare track decodes without being drawn.
    struct VisualTrack {
        var track: Track
        var main: CMPersistentTrackID
        var placement: [EntityID: CMPersistentTrackID]
        var leadIns: [(id: CMPersistentTrackID, from: Time, to: Time)]
        var inOrderOnly: [(start: Time, end: Time, from: Time)]
        var matte: CMPersistentTrackID? = nil
        /// First frames of clips at 0 s that need a lead-in and have no room.
        var unreachable: [(start: Time, end: Time)] = []
    }

    /// Rendered slices of each HyperFrames composition in use: composition
    /// time range and the slice's picture (nil where nothing is rendered yet).
    private var hfSlices: [EntityID: [(start: Double, end: Double, track: AVAssetTrack?)]] = [:]
    /// Slice files by path. The asset is kept with its track: a track whose
    /// asset is released cannot be inserted (error -12780, measured).
    private var sliceTracks: [String: (asset: AVURLAsset, track: AVAssetTrack, segments: [AVAssetTrackSegment])] = [:]
    /// The ones the build going on asked for; the others are let go.
    private var slicesUsed: Set<String> = []
    /// Sound of clips at another speed, by path, opened once. A file made again is another file.
    private var soundTracks: [String: (inode: UInt64, asset: AVURLAsset, track: AVAssetTrack)] = [:]
    /// Depth compositions in use and when their outline is lit.
    private var hfDepth: [EntityID: [ClosedRange<Double>]] = [:]
    /// Still pictures in use, decoded once: the frame the compositor draws.
    private var stills: [EntityID: (key: String, buffer: CVPixelBuffer)] = [:]
    /// Layers made by code: a track's look is for footage and leaves them alone.
    private var made: Set<EntityID> = []
    /// Person matte chunks of footage in use: source time range and file.
    private var matteChunks: [EntityID: [(start: Double, end: Double, track: AVAssetTrack?)]] = [:]

    public init() {}

    private var last: Task<Void, Never>?

    /// Closes every file it holds; the next build opens what it needs.
    public func letGo() async {
        await last?.value
        (sources, stills, decodeStarts, soundTracks) = ([:], [:], [:], [:])
    }

    /// `package`, `hyperframes` and `layers` are needed only for projects
    /// with HyperFrames compositions or code layers. `sdrPreview` makes an HLG project come out
    /// in SDR for a display without HDR; it has no effect on an SDR project.
    /// Footage whose original is not on this Mac is read from its preview;
    /// with `small`, all footage that has one. `sound` says whether to wait
    /// for the sound of clips at another speed.
    public func build(_ p: Project, package: URL? = nil, hyperframes: HyperFramesHost? = nil,
                      layers: LayerHost? = nil, mattes: MatteStore? = nil, sounds: StretchedSounds? = nil, sound: StretchedSounds.Need = .exact,
                      matteSettings: UserSettings.MatteSettings = .init(),
                      sdrPreview: Bool = false, small: Bool = false) async throws -> BuiltComposition {
        // One after another: a build keeps what it loads in this actor, and
        // an export and a tool may ask at the same time.
        let before = last, sounds = sounds ?? StretchedSounds()
        let mine = Task<Unchecked<BuiltComposition>, Error> {
            await before?.value
            try Task.checkCancellation()
            return Unchecked(try await self.make(p.here(package: package, small: small), package: package, hyperframes: hyperframes, layers: layers, mattes: mattes, sounds: sounds, sound: sound,
                                                 matteSettings: matteSettings, sdrPreview: sdrPreview))
        }
        last = Task { _ = try? await mine.value }
        return try await withTaskCancellationHandler { try await mine.value.value } onCancel: { mine.cancel() }
    }

    private func make(_ p: Project, package: URL?, hyperframes: HyperFramesHost?, layers: LayerHost?, mattes: MatteStore?,
                      sounds: StretchedSounds, sound: StretchedSounds.Need, matteSettings: UserSettings.MatteSettings, sdrPreview: Bool) async throws -> BuiltComposition {
        let t0 = Date()
        let used = Set(p.tracks.flatMap { $0.clips.map(\.asset) })
        hfSlices = [:]
        hfDepth = [:]
        matteChunks = [:]
        slicesUsed = []
        made = Set(p.media.filter { $0.layer != nil }.map(\.id))
        for a in p.media where used.contains(a.id) {
            if a.isHyperFrames { try await loadSlices(a, project: p.id, package: package, host: hyperframes) }
            else if a.layer != nil { try await loadLayer(a, in: p, package: package, host: layers) }
            else if a.isImage { try loadStill(a) }
            else { try await load(a) }
            if a.matte != nil, let mattes { await loadMattes(a, package: package, store: mattes) }
        }
        sources = sources.filter { used.contains($0.key) }
        stills = stills.filter { used.contains($0.key) }
        sliceTracks = sliceTracks.filter { slicesUsed.contains($0.key) }
        let (places, lease) = try await loadSounds(p, from: sounds, need: sound)

        let comp = AVMutableComposition()
        let fps = p.settings.frameRate
        let hdr = p.settings.dynamicRange == .hlg
        let sdrPreview = hdr && sdrPreview
        // What AVFoundation is told; the shader still works in the project's range.
        let hdrOut = hdr && !sdrPreview
        var visual: [VisualTrack] = []
        var mixInputs: [AVMutableAudioMixInputParameters] = []

        for track in p.tracks {
            if track.kind != .audio, !track.hidden, track.clips.contains(where: { sources[$0.asset]?.video != nil || hfSlices[$0.asset] != nil || stills[$0.asset] != nil }) {
                let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
                var v = try layVideo(track, main: ct, in: comp)
                if track.clips.contains(where: { matteChunks[$0.asset]?.contains { $0.track != nil } == true }) {
                    let mt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
                    try insertMattes(track.clips, into: mt)
                    v.matte = mt.trackID
                }
                visual.append(v)
            }
            if p.hears(track), track.clips.contains(where: { sources[$0.asset]?.audio != nil }) {
                let voices = Self.voices(track, places) { sources[$0.asset]?.audio != nil }
                let lanes = (voices.map(\.lane).max() ?? 0) + 1
                // One sample too many would sound together with another lane (see `SpeedRun.onSample`).
                let onSample = lanes > 1
                var heard = false
                for lane in 0..<lanes {
                    let own = voices.filter { $0.lane == lane }
                    for ct in try insertSound(own.map(\.clip), onSample: onSample, in: comp, places, lease) {
                        mixInputs.append(Self.mixParameters(own, trackID: ct.trackID))
                        heard = true
                    }
                }
                // A track of gaps alone cannot be read, so when nothing is heard the
                // files as they are hold it, turned down to nothing.
                let asTheyAre = heard ? [] : voices.map { v -> Piece in
                    (sources[v.clip.asset]!.audio!, v.clip.sourceStart, v.clip.start, Time.min(v.clip.sourceDuration, v.clip.duration))
                }
                if let ct = try lay(asTheyAre, in: comp) {
                    let silent = AVMutableAudioMixInputParameters()
                    silent.trackID = ct.trackID
                    silent.audioTimePitchAlgorithm = .spectral
                    silent.setVolume(0, at: .zero)
                    mixInputs.append(silent)
                }
            }
        }

        let duration = p.duration
        // Sound can fill the timeline even with every picture hidden.
        // The reader still needs a video track to render the gap as black.
        if duration.ticks > 0, visual.isEmpty || comp.duration < cm(duration) {
            let filler = try await Filler.track()
            let ft = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            let one = CMTimeRange(start: .zero, duration: CMTime(seconds: Filler.seconds, preferredTimescale: 600))
            try withExtendedLifetime(filler.asset) { try ft.insertTimeRange(one, of: filler.track, at: .zero) }
            ft.scaleTimeRange(CMTimeRange(start: .zero, duration: one.duration), toDuration: cm(duration))
        }
        FrameSpace.stripDolbyVision(comp)
        let table = LiveTable(p, package: package)
        let files = sources.values.compactMap { s in s.video.map { FrameTimes.File(asset: s.asset, track: $0, segments: s.segments) } }
            + sliceTracks.values.map { FrameTimes.File(asset: $0.asset, track: $0.track, segments: $0.segments) }
        let late = LateFrames(FrameTimes(comp, files: files))
        var videoComposition: AVMutableVideoComposition?
        if duration.ticks > 0 {
            let vc = AVMutableVideoComposition()
            vc.customVideoCompositorClass = LayerCompositor.self
            vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps.fps))
            vc.renderSize = CGSize(width: p.settings.width, height: p.settings.height)
            vc.colorPrimaries = hdrOut ? AVVideoColorPrimaries_ITU_R_2020 : AVVideoColorPrimaries_ITU_R_709_2
            vc.colorTransferFunction = hdrOut ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_ITU_R_709_2
            vc.colorYCbCrMatrix = hdrOut ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2
            vc.instructions = instructions(visual, duration: duration, hdr: hdr, sdrPreview: sdrPreview, live: table, late: late, matte: matteSettings,
                                           halfFrame: Time(ticks: fps.frameDuration.ticks / 2))
            videoComposition = vc
        }
        var audioMix: AVMutableAudioMix?
        if !mixInputs.isEmpty {
            audioMix = AVMutableAudioMix()
            audioMix!.inputParameters = mixInputs
        }
        var built = BuiltComposition(composition: comp.copy() as! AVComposition, videoComposition: videoComposition,
                                     audioMix: audioMix, duration: duration, frameRate: fps, hdr: hdr, sdrPreview: sdrPreview,
                                     buildSeconds: Date().timeIntervalSince(t0), live: table, late: late)
        built.sounds = lease
        built.soundProblem = SoundProblem(p, places, lease)
        built.inOrderOnly = visual.flatMap(\.inOrderOnly).sorted { $0.start < $1.start }
        for v in visual { if let m = v.matte { built.matteTracks[v.track.id] = m } }
        let unreachable = visual.flatMap(\.unreachable)
        if !unreachable.isEmpty {
            // One second later every clip has room for its lead-in. Only its pictures are used.
            let shift = Time(ticks: fps.frameDuration.ticks * Int64(fps.fps))
            var later = p
            for t in later.tracks.indices {
                for c in later.tracks[t].clips.indices { later.tracks[t].clips[c].start = later.tracks[t].clips[c].start + shift }
            }
            let other = try await make(later, package: package, hyperframes: hyperframes, layers: layers, mattes: mattes,
                                       sounds: sounds, sound: .pictures, matteSettings: matteSettings, sdrPreview: sdrPreview)
            built.preroll = .init(shift: shift, stretches: unreachable, built: other)
        }
        // Some of what it reads is left out when it cannot be opened, also because nobody waits any more.
        try Task.checkCancellation()
        return built
    }

    // MARK: private

    private func load(_ a: MediaAsset) async throws {
        // A file replaced at the same path is another file, whatever the project remembers.
        let stamp = FileStamp(a.path)?.text
        if let s = sources[a.id], s.fingerprint == a.fingerprint, s.asset.url.path == a.path, stamp == nil || s.stamp == stamp { return }
        guard FileManager.default.fileExists(atPath: a.path), !Disks.isLeaving(a.path) else { throw BuildError.missingFile(a.id, a.path) }
        let asset = AVURLAsset(url: URL(fileURLWithPath: a.path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let v = try await asset.loadTracks(withMediaType: .video).first
            let au = try await asset.loadTracks(withMediaType: .audio).first
            var rotation = 0
            var space: FrameSpace?
            if let v {
                space = try await v.load(.formatDescriptions).first.flatMap { FrameSpace(format: $0) }
                let t = try await v.load(.preferredTransform)
                rotation = Int((atan2(t.b, t.a) * 180 / .pi).rounded())
            }
            let segments = try await v?.load(.segments) ?? []
            let sound = try await au?.load(.formatDescriptions).compactMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee } ?? []
            sources[a.id] = Source(fingerprint: a.fingerprint, stamp: stamp, asset: asset, video: v, audio: au, channels: Int(min(2, max(1, sound.map(\.mChannelsPerFrame).max() ?? 1))),
                                   rate: Set(sound.map(\.mSampleRate)).count == 1 ? sound[0].mSampleRate : 0, rotation: rotation, space: space, segments: segments)
        } catch {
            try Task.checkCancellation()
            throw BuildError.unreadable(a.id, error.localizedDescription)
        }
    }

    /// Decodes a still picture once, upright and at most `maxStill` pixels
    /// on its longest side, into a BGRA buffer with straight alpha (what the
    /// render graph's RGB path expects).
    private func loadStill(_ a: MediaAsset) throws {
        let key = "\(a.fingerprint)|\(a.path)"
        if stills[a.id]?.key == key { return }
        stills[a.id] = nil
        let url = URL(fileURLWithPath: a.path)
        guard FileManager.default.fileExists(atPath: a.path) else { throw BuildError.missingFile(a.id, a.path) }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.maxStill, kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { throw BuildError.unreadable(a.id, "not a picture") }
        stills[a.id] = (key, try AlphaMovie.still(img))
    }

    /// Longest side of a still as decoded: enough for a 4K frame.
    static let maxStill = 4096

    /// Lays a timeline track's clips onto composition tracks. Most go on the
    /// main one. A clip whose first frame cannot be decoded from where
    /// AVFoundation would start goes on a spare track, starting earlier at a
    /// keyframe, so its first frames come out when played or exported
    /// straight through. Spare tracks are reused when free.
    private func layVideo(_ track: Track, main: AVMutableCompositionTrack, in comp: AVMutableComposition) throws -> VisualTrack {
        var placement: [EntityID: CMPersistentTrackID] = [:]
        var leadIns: [(id: CMPersistentTrackID, from: Time, to: Time)] = []
        var lanes: [(track: AVMutableCompositionTrack, end: Time)] = []
        var onMain: [Clip] = []
        var inOrder: [(start: Time, end: Time, from: Time)] = []
        var unreachable: [(start: Time, end: Time)] = []
        for c in track.clips {
            guard let src = sources[c.asset], let v = src.video, let (early, keyframe) = decodeStart(c, src),
                  c.sourceDuration.ticks > 0 else {
                onMain.append(c)
                placement[c.id] = main.trackID
                continue
            }
            let leadSource = c.sourceStart - early
            // The lead-in plays at the clip's speed when there is room before
            // the clip; otherwise it is squeezed into the room there is (the
            // frames are decoded, not shown, so their timing does not matter;
            // measured down to 4 ms). A clip at 0 s has no room at all.
            let natural = Time(ticks: Int64((Double(leadSource.ticks) * Double(c.duration.ticks) / Double(c.sourceDuration.ticks)).rounded()))
            let from = Time.max(.zero, c.start - natural)
            let lead = c.start - from
            guard leadSource.ticks > 0, lead.ticks > 0 else {
                if leadSource.ticks > 0 {
                    let led = Time(ticks: Int64((Double((keyframe - c.sourceStart).ticks) * Double(c.duration.ticks) / Double(c.sourceDuration.ticks)).rounded()))
                    unreachable.append((c.start, Time.min(c.end, c.start + led)))
                }
                onMain.append(c)
                placement[c.id] = main.trackID
                continue
            }
            let lane: Int
            if let free = lanes.firstIndex(where: { $0.end <= from }) {
                lane = free
            } else {
                lanes.append((comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!, .zero))
                lane = lanes.count - 1
            }
            let ct = lanes[lane].track
            if from > lanes[lane].end {
                ct.insertEmptyTimeRange(CMTimeRange(start: cm(lanes[lane].end), duration: cm(from - lanes[lane].end)))
            }
            try ct.insertTimeRange(CMTimeRange(start: cm(early), duration: cm(c.sourceDuration + leadSource)), of: v, at: cm(from))
            if lead != leadSource {
                ct.scaleTimeRange(CMTimeRange(start: cm(from), duration: cm(leadSource)), toDuration: cm(lead))
            }
            if c.sourceDuration != c.duration {
                ct.scaleTimeRange(CMTimeRange(start: cm(c.start), duration: cm(c.sourceDuration)), toDuration: cm(c.duration))
            }
            lanes[lane].end = c.end
            placement[c.id] = ct.trackID
            leadIns.append((ct.trackID, from, c.start))
            let led = Time(ticks: Int64((Double((keyframe - c.sourceStart).ticks) * Double(c.duration.ticks) / Double(c.sourceDuration.ticks)).rounded()))
            inOrder.append((c.start, Time.min(c.end, c.start + led), from))
        }
        try insert(onMain, into: main) { sources[$0]?.video }
        return VisualTrack(track: track, main: main.trackID, placement: placement, leadIns: leadIns, inOrderOnly: inOrder,
                           unreachable: unreachable)
    }

    /// The earlier source time to decode a clip from, if it needs one.
    private func decodeStart(_ c: Clip, _ src: Source) -> (start: Time, keyframe: Time)? {
        let key = "\(src.fingerprint)|\(src.stamp ?? "")@\(c.sourceStart.ticks)"
        if let known = decodeStarts[key] { return known }
        let t = src.video.flatMap { DecodeStart.leadIn($0, segments: src.segments, at: cm(c.sourceStart)) }.map { (time($0.start), time($0.keyframe)) }
        if decodeStarts.count > 20_000 { decodeStarts.removeAll() }
        decodeStarts[key] = t
        return t
    }

    /// Lays clips onto one composition track: empty space for gaps, the
    /// source range for each clip, scaled to the clip's length for speed.
    private func insert(_ clips: [Clip], into ct: AVMutableCompositionTrack,
                        source: (EntityID) -> AVAssetTrack?) throws {
        var cursor = Time.zero
        for c in clips {
            if c.start > cursor { ct.insertEmptyTimeRange(CMTimeRange(start: cm(cursor), duration: cm(c.start - cursor))) }
            if let slices = hfSlices[c.asset], source(c.asset) == nil, ct.mediaType == .video {
                try insertSlices(c, slices, into: ct)
            } else if let src = source(c.asset) {
                try ct.insertTimeRange(CMTimeRange(start: cm(c.sourceStart), duration: cm(c.sourceDuration)), of: src, at: cm(c.start))
                if c.sourceDuration != c.duration {
                    ct.scaleTimeRange(CMTimeRange(start: cm(c.start), duration: cm(c.sourceDuration)), toDuration: cm(c.duration))
                }
            } else {
                ct.insertEmptyTimeRange(CMTimeRange(start: cm(c.start), duration: cm(c.duration)))
            }
            cursor = c.end
        }
    }

    /// Asks for the sound of every clip heard at another speed and opens what there is.
    private func loadSounds(_ p: Project, from store: StretchedSounds, need: StretchedSounds.Need) async throws -> ([EntityID: [SpeedRun.Place]], StretchedSounds.Lease) {
        var places: [EntityID: [SpeedRun.Place]] = [:], runs: [SpeedRun] = []
        for t in p.tracks where p.hears(t) {
            let of = SpeedRun.places(t.clips) { id in
                guard let s = sources[id], s.audio != nil, let stamp = s.stamp else { return nil }
                return .init(path: s.asset.url.path, stamp: stamp, channels: s.channels, rate: s.rate)
            }
            places.merge(of) { a, _ in a }
            runs += t.clips.flatMap { of[$0.id] ?? [] }.map(\.run)
        }
        var lease = try await store.files(runs, project: p.id, need: need)
        var spoiled = try await openSounds(lease)
        if !spoiled.isEmpty {
            // Of the right length and still no sound file: made again, once.
            await store.discard(spoiled, project: p.id)
            lease = try await store.files(runs, project: p.id, need: need)
            spoiled = try await openSounds(lease)
            if let run = spoiled.first, need == .exact { throw StretchedSounds.unopenable(run).error }
        }
        return (places, lease)
    }

    /// Opens the files of a lease that are not open yet, and gives back those that cannot be.
    private func openSounds(_ lease: StretchedSounds.Lease) async throws -> [SpeedRun] {
        var kept: [String: (inode: UInt64, asset: AVURLAsset, track: AVAssetTrack)] = [:], new: [(run: SpeedRun, url: URL, inode: UInt64)] = []
        for (run, url) in lease.files {
            let inode = FileStamp(url.path)?.inode ?? 0
            if let t = soundTracks[url.path], t.inode == inode { kept[url.path] = t } else { new.append((run, url, inode)) }
        }
        typealias Opened = (run: SpeedRun, inode: UInt64, asset: AVURLAsset, track: AVAssetTrack?)
        let opened = await withTaskGroup(of: Unchecked<Opened>.self, returning: [Opened].self) { group in
            for n in new {
                group.addTask {
                    let asset = AVURLAsset(url: n.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                    let track = try? await asset.loadTracks(withMediaType: .audio).first
                    return Unchecked((n.run, n.inode, asset, track))
                }
            }
            var all: [Opened] = []
            for await o in group { all.append(o.value) }
            return all
        }
        try Task.checkCancellation()
        var spoiled: [SpeedRun] = []
        for o in opened {
            if let track = o.track { kept[o.asset.url.path] = (o.inode, o.asset, track) } else { spoiled.append(o.run) }
        }
        soundTracks = kept
        return spoiled
    }

    private typealias Piece = (of: AVAssetTrack, from: Time, at: Time, length: Time)

    /// Lays pieces of sound one after another on a composition track of their own.
    private func lay(_ pieces: [Piece], in comp: AVMutableComposition) throws -> AVMutableCompositionTrack? {
        guard !pieces.isEmpty else { return nil }
        let ct = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        var cursor = Time.zero
        for p in pieces {
            if p.at > cursor { ct.insertEmptyTimeRange(CMTimeRange(start: cm(cursor), duration: cm(p.at - cursor))) }
            try ct.insertTimeRange(CMTimeRange(start: cm(p.from), duration: cm(p.length)), of: p.of, at: cm(p.at))
            cursor = p.at + p.length
        }
        return ct
    }

    /// Lays the sound of the clips of one lane, never scaled: a clip at another
    /// speed plays its own file, made at that speed, and is silent while there
    /// is none. Of a clip beside it the edges lie over the clip, or a copy
    /// takes its place once it is there (see `SpeedRun`). Those files get composition tracks of their own, one for each
    /// number of channels, because a gain above 0 dB (a tap) on a track of two
    /// kinds of sound stops the player and the reader for good (measured).
    private func insertSound(_ clips: [Clip], onSample: Bool, in comp: AVMutableComposition, _ places: [EntityID: [SpeedRun.Place]],
                             _ lease: StretchedSounds.Lease) throws -> [AVMutableCompositionTrack] {
        func file(_ run: SpeedRun) -> AVAssetTrack? { lease.files[run].flatMap { soundTracks[$0.path]?.track } }
        let asIs = try lay(clips.compactMap { c -> Piece? in
            guard c.sourceDuration == c.duration, let s = sources[c.asset], let src = s.audio else { return nil }
            guard let of = places[c.id] else {
                return (src, onSample && s.rate == PitchStretcher.rate ? SpeedRun.onSample(c.sourceStart) : c.sourceStart, c.start, c.duration)
            }
            // A copy takes its place once it is there.
            if let run = of.first?.run, run.part == .copy { return file(run) == nil ? (src, c.sourceStart, c.start, c.duration) : nil }
            return (src, SpeedRun.onSample(c.sourceStart), c.start, c.duration)
        }, in: comp)
        var heard: [AVMutableCompositionTrack] = []
        if let asIs { heard.append(asIs) }
        // A loop, not a map: Swift 6.2 takes `lay` in a closure for a data race.
        let places = clips.flatMap { places[$0.id] ?? [] }
        for channels in [1, 2] {
            let made = try lay(places.compactMap { p -> Piece? in
                guard p.run.channels == channels, let of = file(p.run) else { return nil }
                return (of, p.offset, p.start, p.length)
            }, in: comp)
            if let made { heard.append(made) }
        }
        return heard
    }

    /// A track's person mattes: each clip's source range from the chunks of
    /// its file's matte; empty where a clip has none.
    private func insertMattes(_ clips: [Clip], into ct: AVMutableCompositionTrack) throws {
        var cursor = Time.zero
        for c in clips {
            if c.start > cursor { ct.insertEmptyTimeRange(CMTimeRange(start: cm(cursor), duration: cm(c.start - cursor))) }
            if let chunks = matteChunks[c.asset] {
                try insertSlices(c, chunks, into: ct)
            } else {
                ct.insertEmptyTimeRange(CMTimeRange(start: cm(c.start), duration: cm(c.duration)))
            }
            cursor = c.end
        }
    }

    /// Finds the matte chunks of a file: the current one, or an older one
    /// while it is being remade. A file whose matte cannot be listed (for
    /// example imported masks not yet copied in) simply has none.
    private func loadMattes(_ a: MediaAsset, package: URL?, store: MatteStore) async {
        guard let chunks = try? await store.chunks(a, package: package) else { return }
        var out: [(start: Double, end: Double, track: AVAssetTrack?)] = []
        for c in chunks {
            let track: AVAssetTrack? = if let url = c.current ?? c.stale { try? await sliceTrack(url) } else { nil }
            out.append((c.start, c.end, track))
        }
        matteChunks[a.id] = out
    }

    /// A HyperFrames clip: its composition time range taken from the slices
    /// that cover it, back to back; empty where a slice is not rendered.
    private func insertSlices(_ c: Clip, _ slices: [(start: Double, end: Double, track: AVAssetTrack?)],
                              into ct: AVMutableCompositionTrack) throws {
        var at = c.start
        let from = c.sourceStart, to = c.sourceEnd
        for s in slices {
            let s0 = Time(seconds: s.start), s1 = Time(seconds: s.end)
            let a = Time.max(from, s0), b = Time.min(to, s1)
            guard b > a else { continue }
            if let t = s.track {
                try ct.insertTimeRange(CMTimeRange(start: cm(a - s0), duration: cm(b - a)), of: t, at: cm(at))
            } else {
                ct.insertEmptyTimeRange(CMTimeRange(start: cm(at), duration: cm(b - a)))
            }
            at = at + (b - a)
        }
        if at < c.start + c.sourceDuration {
            ct.insertEmptyTimeRange(CMTimeRange(start: cm(at), duration: cm(c.start + c.sourceDuration - at)))
        }
        if c.sourceDuration != c.duration {
            ct.scaleTimeRange(CMTimeRange(start: cm(c.start), duration: cm(c.sourceDuration)), toDuration: cm(c.duration))
        }
    }

    /// Finds the slices of a composition: the current render of each, or an
    /// older one while it is stale.
    private func loadSlices(_ a: MediaAsset, project: EntityID, package: URL?, host: HyperFramesHost?) async throws {
        guard let package, let host else { hfSlices[a.id] = []; return }
        let c = try HyperFramesHost.composition(a, package: package)
        if c.depth { hfDepth[a.id] = c.edges }
        var out: [(start: Double, end: Double, track: AVAssetTrack?)] = []
        for s in try await host.slices(c, project: project) {
            let track: AVAssetTrack? = if let url = s.current ?? s.stale { try await sliceTrack(url) } else { nil }
            out.append((s.start, s.end, track))
        }
        hfSlices[a.id] = out
    }

    /// Opens what a code layer shows: its drawing, its current render or an
    /// older one while that is being made. Nothing yet shows as empty.
    private func loadLayer(_ a: MediaAsset, in p: Project, package: URL?, host: LayerHost?) async throws {
        let layer = a.layer!
        if layer.isNative {
            let key = LayerHost.digest(a, params: layer.params)
            sources[a.id] = nil
            if stills[a.id]?.key == key { return }
            guard let v = a.info.video, let image = NativeLayer.draw(layer, width: v.width, height: v.height) else { throw BuildError.unreadable(a.id, "cannot draw the layer") }
            stills[a.id] = (key, try AlphaMovie.still(image))
            return
        }
        let pieces: [LayerHost.Piece] = if let package, let host { await host.pieces(a, in: p, package: package) } else { [] }
        guard layer.output != .frames else {
            var out: [(start: Double, end: Double, track: AVAssetTrack?)] = []
            for q in pieces {
                let track: AVAssetTrack? = if let url = q.current ?? q.stale { try await sliceTrack(url) } else { nil }
                out.append((Double(q.from) / LayerHost.fps(a), Double(q.to) / LayerHost.fps(a), track))
            }
            hfSlices[a.id] = out
            (sources[a.id], stills[a.id]) = (nil, nil)
            return
        }
        guard let q = pieces.first, let url = q.current ?? q.stale else {
            (sources[a.id], stills[a.id]) = (nil, nil)
            return
        }
        var file = a
        file.path = url.path
        file.fingerprint = url.lastPathComponent   // named by what it holds
        // What it was before, when its output was of another kind, goes.
        if layer.output == .still { sources[a.id] = nil; try loadStill(file) } else { stills[a.id] = nil; try await load(file) }
    }

    private func sliceTrack(_ url: URL) async throws -> AVAssetTrack? {
        slicesUsed.insert(url.path)
        if let t = sliceTracks[url.path] { return t.track }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        sliceTracks[url.path] = (asset, track, try await track.load(.segments))
        return track
    }

    /// One instruction per stretch of time in which the set of visible clips
    /// does not change.
    private func instructions(_ visual: [VisualTrack], duration: Time, hdr: Bool, sdrPreview: Bool, live: LiveTable,
                              late: LateFrames, matte: UserSettings.MatteSettings, halfFrame: Time) -> [LayerInstruction] {
        var cuts = Set<Int64>([0, duration.ticks])
        for v in visual {
            for c in v.track.clips { cuts.insert(c.start.ticks); cuts.insert(c.end.ticks) }
            for l in v.leadIns { cuts.insert(l.from.ticks) }
        }
        let times = cuts.filter { $0 <= duration.ticks }.sorted()
        var out: [LayerInstruction] = []
        for (a, b) in zip(times, times.dropFirst()) where b > a {
            let at = Time(ticks: a)
            var entries: [LayerInstruction.Entry] = []
            for v in visual {
                // Spare tracks decoding ahead of their clip: needed, not drawn.
                for l in v.leadIns where l.from <= at && at < l.to {
                    entries.append(.init(trackID: l.id, layer: RenderLayer(transform: .identity, opacity: 0, sourceRotation: 0), draw: false))
                }
                let t = v.track
                guard let i = t.clipIndex(containing: at) else { continue }
                let c = t.clips[i]
                let isHF = hfSlices[c.asset] != nil
                let still = stills[c.asset]?.buffer
                guard isHF || still != nil || sources[c.asset]?.video != nil else { continue }
                // A track's look is for footage; graphics take only one of their own.
                let lookID = hfDepth[c.asset] != nil ? nil : isHF || made.contains(c.asset) ? c.look : c.look ?? t.look
                var e = LayerInstruction.Entry(trackID: v.placement[c.id] ?? v.main, layer: RenderLayer(transform: c.transform, opacity: c.opacity,
                                                                     sourceRotation: sources[c.asset]?.rotation ?? 0),
                                               animated: c.keyframes.isEmpty && c.effects.isEmpty ? nil : c)
                e.lookID = lookID
                e.asset = c.asset
                if !c.uncovered, hfDepth[c.asset] == nil { e.covered = c }
                e.layer.mask = c.mask
                // HyperFrames renders are Rec.709; a still's buffer carries its own tags.
                if still == nil { e.layer.sourceSpace = isHF ? .sdr : sources[c.asset]?.space }
                e.still = still
                if !isHF, matteChunks[c.asset] != nil { e.matteTrackID = v.matte }
                if let edges = hfDepth[c.asset] {
                    e.depth = DepthInfo(clip: c, edges: edges, settings: matte, halfFrame: halfFrame)
                }
                entries.append(e)
            }
            out.append(LayerInstruction(timeRange: CMTimeRange(start: cm(Time(ticks: a)), duration: cm(Time(ticks: b - a))),
                                        entries: entries, hdr: hdr, sdrPreview: sdrPreview, live: live, late: late))
        }
        return out
    }

    /// A clip with sound, and how loud it is from its start to its end.
    struct Voice {
        var clip: Clip
        /// What it starts at, and what it stands at once it has risen.
        var from: Float, gain: Float
        var rises: Time, falls: Time
        var lane = 0

        var last: Float { falls > .zero ? 0 : gain }
        /// Whether the mixer has got to that by its end.
        var settled: Bool {
            if gain == 0 { return true }
            if falls > .zero { return falls >= CompositionBuilder.ease }
            return rises == .zero || clip.duration >= CompositionBuilder.ease
        }
        /// Whether it can go to or from another level, in its own half.
        var canEase: Bool { clip.duration.ticks >= 2 * CompositionBuilder.ease.ticks }
    }

    /// What the mixer needs from nothing to full, and a split whose halves are not as loud as each other to go from one to the other.
    static let ease = Time(seconds: 0.025)

    /// The clips of a track that have sound. The mixer is never asked to change
    /// a level faster than it can, but by a fade the person made. At a cut
    /// between two levels it has two volumes for one time. It keeps one, and
    /// glides from there through all of the next clip: beside a fade a clip was
    /// half as loud, and a muted one was heard (measured; points further apart do
    /// not help). So a clip goes on a lane, which has composition tracks and volumes of
    /// its own, only where its first level already stands or has the time to.
    static func voices(_ track: Track, _ places: [EntityID: [SpeedRun.Place]], hasSound: (Clip) -> Bool) -> [Voice] {
        var out: [Voice] = []
        // The last clip on each lane, by its place in `out`.
        var lanes: [Int] = []
        for (i, c) in track.clips.enumerated() where hasSound(c) {
            let touchesPrev = i > 0 && track.clips[i - 1].end == c.start
            let touchesNext = i + 1 < track.clips.count && track.clips[i + 1].start == c.end
            let half = Time(ticks: c.duration.ticks / 2)
            let fadeIn = Time.min(half, Time.max(c.fadeIn, touchesPrev ? track.joinFade : .zero))
            let fadeOut = Time.min(half, Time.max(c.fadeOut, touchesNext ? track.joinFade : .zero))
            let gain = c.muted ? 0 : Float(pow(10, c.gainDB / 20))
            var v = Voice(clip: c, from: fadeIn > .zero ? 0 : gain, gain: gain, rises: fadeIn, falls: fadeOut)
            var stays = false
            if let last = out.last, last.gain > 0, gain > 0, c.carriesOn(from: last.clip, places) {
                // The same sound goes on: on one lane it is never cut, however late the mixer is.
                if last.last == v.from {
                    stays = true
                } else if fadeIn == .zero, v.canEase {
                    (v.from, v.rises, stays) = (last.last, ease, true)
                } else if fadeIn > .zero, last.canEase {
                    out[out.count - 1].falls = ease
                    stays = true
                }
            }
            func fits(_ lane: Int) -> Bool {
                let l = out[lanes[lane]]
                // It stands ready from halfway through the gap.
                return l.settled && l.last == v.from || (c.start - l.clip.end).ticks >= 2 * ease.ticks
            }
            let before = out.last?.lane ?? 0
            if stays || lanes.isEmpty || fits(before) { v.lane = before } else { v.lane = lanes.indices.first(where: fits) ?? lanes.count }
            if v.lane == lanes.count { lanes.append(out.count) } else { lanes[v.lane] = out.count }
            out.append(v)
        }
        return out
    }

    struct Ramp { var from: Float, to: Float, start: Time, end: Time }

    /// The volume of one lane, in ramps all the way, also where nothing changes:
    /// between two points the mixer glides.
    static func ramps(_ voices: [Voice]) -> [Ramp] {
        var out: [Ramp] = [], past = Time.zero
        for v in voices {
            let c = v.clip, full = c.start + v.rises, falls = c.end - v.falls
            // Ready before it starts, since the mixer needs 25 ms to get there.
            // Not from the end of the clip before, whose last 8 ms it changed.
            let ready = past == .zero ? .zero : Time(ticks: (past.ticks + c.start.ticks) / 2)
            out.append(Ramp(from: v.from, to: v.from, start: ready, end: c.start))
            out.append(Ramp(from: v.from, to: v.gain, start: c.start, end: full))
            out.append(Ramp(from: v.gain, to: v.gain, start: full, end: falls))
            out.append(Ramp(from: v.gain, to: 0, start: falls, end: c.end))
            past = c.end
        }
        return out.filter { $0.end > $0.start }
    }

    private static func mixParameters(_ voices: [Voice], trackID: CMPersistentTrackID) -> AVMutableAudioMixInputParameters {
        let mp = AVMutableAudioMixInputParameters()
        mp.trackID = trackID
        mp.audioTimePitchAlgorithm = .spectral
        // Gains above 0 dB: ramps are scaled by the largest gain and a tap
        // multiplies the track back up (see GainTap).
        let boost = max(1, voices.flatMap { [$0.from, $0.gain] }.max() ?? 1)
        if boost > 1.0001 { mp.audioTapProcessor = GainTap.make(gain: boost) }
        for r in ramps(voices) {
            mp.setVolumeRamp(fromStartVolume: r.from / boost, toEndVolume: r.to / boost, timeRange: CMTimeRange(start: cm(r.start), end: cm(r.end)))
        }
        return mp
    }
}

func cm(_ t: Time) -> CMTime { CMTime(value: t.ticks, timescale: CMTimeScale(Time.ticksPerSecond)) }
func time(_ t: CMTime) -> Time { t.isNumeric ? Time(seconds: t.seconds) : .zero }

private extension Clip {
    /// The same sound goes on, as after a split: of the source itself, or of one made file.
    /// At almost the same speed it is another sound, which starts for itself.
    func carriesOn(from last: Clip, _ places: [EntityID: [SpeedRun.Place]]) -> Bool {
        guard asset == last.asset, last.end == start, last.sourceEnd == sourceStart else { return false }
        if sourceDuration == duration, last.sourceDuration == last.duration { return true }
        guard let run = places[id]?.first?.run, run.part == .run else { return false }
        return run == places[last.id]?.first?.run
    }
}
