import AVFoundation
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// The player of the open project, driven as the app and agents drive it:
/// seeks to random frames land exactly on them and show that frame's
/// picture (cuts, leading frames of open-GOP video, double speed); an edit
/// keeps the playhead; color-only edits do not rebuild; the length is the
/// timeline's. Uses the numbered fixture, so every picture can be named.
@Suite("Player", .serialized)
@MainActor
struct PlayerTests {
    nonisolated static let fixture = OpenGOPTests.fixture
    func f(_ n: Int) -> Time { Time(ticks: Int64(n) * 8000) }

    struct Rig {
        let editor: Editor
        let session: EditorSession
        let media: MediaContext
        let player: PlayerController
        let output: AVPlayerItemVideoOutput
    }

    /// Clips as in OpenGOPTests: a, b and d start on leading frames, c is double speed.
    static let layout: [(id: String, at: Int, source: Int, frames: Int, speed: Int)] = [
        ("a", 0, 75, 15, 1), ("b", 15, 30, 15, 1), ("c", 30, 94, 8, 2), ("d", 38, 62, 15, 1),
    ]

    /// The source frame number the timeline shows at frame `n`.
    static func expected(_ n: Int) -> Int {
        let c = layout.first { n >= $0.at && n < $0.at + $0.frames }!
        return (c.source + (n - c.at) * c.speed) % 100
    }

    func rig(follow: Bool = true) async throws -> Rig {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-pl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let editor = Editor(settings: try UserSettingsStore(directory: dir.appendingPathComponent("home")), prober: AVMediaProber())
        let s = try await editor.createProject(at: dir.appendingPathComponent("p.bombilla").path, name: "player",
                                               settings: ProjectSettings(width: 320, height: 240, frameRate: .fps30, dynamicRange: .sdr))
        let info = try await AVMediaProber().probe(Self.fixture)
        let main = try #require(await s.project.tracks.first { $0.kind == .main }).id
        var cmds: [any EditorCommand] = [AddMedia(assets: [MediaAsset(id: "src", path: Self.fixture.path, name: "src", fingerprint: "fixture", info: info)])]
        // At normal speed first (c then lasts 16 frames), so d goes in after c is sped up.
        for c in Self.layout where c.id != "d" {
            cmds.append(AddClip(track: main, asset: "src", start: f(c.at), sourceStart: f(c.source), sourceDuration: f(c.frames * c.speed), id: EntityID(c.id)))
        }
        try await s.apply(cmds)
        try await s.apply([SetClipSpeed(ids: ["c"], speed: 2)])
        let d = Self.layout[3]
        try await s.apply([AddClip(track: main, asset: "src", start: f(d.at), sourceStart: f(d.source), sourceDuration: f(d.frames), id: "d")])
        let media = MediaContext(editor: editor)
        let player = PlayerController(media: media)
        if follow { await player.follow() } else { await player.rebuild() }
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        player.player.currentItem?.add(out)
        return Rig(editor: editor, session: s, media: media, player: player, output: out)
    }

