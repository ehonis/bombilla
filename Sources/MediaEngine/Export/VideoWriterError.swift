import AVFoundation
import EditorCore
import Foundation
import VideoToolbox

extension ExportEngine {
    enum WriterStep { case start, frame(Int), finish }

    /// Share receives job failures as text. Changing the destination cannot
    /// free space in the cache where the segments are prepared.
    public static let cacheFull = EditorError(.io, "Not enough space for the export’s working files. Free up space on the Mac doing the export.")

    private static func causes(_ error: Error?) -> [NSError] {
        var result: [NSError] = []
        var cause = error as NSError?
        while let e = cause, result.count < 8 {
            result.append(e)
            cause = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }

    /// Whether a full disk is anywhere in an error's causes, in any of the shapes it comes in.
    static func isOutOfSpace(_ error: Error) -> Bool { causes(error).contains(where: diskFull) }

    private static func diskFull(_ e: NSError) -> Bool {
        (e.domain == AVFoundationErrorDomain && e.code == AVError.Code.diskFull.rawValue)
            || (e.domain == NSPOSIXErrorDomain && e.code == Int(ENOSPC))
            || (e.domain == NSCocoaErrorDomain && e.code == CocoaError.fileWriteOutOfSpace.rawValue)
    }

    /// A sibling may report the full disk after another segment has stopped.
    static func segmentFailure(_ first: Error, cancelling group: inout ThrowingTaskGroup<Void, Error>) async -> Error {
        group.cancelAll()
        func full(_ error: Error) -> Bool {
            (error as? EditorError) == cacheFull || isOutOfSpace(error)
        }
        var outOfSpace = full(first)
        while let result = await group.nextResult() {
            if case .failure(let error) = result, full(error) { outOfSpace = true }
        }
        if Task.isCancelled { return CancellationError() }
        return outOfSpace ? cacheFull : first
    }

    /// Read the writer's reason before cancelling it. Some refusals leave it
    /// writing with no error, which is different from a failed encoder.
    static func writerError(segment: Int, step: WriterStep, status: AVAssetWriter.Status, error: Error?) -> EditorError {
        let state = switch status {
        case .unknown: "unknown"
        case .writing: "writing"
        case .completed: "completed"
        case .failed: "failed"
        case .cancelled: "cancelled"
        @unknown default: "status \(status.rawValue)"
        }
        let chain = causes(error)
        let reasons = chain.map { e in
            let reason = switch (e.domain, e.code) {
            case (NSOSStatusErrorDomain, Int(kVTParameterErr)): "The encoder rejected a parameter."
            case (NSOSStatusErrorDomain, Int(kVTVideoEncoderNotAvailableNowErr)): "The encoder is busy."
            default: e.localizedDescription
            }
            if reason.contains(e.domain), reason.contains(String(e.code)) { return reason }
            return "\(reason) (\(e.domain) \(e.code))"
        }
        let why = reasons.isEmpty ? "The writer gave no error." : reasons.joined(separator: " → ")
        let problem = switch step {
        case .start: "Couldn’t start encoding segment \(segment)."
        case .frame(let frame): "Couldn’t encode frame \(frame) of segment \(segment)."
        case .finish: "Couldn’t finish encoding segment \(segment)."
        }
        let full = chain.contains(where: diskFull)
        let advice = full ? cacheFull.message : "Try exporting again. If it stops here again, try another preset."
        let message = "\(problem) \(advice) Writer status: \(state). \(why)"
        FileHandle.standardError.write(Data("[export] \(message)\n".utf8))
        return full ? cacheFull : EditorError(.io, message)
    }
}
