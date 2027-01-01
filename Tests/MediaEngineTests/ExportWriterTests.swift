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
        let message = ExportEngine.writerError(segment: 1, frame: 7, status: .failed, error: error).message
        #expect(message.contains("failed"))
        #expect(message.contains("AVFoundationErrorDomain -11800"))
        #expect(message.contains("NSOSStatusErrorDomain -12902"))
        #expect(message.contains("rejected a parameter"))
    }

    @Test func aRefusedFrameIdentifiesTheSegmentAndWriter() async throws {
        let fixture = try ExportStallTests()
        let (built, settings) = try await fixture.setup()
        let s = fixture.segment(1, "refusal")
        do {
            _ = try await ExportEngine.renderSegment(built, s, settings: settings.value, to: s.url, stallLimit: 20,
                                                     append: { _, _, _ in false })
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