    /// The source frame number in the picture the player has at its playhead.
    func shown(_ r: Rig, at want: Time, duringFrame: Bool = false) async throws -> Int? {
        guard let item = r.player.player.currentItem else { return nil }
        if !item.outputs.contains(r.output) { item.add(r.output) }
        let t = item.currentTime()
        for _ in 0..<200 {
            var shownAt = CMTime.invalid
            // Only a picture made for this very frame counts, not one left from before.
            // One that is to be drawn again (`LateFrames`) is replaced within
            // milliseconds; the one the player settles on is never marked.
            if let pb = r.output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: &shownAt),
               shownAt.isNumeric, !LateFrames.isMarked(pb),
               duringFrame ? (want.seconds..<(want + f(1)).seconds).contains(shownAt.seconds) : abs(shownAt.seconds - want.seconds) < 0.5 / 30 {
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
                let row = CVPixelBufferGetBytesPerRow(pb)
                let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
                let x = CVPixelBufferGetWidth(pb) / 2, y = CVPixelBufferGetHeight(pb) / 2
                let g = Double(p[y * row + x * 4 + 1]) / 255   // green ≈ luma for a gray picture
                return OpenGOPTests.frameNumber(g)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    /// What is held or dragged here goes into the player's table. A saved still
    /// and an agent's frame have one of their own, also when the picture is the
    /// same (SDR, full size), and so has whoever listens for late frames.
    @Test func whatIsHeldStaysInThePlayer() async throws {
        let r = try await rig()
        var look = Look(id: "look_h", name: "h")
        look.exposure = 40
        try await r.session.apply([PutLook(look: look), AssignLook(look: look.id, clips: ["a"])])
        await r.player.rebuild()
        let mine = try #require(r.player.built), others = try await r.media.composition()
        #expect(mine.live !== others.live && mine.late !== others.late)
        #expect(mine.live.current("look_h") == LookUniforms(look) && others.live.current("look_h") == LookUniforms(look))

        var held = await r.session.project
        held.looks[0].enabled = false
        r.player.previewLive(held)
        let during = try await r.media.composition()
        #expect(mine.live.current("look_h") == LookUniforms(held.looks[0]))
        #expect(during.live.current("look_h") == LookUniforms(look))
        // A change saved by someone else reaches both, without a rebuild.
        var change = UpdateLook(id: "look_h")
        change.exposure = -20
        look.exposure = -20
        try await r.session.apply([change])
        await r.player.rebuild()
        let after = try await r.media.composition()
        #expect(r.player.built?.live === mine.live && after.live === others.live)
        #expect(mine.live.current("look_h") == LookUniforms(look) && after.live.current("look_h") == LookUniforms(look))
        try await r.editor.closeProject()
    }

    @Test func lengthIsTheTimeline() async throws {
        let r = try await rig()
        #expect(r.player.duration == f(53))
        #expect(r.player.lastError == nil)
        try await r.editor.closeProject()
    }

    @Test(.timeLimit(.minutes(2))) func randomSeeksLandOnTheirFrame() async throws {
        let r = try await rig()
        var g = SplitMix64Player(42)
        // Every cut and its neighbors, then random frames.
        var frames = [0, 1, 14, 15, 16, 17, 29, 30, 31, 37, 38, 39, 40, 52]
        for _ in 0..<40 { frames.append(Int.random(in: 0..<53, using: &g)) }
        var wrong: [String] = []
        var stills = 0
        for n in frames {
            await r.player.seek(f(n))
            if r.player.currentTime != f(n) { wrong.append("seek \(n): playhead at \(r.player.currentTime.seconds * 30)") ; continue }
            if let built = r.player.built, built.inOrderStart(at: f(n)) != nil || built.prerolled(at: f(n)) != nil {
                // A leading frame of open-GOP video: the player cannot show it
                // on its own, so the app lays the exact frame over it
                // (FrameCapture, checked frame by frame in OpenGOPTests).
                stills += 1
                continue
            }
            let got = try await shown(r, at: f(n))
            if got == nil { wrong.append("frame \(n): the player gave no picture for it") }
            if let got, got != Self.expected(n) {
                wrong.append("frame \(n): shows source \(got), should be \(Self.expected(n))")
            }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        #expect(stills > 0 && stills < frames.count / 2, "most frames come straight from the player")
        try await r.editor.closeProject()
    }

    /// An overlay over the main track: on macOS 27 one jump in three drew a
    /// track from the frame it showed before, and left it (#29).
    @Test(.timeLimit(.minutes(2))) func seeksWithAnOverlayLandOnTheirFrame() async throws {
        let r = try await rig()
        try await r.session.apply([AddTrack(kind: .overlay, id: "over"),
                                   AddClip(track: "over", asset: "src", start: f(0), sourceStart: f(100), sourceDuration: f(53), id: "o")])
        await r.player.rebuild()
        // Leading frames inside a clip (29 to 31 of every 32) never come out of a jump, on any macOS.
        let frames = (0..<53).filter { (100 + $0) % 32 < 29 && r.player.built?.inOrderStart(at: f($0)) == nil }
        var g = SplitMix64Player(29)
        var wrong: [String] = []
        for _ in 0..<120 {
            let n = frames.randomElement(using: &g)!
            await r.player.seek(f(n))
            let got = try await shown(r, at: f(n))
            if got != n { wrong.append("frame \(n): shows source \(got.map(String.init) ?? "nothing"), should be \(n)") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        try await r.editor.closeProject()
    }

    /// Jumps `before` → `leading` → the frame looked at. A jump onto a leading
    /// frame inside a clip leaves the picture from before (#44), so that one is
    /// not asserted; the jump after it must not keep that picture.
    func wrongAfterLeadingFrames(_ r: Rig, _ jumps: [(before: Int, leading: Int, n: Int)], resting: Int = 0, source: (Int) -> Int) async throws -> [String] {
        var wrong: [String] = []
        for i in 0..<jumps.count * 4 {
            let (before, leading, n) = jumps[i % jumps.count]
            await r.player.seek(f(before))
            _ = try await shown(r, at: f(before))
            await r.player.seek(f(leading))
            if resting > 0 { try await Task.sleep(for: .milliseconds(resting)) }
            await r.player.seek(f(n))
            let got = try await shown(r, at: f(n))
            if got != source(n) { wrong.append("\(before) → \(leading) → \(n): shows source \(got.map(String.init) ?? "nothing"), should be \(source(n))") }
        }
        return wrong
    }

    /// Here the picture from before is only one frame old.
    @Test(.timeLimit(.minutes(1))) func theJumpAfterALeadingFrameLandsOnItsFrame() async throws {
        let r = try await rig()
        try await r.session.apply([AddTrack(kind: .overlay, id: "over"),
                                   AddClip(track: "over", asset: "src", start: f(0), sourceStart: f(100), sourceDuration: f(53), id: "o")])
        await r.player.rebuild()
        let wrong = try await wrongAfterLeadingFrames(r, [(18, 25, 19), (22, 26, 23), (20, 27, 21)], resting: 150) { $0 }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        try await r.editor.closeProject()
    }

    /// A single track does it too, going on at once into another clip.
    @Test(.timeLimit(.minutes(1))) func theJumpAfterALeadingFrameLandsInAnotherClip() async throws {
        let r = try await rig()
        let main = try #require(await r.session.project.tracks.first { $0.kind == .main }).id
        let clips: [(at: Int, source: Int, frames: Int)] = [(0, 5, 20), (20, 100, 24), (44, 34, 30), (74, 70, 20)]
        var cmds: [any EditorCommand] = [RemoveClips(ids: Self.layout.map { EntityID($0.id) })]
        for (i, c) in clips.enumerated() {
            cmds.append(AddClip(track: main, asset: "src", start: f(c.at), sourceStart: f(c.source), sourceDuration: f(c.frames), id: EntityID("x\(i)")))
        }
        try await r.session.apply(cmds)
        await r.player.rebuild()
        #expect(r.player.built?.composition.tracks(withMediaType: .video).count == 1)
        let wrong = try await wrongAfterLeadingFrames(r, [(35, 73, 45), (16, 71, 32), (67, 71, 20), (41, 72, 30)]) { n in
            let c = clips.last { $0.at <= n }!
            return (c.source + n - c.at) % 100
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        try await r.editor.closeProject()
    }

    /// The numbered fixture with one second per frame from frame 100 on, so its
    /// average rate says nothing about the part in use. Made from it with ffmpeg
    /// -c copy -bsf:v "setts=pts=PTS+max(0\,PTS-51200)*29:dts=DTS+max(0\,DTS-51200)*29:duration=if(gte(DTS\,51200)\,15360\,512)"
    nonisolated static let slowTail = fixture.deletingLastPathComponent().appendingPathComponent("opengop_slow_tail.mov")

    @Test(.timeLimit(.minutes(1))) func aSlowPartElsewhereInTheFileHidesNoOldFrame() async throws {
        let r = try await rig()
        let info = try await AVMediaProber().probe(Self.slowTail)
        let main = try #require(await r.session.project.tracks.first { $0.kind == .main }).id
        try await r.session.apply([RemoveClips(ids: Self.layout.map { EntityID($0.id) }),
                                   AddMedia(assets: [MediaAsset(id: "slow", path: Self.slowTail.path, name: "slow", fingerprint: "slow", info: info)]),
                                   AddClip(track: main, asset: "slow", start: f(0), sourceStart: f(0), sourceDuration: f(60), id: "m"),
                                   AddTrack(kind: .overlay, id: "over"),
                                   AddClip(track: "over", asset: "slow", start: f(0), sourceStart: f(36), sourceDuration: f(60), id: "o")])
        await r.player.rebuild()
        var wrong: [String] = []
        let jumps: [Int] = [21, 33, 3, 33, 23, 34, 3, 34]
        for i in 0..<jumps.count * 3 {
            let n = jumps[i % jumps.count]
            await r.player.seek(f(n))
            let got = try await shown(r, at: f(n))
            if got != 36 + n { wrong.append("frame \(n): shows source \(got.map(String.init) ?? "nothing"), should be \(36 + n)") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        try await r.editor.closeProject()
    }

    /// The numbered fixture with another edit list, as QuickTime writes it for a
    /// movie cut or slowed down without encoding: same samples. Each edit lasts
    /// `ms` (in units of 1/`scale` s) and plays from `frame` on (nil: nothing) at `speed`.
    nonisolated static func fixture(edits: [(ms: Int, frame: Double?, speed: Double)], scale: Int = 1000) throws -> URL {
        var d = try Data(contentsOf: fixture)
        func at(_ box: String) throws -> Int { try #require(d.range(of: Data(box.utf8))).lowerBound }
        func bytes(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).bigEndian) { Data($0) } }
        func put(_ v: Int, _ i: Int) { d.replaceSubrange(i..<i + 4, with: bytes(v)) }
        for box in ["moov", "trak", "edts", "elst"] {
            let i = try at(box) - 4
            put(d[i..<i + 4].reduce(0) { $0 << 8 | Int($1) } + 12 * (edits.count - 1), i)
        }
        let ms: Int = edits.reduce(0) { $0 + $1.ms }
        put(scale, try at("mvhd") + 16)
        put(ms, try at("mvhd") + 20)
        put(ms, try at("tkhd") + 24)
        let list = try at("elst") + 8
        // A frame is 512 long, and the first one is at 1024.
        let entries: [Data] = edits.map { e in
            bytes(e.ms) + bytes(e.frame.map { 1024 + Int($0 * 512) } ?? -1) + bytes(Int(e.speed * 65536))
        }
        d.replaceSubrange(list..<list + 16, with: bytes(edits.count) + entries.joined())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-edits-\(UUID().uuidString).mov")
        try d.write(to: url)
        return url
    }

    nonisolated static func fixture(playing rate: Double) throws -> URL {
        try fixture(edits: [(ms: rate < 1 ? 8000 : Int(8000 / rate), frame: 0, speed: rate)])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [0.5, 2]) func aFileWithASpeedOfItsOwnHidesNoOldFrame(rate: Double) async throws {
        let file = try Self.fixture(playing: rate)
        defer { try? FileManager.default.removeItem(at: file) }
        let r = try await rig()
        let info = try await AVMediaProber().probe(file)
        let main = try #require(await r.session.project.tracks.first { $0.kind == .main }).id
        try await r.session.apply([RemoveClips(ids: Self.layout.map { EntityID($0.id) }),
                                   AddMedia(assets: [MediaAsset(id: "own", path: file.path, name: "own", fingerprint: "own", info: info)]),
                                   AddClip(track: main, asset: "own", start: f(0), sourceStart: f(0), sourceDuration: f(60), id: "m"),
                                   AddTrack(kind: .overlay, id: "over"),
                                   AddClip(track: "over", asset: "own", start: f(0), sourceStart: f(36), sourceDuration: f(60), id: "o")])
        await r.player.rebuild()
        var wrong: [String] = []
        let jumps: [Int] = [21, 33, 40, 33, 21, 33, 3, 33]
        for i in 0..<jumps.count * 3 {
            let n = jumps[i % jumps.count]
            await r.player.seek(f(n))
            let got = try await shown(r, at: f(n))
            let want = Int(Double(36 + n) * rate) % 100
            if got != want { wrong.append("frame \(n): shows source \(got.map(String.init) ?? "nothing"), should be \(want)") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        try await r.editor.closeProject()
    }

    /// Source 58.75 starts an edit of the file at half speed on frame 19. The
    /// picture left from 18, the edit before, is one frame old there.
    @Test(.timeLimit(.minutes(1))) func anEditOfTheFileThatBeginsInsideAFrameHidesNoOldFrame() async throws {
        let file = try Self.fixture(edits: [(1833, 0, 1), (5000, 58.75, 0.5)])
        defer { try? FileManager.default.removeItem(at: file) }
        let r = try await rig()
        let info = try await AVMediaProber().probe(file)
        let main = try #require(await r.session.project.tracks.first { $0.kind == .main }).id
        try await r.session.apply([RemoveClips(ids: Self.layout.map { EntityID($0.id) }),
                                   AddMedia(assets: [MediaAsset(id: "own", path: file.path, name: "own", fingerprint: "own", info: info)]),
                                   AddClip(track: main, asset: "own", start: f(0), sourceStart: f(0), sourceDuration: f(60), id: "m"),
                                   AddTrack(kind: .overlay, id: "over"),
                                   AddClip(track: "over", asset: "own", start: f(0), sourceStart: f(36), sourceDuration: f(60), id: "o")])
        await r.player.rebuild()
        let wrong = try await wrongAfterLeadingFrames(r, [(18, 25, 19)], resting: 150) { _ in 58 }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        try await r.editor.closeProject()
    }

    /// A notice still on its way when its composition is replaced draws nothing.
    @Test(.timeLimit(.minutes(1))) func aNoticeFromAReplacedCompositionIsIgnored() async throws {
        let r = try await rig()
        await r.player.seek(f(20))
        let old = try #require(r.player.built)
        try await r.session.apply([SlipClip(id: "b", by: f(1))])
        await r.player.rebuild()
        let now = try #require(r.player.built)
        #expect(now.late !== old.late)
        _ = try await shown(r, at: f(20))
        func drawsAgain(after notice: LateFrames) async throws -> Bool {
            let t = try #require(r.player.player.currentItem).currentTime()
            _ = r.output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
            notice.drew(f(20))
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(10))
                if r.output.hasNewPixelBuffer(forItemTime: t) { return true }
            }
            return false
        }
        let fromOld = try await drawsAgain(after: old.late), fromNow = try await drawsAgain(after: now.late)
        #expect(!fromOld)
        #expect(fromNow, "the same notice from the composition on screen does")
        try await r.editor.closeProject()
    }

    /// Frame 35 is drawn until the player gives up on it, then a slip edit puts
    /// an ordinary frame there. Every later return to it starts afresh.
    @Test(.timeLimit(.minutes(1))) func aFrameGivenUpOnIsRepairedAfterAnEdit() async throws {
        let r = try await rig()
        try await r.session.apply([AddTrack(kind: .overlay, id: "over"),
                                   AddClip(track: "over", asset: "src", start: f(0), sourceStart: f(26), sourceDuration: f(53), id: "o")])
        await r.player.rebuild()
        await r.player.seek(f(18))
        _ = try await shown(r, at: f(18))
        await r.player.seek(f(35))   // source 61, a leading frame
        try await Task.sleep(for: .milliseconds(400))
        try await r.session.apply([SlipClip(id: "o", by: f(74))])
        await r.player.rebuild()
        var wrong: [String] = []
        for i in 0..<12 {
            r.player.setLoop(TimeRange(start: f(20), duration: f(8)))
            r.player.play()
            try await Task.sleep(for: .milliseconds(65))
            r.player.pause()
            r.player.setLoop(nil)
            try await Task.sleep(for: .milliseconds(70))
            await r.player.seek(f(35))
            let got = try await shown(r, at: f(35))
            if got != 35 { wrong.append("return \(i): shows source \(got.map(String.init) ?? "nothing")") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
        try await r.editor.closeProject()
    }

    /// Stepping in order can pass a target that starts a clip on a leading
    /// frame; the playhead must still stand on the cut (found in the app:
    /// one frame late with two clips and the player in a window).
    @Test func seekingToACutOnALeadingFrameLandsOnIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-cut-\(UUID().uuidString)")
        let editor = Editor(settings: try UserSettingsStore(directory: dir.appendingPathComponent("home")), prober: AVMediaProber())
        let s = try await editor.createProject(at: dir.appendingPathComponent("p.bombilla").path, name: "cut",
                                               settings: ProjectSettings(width: 320, height: 240, frameRate: .fps30, dynamicRange: .sdr))
        let main = try #require(await s.project.tracks.first { $0.kind == .main }).id
        try await s.apply([AddMedia(assets: [MediaAsset(id: "src", path: Self.fixture.path, name: "src", fingerprint: "fixture", info: try await AVMediaProber().probe(Self.fixture))]),
                           AddClip(track: main, asset: "src", start: f(0), sourceStart: f(75), sourceDuration: f(15), id: "a"),
                           AddClip(track: main, asset: "src", start: f(15), sourceStart: f(30), sourceDuration: f(15), id: "b")])
        let player = PlayerController(media: MediaContext(editor: editor))
        let layer = AVPlayerLayer(player: player.player)
        layer.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        await player.follow()
        var wrong: [String] = []
        for n in [15, 20, 15, 16, 15, 14, 15, 0, 15] {
            await player.seek(f(n))
            try await Task.sleep(nanoseconds: 300_000_000)
            if player.currentTime != f(n) { wrong.append("seek \(n): playhead at \(player.currentTime.seconds * 30)") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: ", "))")
        withExtendedLifetime(layer) {}
        try await editor.closeProject()
    }

    @Test func stepsMoveOneFrame() async throws {
        let r = try await rig()
        await r.player.seek(f(10))
        for n in 11...20 {
            await r.player.seek(r.player.currentTime + f(1))
            #expect(r.player.currentTime == f(n))
        }
        await r.player.seek(f(60))
        #expect(r.player.currentTime == f(53), "a seek past the end stops at the end")
        await r.player.seek(Time(seconds: -1))
        #expect(r.player.currentTime == .zero, "a seek before 0 stops at 0")
        try await r.editor.closeProject()
        await r.player.follow()

        // Step while the first composition of a different-rate film is on its way.
        let path = r.session.url.deletingLastPathComponent().appendingPathComponent("next.bombilla")
        let next = try await r.editor.createProject(at: path.path, name: "Next",
            settings: ProjectSettings(width: 320, height: 240, frameRate: .fps60, dynamicRange: .sdr))
        let main = try #require(await next.project.tracks.first { $0.kind == .main }).id
        let asset = try #require(await r.session.project.media.first)
        try await next.apply([AddMedia(assets: [asset]), AddClip(track: main, asset: asset.id, start: .zero, sourceStart: .zero, sourceDuration: f(10))])
        let opening = Task.immediate { @MainActor in await r.player.follow() }
        await r.player.step(frames: 1)
        await opening.value
        #expect(r.player.currentTime == FrameRate.fps60.frameDuration, "the first step uses the new film’s rate")
        try await r.editor.closeProject()
    }

    /// Finish the fourth append's build after the fifth edit and the seek.
    /// Deliver it by hand so the test does not depend on decoder speed.
    func seekAfterFiveAppends() async throws -> Rig {
        let r = try await rig(follow: false)
        let main = try #require(await r.session.project.tracks.first { $0.kind == .main }).id
        func append(_ i: Int) async throws {
            try await r.session.apply([AddClip(track: main, asset: "src", start: f(53 + i * 8),
                                               sourceStart: f(3 + i * 3), sourceDuration: f(8))])
        }
        for i in 0..<4 { try await append(i) }
        let revision = await r.session.revision
        let shorter = try await r.media.composition(preview: r.player.previewMode)
        try await append(4)
        await r.player.seek(f(89))
        await r.player.install(shorter, from: revision)
        #expect(r.player.duration == f(85))
        #expect(r.player.currentTime == f(89), "the shorter build must keep the requested time")
        return r
    }

    @Test func seekPastTheOldEndAfterFiveAppends() async throws {
        let r = try await seekAfterFiveAppends()
        await r.player.rebuild()
        #expect(r.player.currentTime == f(89))
        #expect(try await shown(r, at: f(89)) == 19)
        try await r.editor.closeProject()
    }

    @Test func undoAfterFiveAppendsMakesTheShorterEndFinal() async throws {
        let r = try await seekAfterFiveAppends()
        try await r.session.undo()
        await r.player.rebuild()
        #expect(r.player.currentTime == f(85))
        try await r.session.redo()
        await r.player.rebuild()
        #expect(r.player.currentTime == f(85), "the old request must not come back")
        try await r.editor.closeProject()
    }

    @Test func aLaterSeekAfterFiveAppendsWins() async throws {
        let r = try await seekAfterFiveAppends()
        await r.player.seek(f(20))
        await r.player.rebuild()
        #expect(r.player.currentTime == f(20))
        #expect(try await shown(r, at: f(20)) == Self.expected(20))
        try await r.editor.closeProject()
    }

    @Test(arguments: [false, true]) func restartingPlaybackReplacesTheSeek(loop: Bool) async throws {
        let r = try await seekAfterFiveAppends()
        let next = try await r.media.composition(preview: r.player.previewMode)
        let revision = await r.session.revision
        if loop { r.player.setLoop(TimeRange(start: f(5), duration: f(15))) }
        r.player.play()
        // Replacing the item can cancel the jump before the loop starts.
        if loop { await r.player.install(next, from: revision) }
        try await Task.sleep(for: .milliseconds(100))
        r.player.pause()
        #expect(r.player.currentTime >= f(loop ? 5 : 0))
        #expect(r.player.currentTime < f(20))
        try await r.editor.closeProject()
    }

    /// Play without a jump must keep the seek, even when the item changes
    /// while the player is decoding the lead-in at the cut.
    @Test(arguments: [false, true]) func playingThroughASeekKeepsItsFrame(reopen: Bool) async throws {
        let r = try await rig(follow: false)
        try await r.session.apply([SlipClip(id: "d", by: f(3))])
        let revision = await r.session.revision
        let next = try await r.media.composition(preview: r.player.previewMode)
        let target = f(39)
        let seek = Task { await r.player.seek(target) }
        for _ in 0..<1000 {
            if r.player.currentTime == target { break }
            await Task.yield()
        }
        try #require(r.player.currentTime == target)
        try #require(time(r.player.player.currentTime()) < target)
        r.player.play()
        if reopen { await r.player.reopen() }
        else { await r.player.install(next, from: revision) }
        await seek.value
        #expect(r.player.currentTime >= target)
        for _ in 0..<100 {
            if r.player.currentTime > target { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        r.player.pause()
        #expect(r.player.currentTime > target)
        try await r.editor.closeProject()
    }

    @Test func seeksBeforeDuringAndAfterReopen() async throws {
        let r = try await rig(follow: false)
        await r.player.seek(f(20))
        await r.player.reopen()
        #expect(r.player.currentTime == f(20))
        #expect(try await shown(r, at: f(20)) == Self.expected(20))
        // Run up to the first suspension, when there is no item to seek yet.
        let reopening = Task.immediate { @MainActor in await r.player.reopen() }
        try #require(r.player.built == nil)
        await r.player.seek(f(28))
        await reopening.value
        #expect(r.player.currentTime == f(28))
        #expect(try await shown(r, at: f(28)) == Self.expected(28))
        await r.player.seek(f(24))
        #expect(r.player.currentTime == f(24))
        #expect(try await shown(r, at: f(24)) == Self.expected(24))
        try await r.editor.closeProject()
    }

    @Test func reopeningDuringALoopJumpKeepsTheJump() async throws {
        let r = try await seekAfterFiveAppends()
        r.player.setLoop(TimeRange(start: f(5), duration: f(15)))
        r.player.play()
        await r.player.reopen()
        r.player.pause()
        #expect(r.player.currentTime >= f(5))
        #expect(r.player.currentTime < f(20))
        try await r.editor.closeProject()
    }

    @Test(arguments: [false, true]) func aSeekBelongsToOneSession(followClose: Bool) async throws {
        let r = try await seekAfterFiveAppends()
        try await r.editor.closeProject()
        if followClose {
            await r.player.follow()
            #expect(r.player.currentTime == .zero)
        }
        _ = try await r.editor.openProject(at: r.session.url.path)
        await r.player.follow()
        #expect(r.player.currentTime != f(89))
        try await r.editor.closeProject()
    }

    /// A missing file gets a partial build. An unreadable movie fails the build.
    func appendUnreadableMovie(_ r: Rig) async throws {
        let file = r.session.url.deletingLastPathComponent().appendingPathComponent("bad.mov")
        try Data("not a movie".utf8).write(to: file)
        let project = await r.session.project
        let main = try #require(project.tracks.first { $0.kind == .main }).id
        let info = try #require(project.media.first).info
        try await r.session.apply([AddMedia(assets: [MediaAsset(id: "bad", path: file.path, name: "bad", fingerprint: "bad", info: info)]),
                                   AddClip(track: main, asset: "bad", start: project.duration, sourceStart: .zero, sourceDuration: f(8))])
    }

    @Test func aFailedBuildEndsTheSeekAtTheInstalledEnd() async throws {
        let r = try await seekAfterFiveAppends()
        try await appendUnreadableMovie(r)
        await r.player.rebuild()
        #expect(r.player.lastError != nil)
        #expect(r.player.currentTime == f(85))
        try await r.editor.closeProject()
    }

    @Test func aFailedReopenKeepsThePlayheadUntilTheFilesReturn() async throws {
        let r = try await rig(follow: false)
        await r.player.seek(f(20))
        try await appendUnreadableMovie(r)
        await r.player.reopen()
        #expect(r.player.lastError != nil)
        #expect(r.player.built == nil)
        try await r.session.undo()
        await r.player.rebuild()
        #expect(r.player.lastError == nil)
        #expect(r.player.currentTime == f(20))
        #expect(try await shown(r, at: f(20)) == Self.expected(20))
        try await r.editor.closeProject()
    }

    @Test func anEditKeepsThePlayheadAndColorDoesNotRebuild() async throws {
        let r = try await rig()
        await r.player.seek(f(20))
        let before = r.player.built?.composition
        try await r.session.apply([CreateLook(name: "t", id: "look_t"), AssignLook(look: "look_t", clips: ["b"])])
        await r.player.rebuild()
        #expect(r.player.currentTime == f(20), "a rebuild keeps the playhead")
        #expect(r.player.built?.composition !== before, "assigning a look rebuilds")
        let assigned = r.player.built?.composition
        var u = UpdateLook(id: "look_t")
        u.exposure = 40
        try await r.session.apply([u])
        await r.player.rebuild()
        #expect(r.player.built?.composition === assigned, "a slider change keeps the composition")
        #expect(r.player.currentTime == f(20))
        try await r.session.apply([SplitAt(time: f(22))])
        await r.player.rebuild()
        #expect(r.player.built?.composition !== assigned, "a cut rebuilds")
        #expect(r.player.currentTime == f(20), "and keeps the playhead")
        try await r.editor.closeProject()
    }
}

struct SplitMix64Player: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
