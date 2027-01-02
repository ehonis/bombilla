import AVFoundation
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// A film whose source has a click every half second, and where its clicks
/// come out: sound in step has every click on its sample.
struct ClickFilm {
    static let rate = 48_000.0
    let folder: URL
    let media: MediaContext
    let settings: UserSettingsStore
    /// A project id of its own, so its made sounds can be thrown away.
    let id = EntityID("speed-\(UUID().uuidString)")

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-speed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        settings = try UserSettingsStore(directory: folder.appendingPathComponent("home"))
        media = MediaContext(editor: Editor(settings: settings, prober: AVMediaProber()))
    }

    func done() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: Caches.folder("sound/\(id.raw)"))
    }

    /// Six seconds of 440 Hz where `heard` says so, and silence elsewhere.
    func tone(channels: Int = 2, hz: Double = 440, name: String = "tone", seconds: Double = 6, rate: Double = Self.rate, _ heard: (Double) -> Bool = { _ in true }) async throws -> MediaAsset {
        let u = folder.appendingPathComponent("\(name).wav"), fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels))!
        let n = Int(rate * seconds), b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let t = Double(i) / rate, v = heard(t) ? Float(0.4 * sin(2 * .pi * hz * t)) : 0
            for c in 0..<channels { b.floatChannelData![c][i] = v }
        }
        try { try AVAudioFile(forWriting: u, settings: fmt.settings).write(from: b) }()
        return MediaAsset(id: EntityID(name), path: u.path, name: name, fingerprint: name, info: try await AVMediaProber().probe(u))
    }

    /// Clicks over faint noise, as the sound of a movie file like a camera's.
    func source(_ seconds: Double, aac: Bool = false) async throws -> MediaAsset {
        let wav = folder.appendingPathComponent("clicks-\(seconds).\(aac ? "m4a" : "wav")"), movie = folder.appendingPathComponent("clicks-\(seconds).mov")
        let fmt = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2)!
        let n = Int(Self.rate * seconds), b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        var seed: UInt32 = 1234
        for i in 0..<n {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            for c in 0...1 { b.floatChannelData![c][i] = (Float(seed) / Float(UInt32.max) - 0.5) * 0.01 }
        }
        for at in stride(from: 12_000, to: n - 40, by: 24_000) {
            for j in -32...32 { for c in 0...1 { b.floatChannelData![c][at + j] = Float(0.9 * exp(-Double(j * j) / 40) * cos(Double(j) * 0.54)) } }
        }
        try { try AVAudioFile(forWriting: wav, settings: aac ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 2] : fmt.settings).write(from: b) }()
        try await ExportEngine.join([OpenGOPTests.fixture], audio: wav, duration: Time(seconds: seconds), container: .mov, to: movie)
        return MediaAsset(id: "src", path: movie.path, name: "src", fingerprint: "clicks-\(seconds)-\(aac)", info: try await AVMediaProber().probe(movie))
    }

    /// Clips one after another on a sound track: from, about how long in the
    /// file, and the speed, which is exact: a clip lasts whole frames, and
    /// takes as much of the file as that is at its speed.
    func project(_ a: MediaAsset, _ pieces: [(from: Double, length: Double, speed: Double)]) -> Project {
        var p = Project(id: id, name: "speed", settings: ProjectSettings(width: 320, height: 240, frameRate: .fps30, dynamicRange: .sdr))
        p.media = [a]
        var t = Track(id: "sound", kind: .audio, name: "Sound"), at = Time.zero
        for (i, q) in pieces.enumerated() {
            let d = Time(seconds: q.length / q.speed).snapped(to: .fps30)
            t.clips.append(Clip(id: EntityID("c\(i)"), asset: a.id, start: at, duration: d, sourceStart: Time(seconds: q.from), sourceDuration: Time(seconds: d.seconds * q.speed)))
            at = at + d
        }
        p.tracks = [Track(id: "main", kind: .main, name: "Main"), t]
        return p
    }

    /// The left channel of a timeline, read as the export reads it.
    static func read(_ asset: AVAsset, _ mix: AVAudioMix? = nil) async throws -> [Float] {
        var a = [Float]()
        try await AudioReader.stream(asset, audioMix: mix) { s, ch in for i in stride(from: 0, to: s.count, by: ch) { a.append(s[i]) } }
        return a
    }

    /// How many samples late each click of a clip is; nil where there is none.
    /// A change of speed softens a click, and its highest point wanders, so
    /// there the middle of its energy counts.
    static func lags(_ c: Clip, _ a: [Float]) -> [Int?] {
        var out = [Int?]()
        for s in stride(from: 0.25, to: c.sourceEnd.seconds - 0.05, by: 0.5) where s > c.sourceStart.seconds + 0.05 {
            let want = Int(((c.start.seconds + (s - c.sourceStart.seconds) / c.speed) * rate).rounded()), w = Int(min(6000, 11_000 / c.speed))
            let near = max(0, want - w)..<max(0, want - w, min(a.count, want + w))
            guard let best = near.max(by: { abs(a[$0]) < abs(a[$1]) }), abs(a[best]) > 0.02 else { out.append(nil); continue }
            guard c.speed != 1 else { out.append(best - want); continue }
            var all = 0.0, middle = 0.0
            for i in max(0, best - 2500)..<min(a.count, best + 2500) {
                let e = Double(a[i] * a[i])
                all += e
                middle += e * Double(i - want)
            }
            out.append(Int((middle / all).rounded()))
        }
        return out
    }

    /// Every click of the track that is not where it belongs.
    static func outOfStep(_ t: Track, _ a: [Float], outside: Int = 1, inside: Int = 160) -> [String] {
        t.clips.flatMap { c in
            let most = c.speed == 1 ? outside : inside
            return lags(c, a).filter { $0.map { abs($0) > most } ?? true }.map { "\(c.id) at \(c.speed)x: \($0.map { "\($0) samples late" } ?? "no click")" }
        }
    }
}

