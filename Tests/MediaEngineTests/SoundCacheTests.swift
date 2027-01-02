import AVFoundation
import Darwin
import EditorCore
@testable import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// What can go wrong around the files that hold the sound of clips at another
/// speed: another recording in place of the old one, a spoiled or missing
/// file, a full disk, other programs, an export nobody waits for any more.
@Suite("Sound files that change or fail", .serialized)
struct SoundCacheTests {
    static func pitch(_ b: BuiltComposition) async throws -> Double {
        let a = try await ClickFilm.read(b.composition, b.audioMix), mid = a.dropFirst(a.count / 4).prefix(a.count / 2)
        return Double(zip(mid, mid.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count) * ClickFilm.rate / Double(max(1, mid.count))
    }

    func open(_ p: Project, _ film: ClickFilm) async throws -> EditorSession {
        let s = try EditorSession.create(at: film.folder.appendingPathComponent("p.bombilla"), project: p)
        await film.media.editor.adoptForTesting(s)
        return s
    }

    // MARK: another recording at the same path

    /// The project still remembers the old file: what is there now is heard,
    /// in a session that has played the old one and in a new one.
    @Test func aReplacedFileIsHeard() async throws {
        let film = try ClickFilm(), later = try ClickFilm()
        defer { film.done(); later.done() }
        let p = film.project(try await film.tone(hz: 440), [(1, 3, 1.5)])
        _ = try await open(p, film)
        let old = try await film.media.composition(sound: .exact)
        #expect(abs(try await Self.pitch(old) - 440) < 3)
        _ = try await film.tone(hz: 880, seconds: 7)
        #expect(abs(try await Self.pitch(film.media.composition(sound: .exact)) - 880) < 3, "in the open project")
        #expect(abs(try await Self.pitch(later.media.composition(for: p)) - 880) < 3, "opened again")
    }

    // MARK: spoiled files

    /// A shorter file under the right name is made again, and so is one of the
    /// right size that holds no sound. Both used to end the sound early, or
    /// leave it out, and say nothing.
    @Test(arguments: [false, true])
    func aSpoiledFileIsMadeAgain(_ sameSize: Bool) async throws {
        let film = try ClickFilm(), later = try ClickFilm()
        defer { film.done(); later.done() }
        let p = film.project(try await film.source(8), [(1, 3, 1.5)])
        let first = try await film.media.composition(for: p), want = try await ClickFilm.read(first.composition, first.audioMix)
        let made = try #require(first.sounds.files.values.first), size = try #require(FileStamp(made.path)).size
        if sameSize {
            try FileManager.default.removeItem(at: made)
            try Data(count: Int(size)).write(to: made)
        } else {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!, b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 48_000)!
            b.frameLength = 48_000
            try FileManager.default.removeItem(at: made)
            try { try AVAudioFile(forWriting: made, settings: fmt.settings).write(from: b) }()
            #expect(!first.sounds.isWhole)
        }
        for builder in [film.media, later.media] {
            let again = try await builder.composition(for: p)
            #expect(try await ClickFilm.read(again.composition, again.audioMix) == want)
        }
        #expect(FileStamp(made.path)?.size == size)
    }

    // MARK: how large the cache may get

