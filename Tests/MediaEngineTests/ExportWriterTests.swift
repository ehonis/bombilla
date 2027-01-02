import AVFoundation
import EditorCore
import Foundation
@testable import MediaEngine
import Testing
import VideoToolbox

struct ExportWriterTests {
    @Test func writerFailureIncludesTheUnderlyingReason() {
        let cause = NSError(domain: NSOSStatusErrorDomain, code: Int(kVTParameterErr))
        let error = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: cause])
        let steps: [(ExportEngine.WriterStep, String)] = [
            (.start, "Couldn’t start encoding segment 1."),
            (.frame(7), "Couldn’t encode frame 7 of segment 1."),
            (.finish, "Couldn’t finish encoding segment 1."),
        ]
        for (step, problem) in steps {
            let message = ExportEngine.writerError(segment: 1, step: step, status: .failed, error: error).message
            #expect(message.hasPrefix(problem))
            #expect(message.contains("Writer status: failed"))
            #expect(message.contains("-11800"))
            #expect(message.components(separatedBy: AVFoundationErrorDomain).count == 2)
            #expect(message.contains("NSOSStatusErrorDomain -12902"))
            #expect(message.contains("rejected a parameter"))
        }
    }

    @Test func aFullCacheNeedsSpaceForWorkingFiles() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let disk = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.diskFull.rawValue)
        let wrapped = NSError(domain: disk.domain, code: disk.code, userInfo: [NSUnderlyingErrorKey: posix])
        for cause in [wrapped, disk, posix] {
            for step in [ExportEngine.WriterStep.start, .frame(7), .finish] {
                let error = ExportEngine.writerError(segment: 1, step: step, status: .failed, error: cause)
                #expect(error.code == .io)
                #expect(error.message == "Not enough space for the export’s working files. Free up space on the Mac doing the export.")
            }
        }
    }

    @Test func fullDiskWinsEvenWhenASiblingFailsFirst() async throws {
        let other = EditorError(.io, "could not read the picture")
        for (first, sibling) in [(other, ExportEngine.cacheFull), (ExportEngine.cacheFull, other)] {
            let failure = try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { throw sibling }
                group.addTask { throw CancellationError() }
                return await ExportEngine.segmentFailure(first, cancelling: &group)
            }
            #expect(failure as? EditorError == ExportEngine.cacheFull)
        }
    }

    @Test func failedWriterLeavesNoPartialSegment() async throws {
        let fixture = try ExportStallTests()
        let (built, settings) = try await fixture.setup()
        let s = fixture.segment(1, "repeated-time")
        // Repeated timestamps fail the writer itself, so cancelWriting cannot clean up.
        await #expect(throws: EditorError.self) {
            _ = try await ExportEngine.renderSegment(built, s, settings: settings.value, to: s.url, stallLimit: 20) { adaptor, buffer, _, _ in
                adaptor.append(buffer, withPresentationTime: CMTime(value: 1, timescale: 2))
            }
        }
        #expect(!FileManager.default.fileExists(atPath: s.url.path))
    }

    @Test(.timeLimit(.minutes(1))) func aStoppedWriterGetsNoMoreFrames() async throws {
        let fixture = try ExportStallTests()
        let (built, settings) = try await fixture.setup()
        let s = fixture.segment(1, "stopped")
        await #expect {
            _ = try await ExportEngine.renderSegment(built, s, settings: settings.value, to: s.url, stallLimit: 20) { _, _, _, writer in
                guard writer.status == .writing else {
                    Issue.record("Tried to append after the writer stopped")
                    return false
                }
                writer.cancelWriting()
                return true
            }
        } throws: { ($0 as? EditorError)?.message.contains("Writer status: cancelled") == true }
        #expect(!FileManager.default.fileExists(atPath: s.url.path))
    }

    @Test func aRefusedFrameIdentifiesTheSegmentAndWriter() async throws {
        let fixture = try ExportStallTests()
        let (built, settings) = try await fixture.setup()
        let s = fixture.segment(1, "refusal")
        do {
            _ = try await ExportEngine.renderSegment(built, s, settings: settings.value, to: s.url, stallLimit: 20,
                                                     append: { _, _, _, _ in false })
            Issue.record("An encoder refusal must stop the segment")
        } catch let error as EditorError {
            #expect(error.code == .io)
            #expect(error.message.contains("segment 2"))
            #expect(error.message.contains("frame 1"))
            #expect(error.message.contains("writing"))
            #expect(error.message.contains("no error"))
        }
    }

    @Test func aFullDiskAtTheTargetSaysSo() async throws {
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-full-\(UUID().uuidString).mp4")
        let disk = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.diskFull.rawValue)
        for cause in [disk, NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: disk])] {
            await #expect { try await ExportTools.place(at: to, replace: false) { _ in throw cause } } throws: { ($0 as? EditorError)?.message == "No space left on device" }
        }
        // The cache's own message stays: it names another place.
        await #expect(throws: ExportEngine.cacheFull) { try await ExportTools.place(at: to, replace: false) { _ in throw ExportEngine.cacheFull } }
    }

    @Test func aFullCacheDuringTheSoundSaysSoAndLeavesNoFile() async throws {
        let disk = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.diskFull.rawValue)
        #expect(ExportEngine.soundError(disk) == ExportEngine.cacheFull)
        #expect(ExportEngine.soundError(nil) != ExportEngine.cacheFull)
        let b = try await LayerTests.Bench()
        let (wav, _) = try await Self.sound(b)
        try await b.call("media.import", ["paths": .array([.string(wav)])])
        try await b.call("track.add", ["kind": .string("audio"), "name": .string("Tone")])
        let p = try await b.project, track = try #require(p.tracks.last { $0.kind == .audio })
        try await b.call("clip.add", ["track": .string(track.id.raw), "asset": .string(p.media[0].id.raw), "start": .number(0)])
        let built = try await b.runtime.media.composition(for: try await b.project)
        let preset = try #require(b.editor.settings.current.exportPresets["reel"]), url = b.dir.appendingPathComponent("sound.caf")
        let made = try await ExportEngine.renderAudio(built, preset, to: url)
        #expect(made == url && FileManager.default.fileExists(atPath: url.path))
        try FileManager.default.removeItem(at: url)
        await #expect(throws: EditorError.self) { _ = try await ExportEngine.renderAudio(built, preset, to: url) { _, _ in false } }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        await b.clean()
    }

    /// A second of film with a tone.
    static func sound(_ b: LayerTests.Bench) async throws -> (String, Double) {
        let url = b.dir.appendingPathComponent("tone.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
        buffer.frameLength = 48000
        for c in 0..<2 { for i in 0..<48000 { buffer.floatChannelData![c][i] = 0.2 * sin(Float(i) * 0.05) } }
        try f.write(from: buffer)
        return (url.path, 1)
    }

    /// A sibling's error cancels the others. One whose own writer had failed says that, since a full
    /// disk fails several at once and only one of them is first.
    @Test(.timeLimit(.minutes(1))) func aCancelledSegmentReportsItsWritersError() async throws {
        let fixture = try ExportStallTests()
        let (built, settings) = try await fixture.setup()
        let s = fixture.segment(1, "cancelled")
        let end = await Task { () -> Error? in
            do {
                _ = try await ExportEngine.renderSegment(built, s, settings: settings.value, to: s.url, stallLimit: 20) { adaptor, buffer, _, writer in
                    // The same time again and again fails the writer, on its own queue: a slow
                    // encoder says so only after more frames, so it gets them until it does.
                    for _ in 0..<3000 where writer.status == .writing {
                        if adaptor.assetWriterInput.isReadyForMoreMediaData { _ = adaptor.append(buffer, withPresentationTime: CMTime(value: 1, timescale: 2)) }
                        usleep(10_000)
                    }
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                }
                return nil
            } catch { return error }
        }.value
        #expect((end as? EditorError)?.message.contains("Writer status: failed") == true, "\(String(describing: end))")
        #expect(!FileManager.default.fileExists(atPath: s.url.path))
    }
}