/// Sound of clips at another speed: on its frame, the same at every read, and
/// never pushing what comes before or after it.
@Suite("Sound at another speed", .serialized)
struct SpeedSoundTests {
    /// The film of issue #73: half-second clips of a movie file, one of them fast.
    /// AVFoundation's own stretching put all of its sound 4,095 samples late in
    /// most reads, so one film is read many times.
    @Test(arguments: [2, 1.22, 1.1, 0.5])
    func everyReadIsInStep(_ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(8), [(2.5, 0.5, 1), (1, 0.5, 1), (3.1, 0.5, speed), (2.0, 0.5, 1)])
        let built = try await film.media.composition(for: p)
        let first = try await ClickFilm.read(built.composition, built.audioMix)
        #expect(ClickFilm.outOfStep(p.tracks[1], first) == [])
        for i in 1..<15 {
            let again = try await ClickFilm.read(built.composition, built.audioMix)
            guard again == first else { Issue.record("read \(i) differs: \(ClickFilm.outOfStep(p.tracks[1], again))"); break }
        }
    }

    /// A long clip must not run ahead or behind: after a minute at 1.1 the
    /// sound that followed was 35 ms late.
    @Test(arguments: [1.1, 1.22])
    func aLongClipDoesNotDrift(_ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(64), [(1, 1, 1), (2, 60, speed), (62, 1, 1)])
        let built = try await film.media.composition(for: p)
        #expect(ClickFilm.outOfStep(p.tracks[1], try await ClickFilm.read(built.composition, built.audioMix)) == [])
    }

    @Test(arguments: [0.5, 0.8, 0.95, 1.1, 1.22, 1.5, 2])
    func clicksStayOnTheirFrame(_ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let src = try await film.source(12)
        // First, in the middle and last, and the whole film at one speed.
        for pieces in [[(0, 3, speed), (4, 1, 1), (5, 3, speed), (9, 1, 1), (1, 2, speed)], [(1, 8, speed)]] as [[(Double, Double, Double)]] {
            let p = film.project(src, pieces)
            let built = try await film.media.composition(for: p), a = try await ClickFilm.read(built.composition, built.audioMix)
            #expect(ClickFilm.outOfStep(p.tracks[1], a) == [])
            #expect(a.count >= Int(p.duration.seconds * ClickFilm.rate), "the end of the sound is there")
        }
    }

    /// Speeding up one track leaves the others alone.
    @Test func anotherTrackStaysWhereItIs() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        var p = film.project(try await film.source(12), [(0, 4, 1)])
        let alone = try await film.media.composition(for: p), want = try await ClickFilm.read(alone.composition, alone.audioMix)
        var t = film.project(p.media[0], [(0, 6, 1.5)]).tracks[1]
        t.id = "fast"
        t.clips[0].id = "fast-clip"
        t.clips[0].gainDB = -60
        p.tracks.append(t)
        let built = try await film.media.composition(for: p), a = try await ClickFilm.read(built.composition, built.audioMix)
        #expect(ClickFilm.outOfStep(p.tracks[1], a) == [])
        #expect(zip(a, want).allSatisfy { abs($0 - $1) < 0.002 }, "only the other track is added, at a thousandth")
    }

    /// What was cut away is not heard: a tone stops and starts again right at
    /// the edges of a clip of the silence between. The stretcher looks around
    /// what it stretches, and it used to be given the tone.
    @Test(arguments: [0.5, 0.8, 1.22, 2])
    func whatWasCutAwayIsNotHeard(_ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let a = try await film.tone { $0 < 1 || $0 >= 3 }
        let p = film.project(a, [(1, 2, speed)])
        let b = try await film.media.composition(for: p), s = try await ClickFilm.read(b.composition, b.audioMix)
        #expect(s.count >= Int(p.duration.seconds * ClickFilm.rate) && s.allSatisfy { $0 == 0 }, "up to \(s.map(abs).max() ?? 0)")
    }

    /// A word that starts right at the cut keeps its start, and its end: the
    /// silence around it must not fade it in.
    @Test(arguments: [0.5, 0.8, 1.22, 2])
    func aWordAtTheCutKeepsItsEdges(_ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.tone { $0 >= 1 && $0 < 3 }, [(1, 2, speed)])
        let b = try await film.media.composition(for: p), s = try await ClickFilm.read(b.composition, b.audioMix), end = p.duration.seconds
        let mid = StretchedSoundTests.level(s, end / 2 - 0.1, end / 2 + 0.1)
        for (from, to) in [(0, 0.02), (end - 0.02, end)] {
            let db = 20 * log10(StretchedSoundTests.level(s, from, to) / mid)
            #expect(abs(db) < 3, "\(db) dB at \(from) s")
        }
    }

    // MARK: where two sounds meet

    /// The biggest step from one sample to the next within 10 ms of a time.
    static func step(_ a: [Float], at t: Double) -> Float {
        let i = Int(t * ClickFilm.rate)
        // A loop: Swift 6.2 gives up on the same as one expression.
        var most: Float = 0
        for k in i - 480..<min(a.count, i + 480) { most = max(most, abs(a[k] - a[k - 1])) }
        return most
    }

    /// A deep tone that goes on, or jumps, at a change of speed or at a cut in
    /// a fast clip: the two waves do not fit, and must not click. A file that
    /// is not 48 kHz is played less exactly, and must not click either.
    @Test(arguments: [1.22, 1.5, 2], [48_000.0, 44_100])
    func aJoinDoesNotClick(_ speed: Double, _ rate: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let a = try await film.tone(hz: 120, seconds: 9, rate: rate), natural: Float = 0.0064
        for i in 0..<4 {
            // Off the samples of the file, and at every phase of the wave.
            let from = 0.50321 + Double(i) / 480
            let second = from + 1, third = second + speed, fourth = from + 3, fifth = from + 0.5
            let p = film.project(a, [(from, 1, 1), (second, speed, speed), (third, 1, 1), (fourth, speed, speed), (fifth, speed, speed)])
            let b = try await film.media.composition(for: p), s = try await ClickFilm.read(b.composition, b.audioMix)
            let steps = p.tracks[1].clips.dropFirst().map { Self.step(s, at: $0.start.seconds) }
            #expect(steps.allSatisfy { $0 < 2 * natural }, "\(steps)")
            for c in p.tracks[1].clips { #expect(StretchedSoundTests.level(s, c.start.seconds + 0.1, c.end.seconds - 0.1) > 0.27, "\(c.id) is heard") }
            for _ in 0..<5 { #expect(try await ClickFilm.read(b.composition, b.audioMix) == s, "the same at every read") }
        }
    }

    /// The same in the finished film.
    @Test(arguments: [ExportPreset.Container.mov, .mp4])
    func aJoinDoesNotClickInAnExport(_ container: ExportPreset.Container) async throws {
        let film = try ClickFilm(), x = try ExportTests()
        defer { film.done() }
        let p = film.project(try await film.tone(hz: 120), [(0.5065, 1.22, 1.22), (1.7265, 1, 1), (3, 1.5, 1.5)])
        var preset = x.preset
        (preset.container, preset.audioCodec) = (container, container == .mov ? .pcm : .aac)
        let url = film.folder.appendingPathComponent("film.\(container.rawValue)")
        _ = try await ExportEngine.run(project: p, revision: 1, preset: preset, options: x.options, to: url, media: film.media, cacheFolder: x.cache) { _, _, _ in }
        let s = try await ClickFilm.read(AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        let steps = p.tracks[1].clips.dropFirst().map { Self.step(s, at: $0.start.seconds) }
        #expect(steps.allSatisfy { $0 < 0.013 }, "\(steps)")
    }

    /// Only a clip beside one at another speed gets anything: its edges, or in
    /// another sample rate a copy of all it carries on with. A word at its cut stays a word.
    @Test func onlyWhatMeetsAFastClipFades() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let a = try await film.tone { $0 >= 1 && $0 < 2 }
        func parts(_ p: Project, _ rate: Double) -> [String] {
            let of = SpeedRun.places(p.tracks[1].clips) { _ in SpeedRun.Source(path: a.path, stamp: "", channels: 2, rate: rate) }
            func said(_ place: SpeedRun.Place) -> String {
                let run = place.run
                let starts = run.fadesIn ? " in" : "", ends = run.fadesOut ? " out" : ""
                return "\(run.part.rawValue)\(starts)\(ends)"
            }
            return p.tracks[1].clips.map { c -> String in (of[c.id] ?? []).map(said).joined(separator: ", ") }
        }
        // The first three carry on from each other.
        var p = film.project(a, [(0, 1, 1), (1, 1, 1), (2, 1, 1), (3.5, 2, 2), (0, 1, 1), (3.5, 2, 2), (1, 1, 1), (4, 1, 1)])
        #expect(parts(p, 48_000) == ["", "", "edge out", "run in out", "edge in, edge out", "run in out", "edge in", ""])
        #expect(parts(p, 44_100) == ["copy out", "copy out", "copy out", "run in out", "copy in out", "run in out", "copy in", ""])
        p.tracks[1].clips[3].muted = true
        #expect(parts(p, 48_000) == ["", "", "", "", "edge out", "run in out", "edge in", ""])
        for i in p.tracks[1].clips.indices { p.tracks[1].clips[i].sourceDuration = p.tracks[1].clips[i].duration }
        let none = parts(p, 44_100).filter { !$0.isEmpty }
        #expect(none == [], "no change of speed, nothing is different")
        let long = film.project(a, [(0, 301, 1), (400, 2, 2)])
        #expect(parts(long, 44_100) == ["", "run in out"] && parts(long, 48_000) == ["edge out", "run in out"])

        let word = film.project(a, [(3, 2, 2), (1, 1, 1), (3, 2, 2)]), b = try await film.media.composition(for: word), s = try await ClickFilm.read(b.composition, b.audioMix)
        let mid = StretchedSoundTests.level(s, 1.4, 1.6)
        for from in [1, 1.98] {
            let db = 20 * log10(StretchedSoundTests.level(s, from, from + 0.02) / mid)
            #expect(db > -1)
        }
    }

    // MARK: every clip at its own level

    enum Beside: CaseIterable { case fades, fadeBefore, fadeAfter, mutedBefore, mutedAfter, gains, oneFrame }

    /// Three clips that touch. What the ones beside it do is no business of a
    /// clip: a fade next door made it half as loud, and a muted one was heard.
    static func beside(_ b: Beside, _ film: ClickFilm, _ a: MediaAsset, middle speed: Double) -> (film: Project, gains: [Double]) {
        let length = b == .oneFrame ? speed / 30 : speed
        var p = film.project(a, [(0.5, 1, 1), (3, length, speed), (1.7, 1, 1)])
        var gains: [Double] = [1, 1, 1]
        let fade = Time(seconds: 0.08), last = 2
        if b == .fades || b == .fadeBefore { p.tracks[1].clips[0].fadeOut = fade }
        if b == .fades || b == .fadeAfter { p.tracks[1].clips[last].fadeIn = fade }
        if b == .mutedBefore { (p.tracks[1].clips[0].muted, gains[0]) = (true, 0) }
        if b == .mutedAfter { (p.tracks[1].clips[last].muted, gains[last]) = (true, 0) }
        if b == .gains || b == .oneFrame {
            let set: [Double] = [-9, 4, -12]
            for (i, dB) in set.enumerated() {
                p.tracks[1].clips[i].gainDB = dB
                gains[i] = pow(10, dB / 20)
            }
        }
        return (p, gains)
    }

    /// Each clip as loud as it is set, in its middle. Nothing at all of a muted one.
    static func wrongLevels(_ p: Project, _ gains: [Double], _ s: [Float]) -> [String] {
        var wrong: [String] = []
        for (c, gain) in zip(p.tracks[1].clips, gains) {
            let quarter = c.duration.seconds / 4, from = c.start.seconds, to = c.end.seconds
            let heard = StretchedSoundTests.level(s, from + quarter, to - quarter), want = gain * 0.4 / 2.0.squareRoot()
            if abs(heard - want) > 0.02 * want { wrong.append("\(c.id): \(heard), not \(want)") }
            guard gain == 0 else { continue }
            // But for the last samples of the clip before it, in another sample rate.
            let all = StretchedSoundTests.level(s, from + 0.001, to - 0.001)
            if all > 0.0001 { wrong.append("\(c.id) is muted, and heard at \(all)") }
        }
        return wrong
    }

    @Test(arguments: Beside.allCases, [48_000.0, 44_100])
    func aClipIsAsLoudAsItIsSet(_ beside: Beside, _ rate: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let a = try await film.tone(rate: rate)
        for speed in [1, 1.5] {
            let (p, gains) = Self.beside(beside, film, a, middle: speed)
            let b = try await film.media.composition(for: p), s = try await ClickFilm.read(b.composition, b.audioMix)
            let wrong = Self.wrongLevels(p, gains, s)
            #expect(wrong == [], "the middle one at \(speed)x")
        }
    }

    @Test(arguments: [Beside.fades, .mutedBefore, .gains], [ExportPreset.Container.mov, .mp4])
    func anExportIsAsLoudAsItIsSet(_ beside: Beside, _ container: ExportPreset.Container) async throws {
        let film = try ClickFilm(), x = try ExportTests()
        defer { film.done() }
        let (p, gains) = Self.beside(beside, film, try await film.tone(), middle: 1.5)
        var preset = x.preset
        (preset.container, preset.audioCodec) = (container, container == .mov ? .pcm : .aac)
        let url = film.folder.appendingPathComponent("film.\(container.rawValue)")
        _ = try await ExportEngine.run(project: p, revision: 1, preset: preset, options: x.options, to: url, media: film.media, cacheFolder: x.cache) { _, _, _ in }
        let s = try await ClickFilm.read(AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        // AAC smears the edge of a muted clip a little; its middle is silent.
        let wrong = container == .mov ? Self.wrongLevels(p, gains, s) : Self.wrongLevels(p, gains, s).filter { !$0.contains("muted") }
        #expect(wrong == [])
    }

    /// The same sound goes on after a split, so it must not step when one half
    /// is louder, wherever between two samples of the file the cut is.
    @Test(arguments: [48_000.0, 44_100], [1, 1.5])
    func aSplitWithTwoGainsDoesNotClick(_ rate: Double, _ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let a = try await film.tone(hz: 120, rate: rate)
        for ticks in [0, 402, 1206] {
            var p = film.project(a, [(0.5, 3 * speed, speed)]), ids = IDGenerator(seed: "cut")
            p.tracks[1].clips[0].sourceStart = Time(seconds: 0.5) + Time(ticks: Int64(ticks))
            for at in [1.0, 2] { _ = p.tracks[1].split(at: Time(seconds: at), ids: &ids) }
            let set: [Double] = [-9, 0, -12]
            var gains: [Double] = []
            for (i, dB) in set.enumerated() {
                p.tracks[1].clips[i].gainDB = dB
                gains.append(pow(10, dB / 20))
            }
            let b = try await film.media.composition(for: p), s = try await ClickFilm.read(b.composition, b.audioMix)
            let wrong = Self.wrongLevels(p, gains, s)
            #expect(wrong == [])
            for c in p.tracks[1].clips.dropFirst() {
                let step = Self.step(s, at: c.start.seconds)
                #expect(step < 0.012, "\(c.id), \(ticks) ticks on")
            }
        }
    }

    private func mixed(_ film: ClickFilm, _ p: Project) async throws -> [Float] {
        let b = try await film.media.composition(for: p)
        return try await ClickFilm.read(b.composition, b.audioMix)
    }

    /// The highest sample between two times.
    private func peak(_ s: [Float], _ from: Double, _ to: Double) -> Float {
        var most: Float = 0
        for i in Int((from * ClickFilm.rate).rounded())..<min(s.count, Int((to * ClickFilm.rate).rounded())) { most = max(most, abs(s[i])) }
        return most
    }

    enum Before: CaseIterable { case gap, shortClip, shortFade, shortClipFaded }

    /// The mixer needs 25 ms to get to nothing. What comes before a muted clip
    /// may leave it less: a frame without sound, a clip of a frame, a short fade.
    @Test(arguments: Before.allCases, [24, 30, 60])
    func aMutedClipIsSilentFromItsFirstSample(_ before: Before, _ fps: Int) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let rate = FrameRate(fps: fps)!, frame = rate.frameDuration
        var p = film.project(try await film.tone(hz: 1000), [(0, 1, 1), (2, 1, 1), (4.01, 1, 1)])
        p.settings.frameRate = rate
        p.tracks[1].clips[0].gainDB = 6
        p.tracks[1].clips[1].gainDB = before == .shortClipFaded ? 6 : -6
        (p.tracks[1].clips[1].duration, p.tracks[1].clips[1].sourceDuration) = (frame, frame)
        p.tracks[1].clips[2].start = Time(seconds: 1) + frame
        if before == .shortClipFaded { p.tracks[1].clips[1].fadeOut = Time(seconds: 1) }
        if before == .gap || before == .shortFade { p.tracks[1].clips.remove(at: 1) }
        if before == .shortFade {
            p.tracks[1].clips[0].fadeOut = Time(seconds: 0.005)
            p.tracks[1].clips[1].start = Time(seconds: 1)
        }
        let last = p.tracks[1].clips.count - 1
        for quiet in [true, false] {
            p.tracks[1].clips[last].muted = quiet
            p.tracks[1].clips[last].gainDB = -12
            let s = try await mixed(film, p), c = p.tracks[1].clips[last]
            let high = peak(s, c.start.seconds, c.end.seconds), want: Float = quiet ? 0 : 0.10048
            #expect(abs(high - want) < 0.0001, "\(quiet ? "muted" : "at -12 dB"): \(high)")
        }
    }

    /// At almost its own speed a clip has a made sound, which no split joins to the clip before it.
    @Test func aQuietClipAtAlmostItsOwnSpeedStartsQuiet() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        var p = film.project(try await film.tone(hz: 1000), [(0, 1, 1), (1, 2, 1)])
        p.tracks[1].clips[1].sourceDuration = Time(ticks: p.tracks[1].clips[1].duration.ticks + 400)
        p.tracks[1].clips[1].gainDB = -60
        let high = peak(try await mixed(film, p), 1, 1.01)
        #expect(high < 0.0005)
    }

    /// Half a split of one frame has no time to go from one level to another, and is at its own.
    @Test(arguments: [48_000.0, 44_100])
    func aFrameOfASplitIsAtItsOwnLevel(_ rate: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        var p = film.project(try await film.tone(hz: 1000, rate: rate), [(0.50213, 3, 1)]), ids = IDGenerator(seed: "cut")
        p.settings.frameRate = .fps60
        let frame = p.settings.frameRate.frameDuration
        for at in [Time(seconds: 1), Time(seconds: 1) + frame] { _ = p.tracks[1].split(at: at, ids: &ids) }
        p.tracks[1].clips[1].gainDB = -60
        // Another sample rate has the last samples of the clip before it in there.
        let s = try await mixed(film, p), edge = rate == ClickFilm.rate ? 0 : 0.001
        let high = peak(s, 1 + edge, 1 + frame.seconds - edge), after = peak(s, 1.045, 1.1)
        #expect(abs(high - 0.0004) < 0.00005)
        #expect(abs(after - 0.4) < 0.001)
    }

    /// Where one half of a split fades, the other goes to or from nothing as well, or the cut clicks.
    @Test(arguments: [48_000.0, 44_100], [1, 1.5])
    func aFadeOnOneSideOfASplitDoesNotClick(_ rate: Double, _ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        var p = film.project(try await film.tone(hz: 120, rate: rate), [(0.50213, 2 * speed, speed)]), ids = IDGenerator(seed: "cut")
        _ = p.tracks[1].split(at: Time(seconds: 1), ids: &ids)
        for fade in [0.005, 0.08] {
            for right in [true, false] {
                var q = p
                if right { q.tracks[1].clips[1].fadeIn = Time(seconds: fade) } else { q.tracks[1].clips[0].fadeOut = Time(seconds: fade) }
                let s = try await mixed(film, q), step = Self.step(s, at: 1)
                // The tone itself has 0.0063.
                #expect(step < 0.0075, "\(fade) s on the \(right ? "right" : "left")")
            }
        }
    }

    /// Clips of different levels lie on different lanes, and AVFoundation would
    /// play the sample after the end of one that starts between two samples.
    @Test func atACutOnlyOneClipIsHeard() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let a = try await film.tone(hz: 120)
        let wave: Double = sin(2 * Double.pi * 120 * 0.002)
        let want = Float(0.4 * pow(10, -0.6) * wave)
        for ticks in 1...4 {
            var p = film.project(a, [(0, 1, 1), (3.002, 1, 1)])
            p.tracks[1].clips[0].sourceStart = Time(ticks: 120_500 + Int64(ticks))
            p.tracks[1].clips[1].gainDB = -12
            let quiet = try await mixed(film, p)[48_000]
            #expect(abs(quiet - want) < 0.0001, "\(ticks) ticks on")
            p.tracks[1].clips[1].muted = true
            let muted = try await mixed(film, p)[48_000]
            #expect(muted == 0, "\(ticks) ticks on")
        }
    }

    /// The export itself asks for the sound and waits for it: nothing is made
    /// before, and the finished film has every click.
    @Test func anExportWithNothingMadeYetIsInStep() async throws {
        let film = try ClickFilm(), x = try ExportTests()
        defer { film.done() }
        let p = film.project(try await film.source(8), [(2, 1, 1), (3, 3, 2), (6, 1, 1)]), url = film.folder.appendingPathComponent("film.mp4")
        _ = try await ExportEngine.run(project: p, revision: 1, preset: x.preset, options: x.options, to: url, media: film.media, cacheFolder: x.cache) { _, _, _ in }
        let a = try await ClickFilm.read(AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        // AAC takes the highest point of a click a few samples off.
        #expect(ClickFilm.outOfStep(p.tracks[1], a, outside: 128) == [])
    }

    @Test(arguments: [ExportPreset.AudioCodec.aac, .pcm])
    func theExportIsInStep(_ codec: ExportPreset.AudioCodec) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(8), [(2, 1, 1), (3, 1, 2), (5, 1, 1)])
        let built = try await film.media.composition(for: p)
        let url = film.folder.appendingPathComponent(codec == .aac ? "a.m4a" : "a.caf")
        _ = try await ExportEngine.renderAudio(built, ExportPreset(videoCodec: .h264, audioCodec: codec), to: url)
        let a = try await ClickFilm.read(AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        #expect(ClickFilm.outOfStep(p.tracks[1], a) == [])
    }
}
