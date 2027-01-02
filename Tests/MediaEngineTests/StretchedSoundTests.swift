import AVFoundation
import EditorCore
@testable import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// The files that hold the sound of clips at another speed: when they are
/// made, shared, missed and thrown away, and how they sound.
@Suite("Stretched sounds", .serialized)
struct StretchedSoundTests {
    static func scaled(_ b: BuiltComposition) -> Int {
        b.composition.tracks(withMediaType: .audio).flatMap(\.segments).filter { !$0.isEmpty && $0.timeMapping.source.duration != $0.timeMapping.target.duration }.count
    }

    func files(_ film: ClickFilm) -> [String] { StretchedSounds.cached(film.id.raw).map(\.lastPathComponent).sorted() }

    static func tone(_ film: ClickFilm, _ edit: (inout Clip) -> Void = { _ in }, speed: Double) async throws -> Project {
        let u = AudioRenderTests.tone
        let a = MediaAsset(id: "tone", path: u.path, name: "tone", fingerprint: "t", info: try await AVMediaProber().probe(u))
        var p = film.project(a, [(1, 4 * speed, speed)])
        edit(&p.tracks[1].clips[0])
        return p
    }

    static func level(_ a: [Float], _ from: Double, _ to: Double) -> Double {
        let first = min(a.count, max(0, Int(from * 48_000))), s = a[first..<max(first, min(a.count, Int(to * 48_000)))]
        guard !s.isEmpty else { return 0 }
        return (s.reduce(0) { $0 + Double($1 * $1) } / Double(s.count)).squareRoot()
    }