    /// Any number somebody saved works. Ten billion GB used to crash as soon as a sound was made.
    @Test func anyLimitWorks() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        try film.settings.set(key: "sound.cacheGB", value: .number(1e10))
        #expect(try await film.media.composition(for: film.project(try await film.source(8), [(1, 3, 1.5)])).sounds.isWhole)
        #expect(UserSettings.cacheBytes(4) == 4_000_000_000)
        #expect([1e10, .infinity, .greatestFiniteMagnitude].allSatisfy { UserSettings.cacheBytes($0) == 1_000_000_000_000_000 })
        #expect([-1, 0, -.infinity, .nan].allSatisfy { UserSettings.cacheBytes($0) == 0 })
    }

    /// Two Bombillas on one Mac, as the app and the command line: the one
    /// whose cache is full leaves what the other one plays.
    @Test func anotherOneLeavesWhatIsPlayed() async throws {
        let film = try ClickFilm(), other = try ClickFilm()
        defer { film.done(); other.done() }
        let src = try await film.source(8), ours: Set<String> = [film.id.raw, other.id.raw]
        var mine: BuiltComposition? = try await film.media.composition(for: film.project(src, [(1, 3, 1.5)]))
        let theirs = try await other.media.composition(for: other.project(src, [(1, 1, 2)]))
        try other.settings.set(key: "sound.cacheGB", value: .number(0))
        await other.media.sounds.prune(in: ours)
        #expect(mine?.sounds.isWhole == true && theirs.sounds.isWhole)
        // It was asked, and lets go of nothing of its own.
        await other.media.sounds.prune(in: ours)
        #expect(mine?.sounds.isWhole == true && theirs.sounds.isWhole)
        mine = nil
        await other.media.sounds.prune(in: ours)
        #expect(StretchedSounds.cached(film.id.raw).isEmpty && theirs.sounds.isWhole, "nobody plays it any more")
    }

    /// The same with a program of its own.
    @Test func aLockedFolderOfAnotherProgramIsLeftAlone() async throws {
        let film = try ClickFilm(), other = try ClickFilm()
        defer { film.done(); other.done() }
        _ = try await film.media.composition(for: film.project(try await film.source(8), [(1, 3, 1.5)]))
        try other.settings.set(key: "sound.cacheGB", value: .number(0))
        let holder = Process(), out = Pipe(), stop = Pipe()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        holder.arguments = ["-e", "use Fcntl ':flock'; open(F, '<', $ARGV[0]) or die; flock(F, LOCK_SH) or die; $| = 1; print 'x'; <STDIN>", StretchedSounds.folder(film.id.raw).path]
        (holder.standardOutput, holder.standardInput) = (out, stop)
        try holder.run()
        #expect(out.fileHandleForReading.readData(ofLength: 1) == Data("x".utf8))
        await other.media.sounds.prune(in: [film.id.raw])
        #expect(StretchedSounds.cached(film.id.raw).count == 1)
        try stop.fileHandleForWriting.close()
        holder.waitUntilExit()
        await other.media.sounds.prune(in: [film.id.raw])
        #expect(StretchedSounds.cached(film.id.raw).isEmpty)
    }

    // MARK: an export nobody waits for

    /// A cancelled export makes no more sound, and no film.
    @Test func aCancelledExportStops() async throws {
        let film = try ClickFilm(), x = try ExportTests()
        defer { film.done() }
        let p = film.project(try await film.source(64), (0..<30).map { (Double($0) / 10, 60, 1.22) })
        let url = film.folder.appendingPathComponent("cancelled.mp4"), media = film.media
        let export = Task {
            try await ExportEngine.run(project: p, revision: 1, preset: x.preset, options: x.options, to: url, media: media, cacheFolder: x.cache) { _, _, _ in }
        }
        while await media.sounds.changes == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
        export.cancel()
        await #expect(throws: CancellationError.self) { _ = try await export.value }
        let made = StretchedSounds.cached(film.id.raw).count
        #expect(made < 15, "\(made) of 30 made")
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(StretchedSounds.cached(film.id.raw).count == made && !FileManager.default.fileExists(atPath: url.path), "nothing goes on behind it")
    }

    /// The player waits for the same sounds: they are made all the same.
    @Test func whatThePlayerWaitsForGoesOn() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(64), [(1, 60, 1.22), (2, 60, 1.5)]), media = film.media
        let (told, tell) = AsyncStream<Void>.makeStream()
        await media.sounds.setOnChange { tell.yield() }
        let early = try await media.composition(for: p, sound: .ready)
        let export = Task { try await media.composition(for: p) }
        while await media.sounds.held.count < 2 { await Task.yield() }
        try await Task.sleep(nanoseconds: 20_000_000)
        export.cancel()
        _ = try? await export.value
        for await _ in told { break }
        #expect(early.sounds.pending)
        #expect(try await !media.composition(for: p, sound: .ready).sounds.pending)
    }

    // MARK: in the player

    /// Sound that arrives while the film plays takes the playhead nowhere, and
    /// a seek made in that moment counts.
    @Test @MainActor func thePlayheadNeverGoesBack() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let p = film.project(try await film.source(12), (0..<98).map { (Double($0) * 0.08, 2.9, 1.22) })
        let session = try await open(p, film), player = PlayerController(media: film.media)
        player.player.volume = 0
        await film.media.sounds.setOnChange { await MainActor.run { _ = Task<Void, Never> { await player.rebuild() } } }
        var builds = 0
        player.onRebuild = { builds += 1 }
        await player.follow()
        player.play()
        var last = Time.zero, back = Time.zero
        let until = Date().addingTimeInterval(30)
        while player.built?.sounds.pending != false || last < Time(seconds: 1.5), Date() < until {
            try await Task.sleep(nanoseconds: 2_000_000)
            let now = player.currentTime
            back = Time.max(back, last - now)
            last = now
        }
        #expect(back == .zero, "\(back.seconds) s back")
        #expect(player.built?.sounds.pending == false && player.isPlaying && builds <= 3, "\(builds) rebuilds")
        // The same again, and a seek before the new item has settled.
        for u in StretchedSounds.cached(film.id.raw) { try FileManager.default.removeItem(at: u) }
        let rebuilt = Task { await player.rebuild() }
        await Task.yield()
        let sought = Task { await player.seek(Time(seconds: 40)) }
        _ = (await rebuilt.value, await sought.value)
        while player.built?.sounds.pending != false, Date() < until { try await Task.sleep(nanoseconds: 2_000_000) }
        #expect(player.currentTime >= Time(seconds: 40) && player.currentTime < Time(seconds: 60), "\(player.currentTime.seconds)")
        player.pause()
        player.player.replaceCurrentItem(with: nil)
        try await session.close()
    }

    /// A clip whose sound cannot be made is silent, not a broken film: the
    /// player says which, plays the rest, and stops saying so once it works.
    @Test @MainActor func aMissingSoundIsNotABrokenFilm() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let session = try await open(film.project(try await film.source(8), [(1, 1, 1), (2, 2, 2), (4, 1, 1), (5, 2, 2)]), film)
        let inTheWay = StretchedSounds.folder(film.id.raw)
        try FileManager.default.createDirectory(at: StretchedSounds.cacheRoot, withIntermediateDirectories: true)
        try Data().write(to: inTheWay)
        let player = PlayerController(media: film.media)
        player.player.volume = 0
        await film.media.sounds.setPatience(0.3)
        await film.media.sounds.setOnChange { await MainActor.run { _ = Task<Void, Never> { await player.rebuild() } } }
        await player.follow()
        let until = Date().addingTimeInterval(20)
        while player.soundProblem == nil, Date() < until { try await Task.sleep(nanoseconds: 5_000_000) }
        let said = try #require(player.soundProblem)
        #expect(player.playbackError == nil && said.clip == "c1" && said.others == 1)
        #expect(said.text.contains("“src” at 0:01 and 1 more clip have no sound."), "\(said.text)")
        player.play()
        while player.currentTime < Time(seconds: 0.3), Date() < until { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(player.isPlaying && player.currentTime >= Time(seconds: 0.3))
        player.pause()
        try FileManager.default.removeItem(at: inTheWay)
        while player.soundProblem != nil, Date() < until { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(player.soundProblem == nil && player.built?.sounds.pending == false)
        player.player.replaceCurrentItem(with: nil)
        try await session.close()
    }

    /// Share knows a full disk by these words, and the window says to make room.
    @Test func aFullDiskStaysAFullDisk() throws {
        let folder = FileManager.default.temporaryDirectory
        let full: [Error] = [NSError(domain: NSOSStatusErrorDomain, code: -34), NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)), CocoaError(.fileWriteOutOfSpace)]
        for e in full { #expect(SoundFailure.saving(e, in: folder, needs: 1) == SoundFailure(kind: .space, error: ExportEngine.cacheFull)) }
        #expect(SoundFailure.saving(NSError(domain: "x", code: 1), in: folder, needs: .max).kind == .space, "too little room, whatever it is called")
        #expect(SoundFailure.saving(NSError(domain: "x", code: 1), in: folder, needs: 1).kind == .cache)
    }

    // MARK: one channel

    /// A voice in one channel stays in one channel: in two it would measure 3 LU
    /// louder, and evening out the loudness would make a fast clip quieter.
    @Test func oneChannelMeasuresTheSameAtAnySpeed() async throws {
        let film = try ClickFilm()
        defer { film.done() }
        let mono = try await film.tone(channels: 1, name: "mono"), stereo = try await film.tone(name: "stereo")
        func gain(_ speed: Double) async throws -> (lufs: Double, set: Double) {
            let b = try await film.media.composition(for: film.project(mono, [(1, 3, speed)]))
            let l = try await Loudness.measure(b.composition, audioMix: b.audioMix)
            return (l.integratedLUFS, min(-16 - l.integratedLUFS, -1 - l.samplePeakDBFS))
        }
        let (plain, fast) = (try await gain(1), try await gain(1.5))
        #expect(abs(plain.lufs - fast.lufs) < 0.1 && abs(plain.set - fast.set) < 0.1, "\(plain) \(fast)")
        // Beside a clip in two channels it is as loud as the same clip unsped.
        var p = film.project(mono, [(1, 2, 1), (1, 3, 1.5), (1, 2, 1), (1, 3, 1.5)])
        p.media.append(stereo)
        for i in [2, 3] { p.tracks[1].clips[i].asset = "stereo" }
        let b = try await film.media.composition(for: p), a = try await ClickFilm.read(b.composition, b.audioMix)
        let levels = p.tracks[1].clips.map { StretchedSoundTests.level(a, $0.start.seconds + 0.2, $0.end.seconds - 0.2) }
        #expect(levels.allSatisfy { abs(20 * log10($0 / levels[0])) < 0.1 }, "\(levels)")
        #expect(StretchedSoundTests.scaled(b) == 0)
    }
}
