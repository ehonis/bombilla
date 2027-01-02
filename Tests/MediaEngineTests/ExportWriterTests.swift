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
}
