import AVFoundation
import CoreGraphics
import Foundation
import Testing
import VideoToolbox
@testable import EditorCore
@testable import EditorKit
@testable import MediaEngine

/// Footage from cards, its small previews, and copies. The clips are drawn
/// here: a corner of each color, and a gray middle that says which frame it is.
@Suite(.serialized) struct FootageTests {
    typealias Bench = LayerTests.Bench

    static let corners: [(name: String, x: Double, y: Double, rgb: (Double, Double, Double))] = [
        ("top left", 0.12, 0.12, (0.8, 0.1, 0.1)), ("top right", 0.88, 0.12, (0.1, 0.7, 0.1)),
        ("bottom left", 0.12, 0.88, (0.1, 0.1, 0.8)), ("bottom right", 0.88, 0.88, (0.8, 0.8, 0.1)),
    ]

    /// Frame times of a phone: mostly 30 a second, some late, one missing.
    static func times(_ n: Int) -> [CMTime] {
        var out: [CMTime] = []
        for i in 0..<n where i != 17 {
            let late: Int = i % 7 == 3 ? 4 : 0
            out.append(CMTime(value: Int64(i * 20 + late), timescale: 600))
        }
        return out
    }

    /// A clip `w` by `h` as seen, stored turned by `turn` degrees as cameras do, with a beep at 1 s.
    static func movie(_ url: URL, w: Int, h: Int, turn: Int, frames: Int = 60, deep: Bool = false) async throws {
        let sideways = turn % 180 != 0, sw = sideways ? h : w, sh = sideways ? w : h
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var coding: [String: Any] = [AVVideoAverageBitRateKey: 20_000_000]
        if deep { coding[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        let codec: AVVideoCodecType = deep ? .hevc : .h264
        let color: [String: String] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        let picture: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: sw, AVVideoHeightKey: sh, AVVideoCompressionPropertiesKey: coding, AVVideoColorPropertiesKey: color]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: picture)
        // As cameras write it: turned, then moved back into view.
        let (tx, ty): (Double, Double) = switch turn { case 90: (Double(sh), 0); case 180: (Double(sw), Double(sh)); case 270: (0, Double(sw)); default: (0, 0) }
        video.transform = CGAffineTransform(rotationAngle: Double(turn) * .pi / 180).concatenating(CGAffineTransform(translationX: tx, y: ty))
        video.mediaTimeScale = 600
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        let heard: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: heard)
        writer.add(video)
        writer.add(audio)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let at = times(frames), sound = Unchecked((audio, try beep(seconds: 2)))
        let beeping = Task.detached { while !sound.value.0.isReadyForMoreMediaData { usleep(500) }; sound.value.0.append(sound.value.1); sound.value.0.markAsFinished() }
        for (i, t) in at.enumerated() {
            let pb = LookRender.buffer(sw, sh, kCVPixelFormatType_32BGRA)
            CVPixelBufferLockBaseAddress(pb, [])
            let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: CGColorSpace(name: CGColorSpace.itur_709)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let wide = Double(w), high = Double(h), halfW: Double = wide / 2, halfH: Double = high / 2
            ctx.translateBy(x: Double(sw) / 2, y: Double(sh) / 2)
            ctx.rotate(by: Double(turn) * .pi / 180)
            ctx.translateBy(x: -halfW, y: -halfH)
            for c in corners {
                ctx.setFillColor(red: c.rgb.0, green: c.rgb.1, blue: c.rgb.2, alpha: 1)
                let x: Double = c.x < 0.5 ? 0 : halfW, y: Double = c.y < 0.5 ? halfH : 0
                ctx.fill(CGRect(x: x, y: y, width: halfW, height: halfH))
            }
            let part: Double = Double(i) / Double(at.count), gray: Double = 0.1 + 0.8 * part
            ctx.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
            ctx.fill(CGRect(x: wide * 0.3, y: high * 0.3, width: wide * 0.4, height: high * 0.4))
            CVPixelBufferUnlockBaseAddress(pb, [])
            while !video.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            #expect(adaptor.append(pb, withPresentationTime: t))
        }
        video.markAsFinished()
        await beeping.value
        writer.endSession(atSourceTime: CMTime(value: Int64(frames * 20), timescale: 600))
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")
    }

    private static func beep(seconds: Int) throws -> CMSampleBuffer {
        let n = 48_000 * seconds
        var samples = [Int16](repeating: 0, count: n)
        for i in 48_000..<52_800 {
            let wave: Double = sin(Double(i) * 0.13)
            samples[i] = Int16(20_000 * wave)
        }
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?, block: CMBlockBuffer?, out: CMSampleBuffer?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: n * 2)
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: n, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &out)
        return out!
    }

    /// A folder laid out like a camera's card.
    static func card() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-card-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("DCIM/100MEDIA"), withIntermediateDirectories: true)
        return root
    }

    @Test func leavingFilesAreNotListedAsBroken() async throws {
        let folder = try Self.card(), clip = folder.appendingPathComponent("DCIM/clip.mov")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: clip)
        Disks.leaving(folder.path)
        defer { Disks.stayed(folder.path) }
        do {
            _ = try await Footage.read(clip, .video)
            Issue.record("Expected an eject error")
        } catch let error as EditorError {
            #expect(error.code == .io)
            #expect(error.message.contains(clip.path))
            #expect(error.message.contains("being ejected"))
            #expect(error.message.contains("try again"))
        }
        // An explicit cancellation still takes precedence over the eject.
        let listing = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Footage.list(folder.path)
        }
        await #expect(throws: CancellationError.self) { try await listing.value }
    }

    @Test func anUnreadableFolderIsNotAnEmptyCard() async throws {
        let folder = try Self.card(), fm = FileManager.default
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? fm.removeItem(at: folder)
        }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        do {
            _ = try await Footage.list(folder.path)
            Issue.record("Expected a read error")
        } catch let error as EditorError {
            #expect(error.code == .io)
            #expect(error.message.contains(folder.lastPathComponent))
        }
    }

    static func stamps(_ url: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]), track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset), out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(out)
        reader.startReading()
        var t: [Double] = []
        while let b = out.copyNextSampleBuffer() { t.append(CMSampleBufferGetPresentationTimeStamp(b).seconds) }
        return t
    }

    static func near(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ by: Double) -> Bool {
        let d: [Double] = [abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)]
        return d.allSatisfy { $0 < by }
    }

    static func mean(_ p: ColorTools.Pixels, _ x: Double, _ y: Double, _ size: Double = 0.08) -> (Double, Double, Double) {
        var sum = (0.0, 0.0, 0.0), n = 0.0
        func span(_ from: Double, _ all: Int) -> Range<Int> {
            let a = Int(from * Double(all)), b = Int((from + size) * Double(all))
            return a..<max(a + 1, b)
        }
        for j in span(y, p.height) {
            for i in span(x, p.width) {
                let c = p.rgb(i, j)
                sum = (sum.0 + c.0, sum.1 + c.1, sum.2 + c.2)
                n += 1
            }
        }
        return (sum.0 / n, sum.1 / n, sum.2 / n)
    }

    static func upright(_ p: ColorTools.Pixels) -> [String] {
        corners.compactMap { c in
            let s = mean(p, c.x - 0.04, c.y - 0.04)
            return Self.near(s, c.rgb, 0.12) ? nil : "\(c.name) is \(s)"
        }
    }

    @Test(arguments: [0, 90, 180, 270]) func aPreviewIsTheSameClipOnlySmaller(turn: Int) async throws {
        let dir = try Self.card(), url = dir.appendingPathComponent("a.mov"), deep = turn == 90
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Self.movie(url, w: 720, h: 1280, turn: turn, deep: deep)
        let a = try #require(await Footage.assets([url.path]).assets.first)
        #expect(a.info.video?.width == 720 && a.info.video?.height == 1280)
        var s = UserSettings.FootageSettings()
        s.previewSize = 480
        let to = dir.appendingPathComponent("small.mov")
        try await PreviewMaker.make(a, to: to, settings: s)

        let info = try await AVMediaProber().probe(to)
        #expect(info.video?.width == 270 && info.video?.height == 480, "\(String(describing: info.video))")
        #expect(info.video?.bitDepth == (deep ? 10 : 8))
        #expect(info.video?.transfer == a.info.video?.transfer && info.video?.primaries == a.info.video?.primaries)
        #expect(abs(info.duration.seconds - a.info.duration.seconds) < 0.001, "\(info.duration.seconds) \(a.info.duration.seconds)")
        let (big, small) = (try await Self.stamps(url), try await Self.stamps(to))
        #expect(big.count == 59 && big.count == small.count)
        #expect(zip(big, small).allSatisfy { abs($0 - $1) < 0.0005 }, "every frame keeps its time")
        for t in [0.0, 0.5, 1.6] {
            let p = ColorTools.Pixels(try await FrameCapture.sourceFrame(path: url.path, at: Time(seconds: t), maxWidth: 270))
            let q = ColorTools.Pixels(try await FrameCapture.sourceFrame(path: to.path, at: Time(seconds: t), maxWidth: 270))
            #expect(Self.upright(p).isEmpty && Self.upright(q).isEmpty, "\(Self.upright(p)) \(Self.upright(q))")
            #expect(Self.near(Self.mean(p, 0.4, 0.4, 0.2), Self.mean(q, 0.4, 0.4, 0.2), 0.01), "the same frame at \(t)")
        }
        // The beep is where it was.
        let (e, f) = (try await LevelEnvelope.compute(AVURLAsset(url: url)).peakDB, try await LevelEnvelope.compute(AVURLAsset(url: to)).peakDB)
        let (i, j) = (try #require(e.firstIndex { $0 > -20 }), try #require(f.firstIndex { $0 > -20 }))
        #expect(abs(i - j) <= 1, "\(i) \(j)")
    }

    @Test func aCardIsListedInTheOrderItWasRecorded() async throws {
        let card = try Self.card(), folder = card.appendingPathComponent("DCIM/100MEDIA"), fm = FileManager.default
        defer { try? fm.removeItem(at: card) }
        try await Self.movie(folder.appendingPathComponent("B.MOV"), w: 180, h: 320, turn: 90, frames: 30)
        try await Task.sleep(for: .seconds(1.1))   // cameras write whole seconds
        try await Self.movie(folder.appendingPathComponent("A.MOV"), w: 320, h: 180, turn: 0, frames: 30)
        try Data("not a film".utf8).write(to: folder.appendingPathComponent("C.MP4"))
        try Data("index".utf8).write(to: folder.appendingPathComponent("B.LRF"))
        try Data().write(to: folder.appendingPathComponent("._B.MOV"))
        let list = try await Footage.list(card.path)
        #expect(list.files.map(\.name) == ["B.MOV", "A.MOV", "C.MP4"])
        #expect(list.files[0].info?.video?.height == 320 && list.files[1].info?.video?.width == 320)
        #expect(list.files[2].problem != nil && list.files[0].problem == nil)
        #expect(list.others == ["LRF": 1])
        await #expect(throws: EditorError.self) { try await Footage.list(card.path + "/nowhere") }
    }

    /// The card comes out: editing goes on, a draft is possible, a final
    /// export asks for the originals, and they are found again.
    @MainActor @Test func theCardMayBeTakenOut() async throws {
        let b = try await Bench(), card = try Self.card(), folder = card.appendingPathComponent("DCIM/100MEDIA"), fm = FileManager.default
        defer { try? fm.removeItem(at: card) }
        try await Self.movie(folder.appendingPathComponent("A.MOV"), w: 720, h: 1280, turn: 90)
        try await Self.movie(folder.appendingPathComponent("B.MOV"), w: 1280, h: 720, turn: 0)
        try b.editor.settings.update { $0.footage.previewSize = 480 }
        let job = try await b.call("footage.import", ["paths": .array([.string(card.path)])])
        let done = try await b.runtime.jobs.wait(job["jobId"]!.stringValue!, timeout: 60)
        #expect(done.state == .done && done.result?["added"]?.arrayValue?.count == 2, "\(done)")
        let media = try await b.project.media
        #expect(media.map(\.name) == ["A.MOV", "B.MOV"])
        let main = try await b.project.tracks[0].id.raw
        try await b.call("clip.add", ["track": .string(main), "asset": .string(media[0].id.raw), "start": .number(0)])
        let with = try await b.pixels(at: 0.5)

        let away = card.deletingLastPathComponent().appendingPathComponent(card.lastPathComponent + "-elsewhere")
        defer { try? fm.removeItem(at: away) }
        try fm.moveItem(at: card, to: away)
        let status = try await b.call("footage.status")
        #expect(status["originals"]?["preview only"]?.doubleValue == 2, "\(status)")
        let without = try await b.pixels(at: 0.5)
        for (x, y) in [(0.45, 0.45), (0.37, 0.05), (0.58, 0.9)] {
            let (p, q) = (Self.mean(with, x, y, 0.05), Self.mean(without, x, y, 0.05))
            #expect(Self.near(p, q, 0.03), "\(p) \(q)")
        }
        // The preview is what everything else reads too.
        _ = try await b.call("frame.captureSource", ["asset": .string(media[0].id.raw), "time": .number(0.2)])
        _ = try await b.call("audio.levels", ["asset": .string(media[0].id.raw)])

        let out = b.dir.appendingPathComponent("out.mp4").path
        func export(_ more: [String: JSONValue] = [:]) async throws -> JobCenter.Info {
            let r = try await b.call("export.start", ["path": .string(out), "preset": .string("lesson"), "overwrite": .bool(true)].merging(more) { $1 })
            return try await b.runtime.jobs.wait(r["jobId"]!.stringValue!, timeout: 120)
        }
        let refused = try await export()
        #expect(refused.state == .failed && refused.error?.contains("A.MOV") == true && !fm.fileExists(atPath: out), "\(refused)")
        let original = try await b.project.renderDigest()
        let start = try await b.call("export.start", ["path": .string(out), "preset": .string("lesson"), "draft": .bool(true)])
        try await b.call("track.set", ["id": .string(main), "muted": .bool(true)])
        let draft = try await b.runtime.jobs.wait(start["jobId"]!.stringValue!, timeout: 120)
        #expect(draft.result?["renderDigest"]?.stringValue == original)
        #expect(try await b.project.renderDigest() != original)
        try await b.call("history.undo")
        #expect(try await b.project.renderDigest() == original)
        #expect(draft.state == .done && draft.result?["warnings"]?.arrayValue?.first?.stringValue?.contains("draft") == true, "\(draft)")

        let found = try await b.call("footage.find", ["folders": .array([.string(away.path)])])
        #expect(found["found"]?.arrayValue?.count == 2 && found["stillMissing"]?.arrayValue?.isEmpty == true, "\(found)")
        let real = try await export()
        #expect(real.state == .done && real.result?["warnings"] == nil, "\(real)")
        #expect(real.result?["rendered"]?.doubleValue ?? 0 > 0, "nothing of the draft is used again")
        try await b.call("history.undo")
        #expect(try await b.project.media[0].path.hasPrefix(card.path))
        await b.clean()
    }

    @MainActor @Test func onlyWhatTheFilmUsesIsCopied() async throws {
        let b = try await Bench(), card = try Self.card(), folder = card.appendingPathComponent("DCIM/100MEDIA"), fm = FileManager.default
        defer { try? fm.removeItem(at: card) }
        for n in ["A.MOV", "B.MOV"] { try await Self.movie(folder.appendingPathComponent(n), w: 320, h: 180, turn: 0, frames: 30) }
        let old = Date(timeIntervalSince1970: 1_700_000_000.25)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: folder.appendingPathComponent("A.MOV").path)
        let job = try await b.call("footage.import", ["paths": .array([.string(folder.path)])])
        #expect(try await b.runtime.jobs.wait(job["jobId"]!.stringValue!, timeout: 60).state == .done)
        let media = try await b.project.media, main = try await b.project.tracks[0].id.raw
        try await b.call("clip.add", ["track": .string(main), "asset": .string(media[0].id.raw), "start": .number(0)])
        let to = b.dir.appendingPathComponent("Footage")
        // On the same disk nothing needs copying; named files are copied anyway.
        let none = try await b.call("footage.copy", ["folder": .string(to.path)])
        #expect(none["files"]?.arrayValue?.isEmpty == true && none["jobId"] == nil)
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        try Data("another A".utf8).write(to: to.appendingPathComponent("A.MOV"))
        let r = try await b.call("footage.copy", ["folder": .string(to.path), "ids": .array([.string(media[0].id.raw)])])
        let done = try await b.runtime.jobs.wait(try #require(r["jobId"]?.stringValue), timeout: 60)
        #expect(done.state == .done, "\(done)")
        let a = try await b.project.media[0]
        #expect(a.path == to.appendingPathComponent("A 2.MOV").path && a.fingerprint == media[0].fingerprint)
        #expect(try Data(contentsOf: URL(fileURLWithPath: a.path)) == Data(contentsOf: folder.appendingPathComponent("A.MOV")))
        #expect(Previews.made(a, package: try await b.editor.requireSession().url) != nil, "its preview goes with it")
        #expect(try String(contentsOf: to.appendingPathComponent("A.MOV"), encoding: .utf8) == "another A")
        #expect(try fm.contentsOfDirectory(atPath: to.path).count == 2, "no half copies are left")
        await b.clean()
    }
}