    /// A cut in a fast clip is no change of sound: the halves play one file.
    @Test func splittingChangesNoSample() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        var p = film.project(try await film.source(8), [(1, 5, 1.22), (6, 1, 1)])
        let whole = try await film.media.composition(for: p), before = try await ClickFilm.read(whole.composition, whole.audioMix)
        let made = files(film)
        var ids = IDGenerator(seed: "cut")
        for s in [1.0, 2.5, 1.7] { _ = p.tracks[1].split(at: Time(seconds: s).snapped(to: .fps30), ids: &ids) }
        #expect(p.tracks[1].clips.count == 5)
        let cut = try await film.media.composition(for: p), after = try await ClickFilm.read(cut.composition, cut.audioMix)
        #expect(files(film) == made && made.count == 2, "no new file: one sound, and the edge beside it")
        #expect(before == after)
        #expect(Self.scaled(cut) == 0, "nothing is left for AVFoundation to stretch")
    }

    /// Nor is one in a clip at its own speed that meets a fast one, wherever
    /// between two samples of the file it starts.
    @Test(arguments: [48_000.0, 44_100])
    func splittingBesideAFastClipChangesNoSample(_ rate: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let a = try await film.tone(hz: 5_000, seconds: 8, rate: rate)
        for ticks in 0..<5 {
            var p = film.project(a, [(4, 1.5, 1.5), (1, 2, 1), (5, 1.5, 1.5)])
            p.tracks[1].clips[1].sourceStart = p.tracks[1].clips[1].sourceStart + Time(ticks: Int64(ticks))
            let whole = try await film.media.composition(for: p), before = try await ClickFilm.read(whole.composition, whole.audioMix)
            var ids = IDGenerator(seed: "cut")
            for s in [1.5, 2.2] { _ = p.tracks[1].split(at: Time(seconds: s).snapped(to: .fps30), ids: &ids) }
            let cut = try await film.media.composition(for: p), after = try await ClickFilm.read(cut.composition, cut.audioMix)
            var apart: [Int] = []
            for i in 0..<min(before.count, after.count) where before[i] != after[i] { apart.append(i) }
            #expect(p.tracks[1].clips.count == 5 && before.count == after.count && apart.isEmpty, "\(ticks) ticks: \(apart.count) samples differ from \(apart.first ?? 0)")
        }
    }

    /// Until its sound is made a fast clip is silent and everything else is in
    /// step; then the player is told and plays it.
    @Test func thePlayerNeverStretches() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(8), [(1, 1, 1), (2, 3, 1.5), (5, 1, 1)]), sounds = film.media.sounds
        let (told, tell) = AsyncStream<Void>.makeStream()
        await sounds.setOnChange { tell.yield() }
        let early = try await film.media.composition(for: p, sound: .ready)
        #expect(early.sounds.pending && Self.scaled(early) == 0)
        let a = try await ClickFilm.read(early.composition, early.audioMix)
        #expect(Self.level(a, 1.05, 2.95) == 0, "silent, not out of step")
        for i in [0, 2] { #expect(ClickFilm.lags(p.tracks[1].clips[i], a).allSatisfy { abs($0 ?? 9999) <= 1 }) }
        for await _ in told { break }
        let late = try await film.media.composition(for: p, sound: .ready)
        #expect(!late.sounds.pending && Self.scaled(late) == 0)
        #expect(ClickFilm.outOfStep(p.tracks[1], try await ClickFilm.read(late.composition, late.audioMix)) == [])
        let pictures = try await film.media.composition(for: p, preview: .init())
        #expect(pictures.sounds.files.isEmpty && Self.scaled(pictures) == 0)
    }

    @Test func missingAndClearedFilesAreMadeAgain() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(8), [(1, 3, 1.22)])
        let one = try await film.media.composition(for: p), first = try await ClickFilm.read(one.composition, one.audioMix)
        #expect(one.sounds.isWhole)
        for clear in [false, true] {
            if clear { #expect(try await film.media.sounds.clear(project: film.id.raw)) }
            else { for u in StretchedSounds.cached(film.id.raw) { try FileManager.default.removeItem(at: u) } }
            #expect(!one.sounds.isWhole && files(film).isEmpty)
            let again = try await film.media.composition(for: p)
            #expect(try await ClickFilm.read(again.composition, again.audioMix) == first, "the same samples as before")
        }
    }

    /// The name of a file says everything its samples depend on.
    @Test func anythingThatChangesTheSoundChangesTheKey() {
        let r = SpeedRun(path: "/a.mov", stamp: "1", channels: 2, sourceStart: Time(seconds: 1), sourceDuration: Time(seconds: 2), duration: Time(seconds: 1))
        var all = [r]
        for change in [{ $0.path = "/b.mov" }, { $0.stamp = "2" }, { $0.channels = 1 }, { $0.sourceStart = .zero }, { $0.sourceDuration = Time(seconds: 3) }, { $0.duration = Time(seconds: 2) },
                       { $0.part = .copy }, { $0.fadesIn = false }, { $0.fadesOut = false }] as [(inout SpeedRun) -> Void] {
            var other = r
            change(&other)
            all.append(other)
        }
        #expect(Set(all.map(\.key)).count == all.count)
    }

    /// A file that cannot be read: an export says so, the player goes on
    /// without that sound, and nothing half-made stays.
    @Test func whatCannotBeMadeIsSaid() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let bad = film.folder.appendingPathComponent("bad.mov")
        try Data("no sound".utf8).write(to: bad)
        let run = SpeedRun(path: bad.path, stamp: try #require(FileStamp(bad.path)).text, channels: 2, sourceStart: .zero, sourceDuration: Time(seconds: 2), duration: Time(seconds: 1))
        let sounds = film.media.sounds
        await #expect(throws: EditorError.self) { _ = try await sounds.files([run], project: film.id, need: .exact) }
        let (told, tell) = AsyncStream<Void>.makeStream()
        await sounds.setOnChange { tell.yield() }
        // Whoever waits keeps what it waits for: for nobody nothing is made.
        let waiting = try await sounds.files([run], project: film.id, need: .ready)
        for await _ in told { break }
        #expect(waiting.pending)
        let after = try await sounds.files([run], project: film.id, need: .ready)
        #expect(after.pending && after.problems[run]?.kind == .source && after.problems[run]?.error.message.contains("bad.mov") == true)
        #expect(files(film).isEmpty)
    }

    /// The same project open in the editor, as the player and the loudness see it.
    func open(_ p: Project, _ film: ClickFilm) async throws {
        await film.media.editor.adoptForTesting(try EditorSession.create(at: film.folder.appendingPathComponent("p.bombilla"), project: p))
    }

    /// The player hears why a sound is missing, and has it once it can be made.
    @Test func aFailureReachesThePlayerAndPasses() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        try await open(film.project(try await film.source(8), [(1, 1, 1), (2, 2, 2)]), film)
        // A file where the folder should be: nothing can be written.
        let inTheWay = StretchedSounds.cacheRoot.appendingPathComponent(film.id.raw)
        try FileManager.default.createDirectory(at: StretchedSounds.cacheRoot, withIntermediateDirectories: true)
        try Data().write(to: inTheWay)
        let (told, tell) = AsyncStream<Void>.makeStream()
        await film.media.sounds.setOnChange { tell.yield() }
        await film.media.sounds.setPatience(0.3)
        var changes = told.makeAsyncIterator()
        #expect(try await film.media.composition().soundProblem == nil)
        await changes.next()
        let why = try #require(try await film.media.composition().soundProblem)
        #expect(why.clip == "c1" && why.name == "src" && why.others == 0 && why.why.kind == .cache)
        #expect(why.text.contains("“src” at 0:01 has no sound") && why.text.contains("Bombilla/sound"), "\(why.text)")
        try FileManager.default.removeItem(at: inTheWay)
        await changes.next()
        let now = try await film.media.composition()
        #expect(now.soundProblem == nil && !now.sounds.pending, "tried again by itself")
    }

    /// A file somebody else deleted: the open film does not go on with a hole in it.
    @Test func aFileDeletedByOthersIsNoticed() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        try await open(film.project(try await film.source(8), [(1, 1, 1), (2, 2, 2)]), film)
        let one = try await film.media.composition(sound: .exact)
        #expect(try await film.media.composition(sound: .exact).composition === one.composition)
        for u in StretchedSounds.cached(film.id.raw) { try FileManager.default.removeItem(at: u) }
        let two = try await film.media.composition(sound: .exact)
        #expect(two.composition !== one.composition && two.sounds.isWhole && files(film).count == 2)
    }

    /// A file just made, which no composition plays yet: the one that waits
    /// for it holds it, or a full cache would throw it away and make it again for ever.
    @Test func whatThePlayerWaitsForIsHeld() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(8), [(1, 1, 1), (2, 2, 2)])
        let (told, tell) = AsyncStream<Void>.makeStream()
        await film.media.sounds.setOnChange { tell.yield() }
        let early = try await film.media.composition(for: p, sound: .ready)
        for await _ in told { break }
        let made = StretchedSounds.cached(film.id.raw).map(\.lastPathComponent), held = await film.media.sounds.held
        #expect(made.count == 2 && made.allSatisfy { m in held.contains { $0.hasSuffix(m) } })
        #expect(early.sounds.pending)
    }

    /// An export that waits for a lot of sound does not hold up an edit in the player.
    @Test func thePlayerDoesNotWaitForAnExport() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let src = try await film.source(64), long = film.project(src, (0..<12).map { (Double($0) * 0.1, 60, 1.22) })
        let exported = Task { _ = try await film.media.composition(for: long); return Date() }
        while await film.media.sounds.changes == 0 { await Task.yield() }
        _ = try await film.media.composition(for: film.project(src, [(1, 1, 1), (2, 1, 2)]), sound: .ready)
        let shown = Date()
        #expect(try await exported.value > shown)
    }

    @Test(arguments: [0.5, 1.22, 2])
    func pitchAndLevelStay(_ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = try await Self.tone(film, speed: speed)
        let b = try await film.media.composition(for: p), a = try await ClickFilm.read(b.composition, b.audioMix), mid = a[48_000..<144_000]
        let turns = zip(mid, mid.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        #expect(abs(Double(turns) / 2 - 440) < 3, "\(Double(turns) / 2) Hz")
        #expect(abs(20 * log10(Self.level(a, 1, 3) / AudioRenderTests.full)) < 0.5)
    }

    @Test func gainsFadesAndMuteWorkOnAFastClip() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        func read(_ edit: (inout Clip) -> Void) async throws -> [Float] {
            let b = try await film.media.composition(for: try await Self.tone(film, edit, speed: 1.22))
            return try await ClickFilm.read(b.composition, b.audioMix)
        }
        let plain = try await read { _ in }, loud = try await read { $0.gainDB = 6 }
        #expect(abs(20 * log10(Self.level(loud, 1, 3) / Self.level(plain, 1, 3)) - 6) < 0.1, "above 0 dB")
        let faded = try await read { $0.fadeIn = Time(seconds: 1); $0.fadeOut = Time(seconds: 1) }
        #expect(Self.level(faded, 0, 0.05) < 0.03 && Self.level(faded, 3.95, 4) < 0.03)
        #expect(abs(Self.level(faded, 0.45, 0.55) - AudioRenderTests.full / 2) < 0.03)
        #expect(abs(Self.level(faded, 1.5, 2.5) - Self.level(plain, 1.5, 2.5)) < 0.001)
        let made = files(film)
        #expect(made.count == 1, "gains and fades are not in the file")
        #expect(try await read { $0.muted = true }.allSatisfy { $0 == 0 })
        #expect(files(film) == made)
    }

    /// A camera's compressed sound, raised above 0 dB, beside fast clips of it
    /// and of a file in one channel. On one track with the made files, which
    /// are not compressed, the gain stopped the reader and the player for good.
    @Test func aGainAboveZeroBesideAFastClip() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let mono = try Self.mono(film)
        var p = film.project(try await film.source(8, aac: true), [(1, 1, 1), (2, 2, 2), (4, 1, 1), (0, 1.5, 1.5), (5, 1, 1)])
        p.media.append(MediaAsset(id: "mono", path: mono.path, name: "mono", fingerprint: "m", info: try await AVMediaProber().probe(mono)))
        p.tracks[1].clips[3].asset = "mono"
        let plain = try await film.media.composition(for: p), a = try await ClickFilm.read(plain.composition, plain.audioMix)
        for i in p.tracks[1].clips.indices { p.tracks[1].clips[i].gainDB = 6 }
        let loud = try await film.media.composition(for: p), b = try await ClickFilm.read(loud.composition, loud.audioMix)
        #expect(a.count == b.count && a.count >= 5 * 48_000)
        for (i, c) in p.tracks[1].clips.enumerated() {
            let (from, to) = (c.start.seconds + 0.02, c.end.seconds - 0.02)
            #expect(abs(20 * log10(Self.level(b, from, to) / Self.level(a, from, to)) - 6) < 0.1, "clip \(i)")
            if i != 3 { #expect(ClickFilm.lags(c, b).allSatisfy { abs($0 ?? 9999) <= (c.speed == 1 ? 1 : 160) }, "clip \(i)") }
        }
        #expect(abs(20 * log10(Self.level(a, 3.2, 3.8) / AudioRenderTests.full)) < 0.5, "one channel is as loud in both")
        try await Self.plays(loud)
    }

    /// The player gets going and through to the end, without a sound in the room.
    @MainActor static func plays(_ b: BuiltComposition) async throws {
        let item = AVPlayerItem(asset: b.composition)
        item.audioMix = b.audioMix
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        player.rate = 2
        let until = Date().addingTimeInterval(30)
        while player.currentTime().seconds < b.duration.seconds - 0.1, Date() < until { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(player.currentTime().seconds >= b.duration.seconds - 0.1, "stuck at \(player.currentTime().seconds) s")
        player.pause()
    }

    /// Two seconds of 440 Hz in one channel, at another sample rate.
    static func mono(_ film: ClickFilm) throws -> URL {
        let u = film.folder.appendingPathComponent("mono.wav"), fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 88_200)!
        b.frameLength = 88_200
        for i in 0..<88_200 { b.floatChannelData![0][i] = Float(0.5 * sin(2 * .pi * 440 * Double(i) / 44_100)) }
        try AVAudioFile(forWriting: u, settings: fmt.settings).write(from: b)
        return u
    }

    /// A held frame, or 100 times: too slow or too fast to hear, and the
    /// clips around it sound as they should. The reader gave no sound at all.
    @Test(arguments: [0.01, 60])
    func aSpeedBeyondHearingIsSilentAlone(_ speed: Double) async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(64), [(1, 1, 1), (2, speed, speed), (3, 1, 1)])
        let b = try await film.media.composition(for: p), a = try await ClickFilm.read(b.composition, b.audioMix)
        #expect(Self.level(a, 1.01, 1.99) == 0)
        for i in [0, 2] { #expect(ClickFilm.lags(p.tracks[1].clips[i], a).allSatisfy { abs($0 ?? 9999) <= 1 }) }
    }

    /// Nothing but fast clips that are muted, or not made yet: silence, as long
    /// as the film, and not an error.
    @Test func aTrackWithNothingToHearStillReads() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        var p = film.project(try await film.source(8), [(1, 2, 2), (3, 1, 0.5)])
        let pending = try await film.media.composition(for: p, sound: .ready)
        for i in 0...1 { p.tracks[1].clips[i].muted = true }
        let muted = try await film.media.composition(for: p)
        for b in [pending, muted] {
            let u = film.folder.appendingPathComponent("\(UUID().uuidString).m4a")
            #expect(try await ExportEngine.renderAudio(b, ExportPreset(videoCodec: .h264), to: u) != nil)
            #expect(try await ClickFilm.read(b.composition, b.audioMix).allSatisfy { $0 == 0 })
        }
    }

    /// Source sound that ends before its clip does, in one channel.
    @Test func sourcesThatAreShortOrMono() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let u = try Self.mono(film)
        let a = MediaAsset(id: "mono", path: u.path, name: "mono", fingerprint: "m", info: try await AVMediaProber().probe(u))
        let p = film.project(a, [(0, 3, 1.5)])
        let c = try await film.media.composition(for: p), s = try await ClickFilm.read(c.composition, c.audioMix)
        #expect(abs(20 * log10(Self.level(s, 0.2, 1.2) / AudioRenderTests.full)) < 0.5)
        #expect(Self.level(s, 1.45, 1.95) < 0.001, "silence after its end")
    }
}
