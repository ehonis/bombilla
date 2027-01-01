import AVFoundation
import EditorCore
import Foundation
import VideoToolbox

extension ExportEngine {
    enum WriterStep { case start, frame(Int), finish }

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
        var reasons: [String] = []
        var cause = error as NSError?
        while let e = cause, reasons.count < 8 {
            let reason = switch (e.domain, e.code) {
            case (NSOSStatusErrorDomain, Int(kVTParameterErr)): "The encoder rejected a parameter."
            case (NSOSStatusErrorDomain, Int(kVTVideoEncoderNotAvailableNowErr)): "The encoder is busy."
            default: e.localizedDescription
            }
            reasons.append("\(reason) (\(e.domain) \(e.code))")
            cause = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let why = reasons.isEmpty ? "The writer gave no error." : reasons.joined(separator: " → ")
        let problem = switch step {
        case .start: "Couldn’t start encoding segment \(segment)."
        case .frame(let frame): "Couldn’t encode frame \(frame) of segment \(segment)."
        case .finish: "Couldn’t finish encoding segment \(segment)."
        }
        let message = "\(problem) Try exporting again. If it stops here again, try another preset. Writer status: \(state). \(why)"
        FileHandle.standardError.write(Data("[export] \(message)\n".utf8))
        return EditorError(.io, message)
    }
}
