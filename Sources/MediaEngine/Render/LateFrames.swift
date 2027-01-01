import CoreVideo
import EditorCore
import Foundation

/// Notices a picture that was drawn from the frame of another moment.
///
/// After a jump on a timeline with open-GOP video on more than one track,
/// AVFoundation can ask the compositor for the new time while one track still
/// has the frame it showed before, and it does not ask again: the wrong
/// picture stays. Measured on macOS 27 with an overlay: one jump in three. On
/// macOS 26 only when landing just after a leading frame that was stepped to,
/// 3 in 100 on a busy machine. Never with closed-GOP files. Asked again, it has
/// the right frame after 1 to 7 drawings, a few milliseconds. So the compositor
/// compares each frame's own time with the time it draws and tells the player,
/// which draws again while it is paused there (`PlayerController.redrawLate`).
final class LateFrames: @unchecked Sendable {
    /// Drawings after which a frame counts as one that will not come: a
    /// leading frame of open-GOP video (see `DecodeStart`), or a file whose
    /// frames last longer than its frame rate says.
    static let limit = 24

    private let lock = NSLock()
    private var tell: (@Sendable (Time) -> Void)?

    /// Called with the time of every late picture once it was handed over.
    func onLate(_ f: @escaping @Sendable (Time) -> Void) { lock.withLock { tell = f } }

    func drew(_ t: Time) { lock.withLock { tell }?(t) }

    /// Marks a picture drawn from another moment's frame, so whoever reads
    /// it can know. Pictures are reused, so the mark is also taken off.
    static func mark(_ picture: CVPixelBuffer, late: Bool) {
        if late { CVBufferSetAttachment(picture, key, kCFBooleanTrue, .shouldPropagate) } else { CVBufferRemoveAttachment(picture, key) }
    }
    static func isMarked(_ picture: CVPixelBuffer) -> Bool { CVBufferCopyAttachment(picture, key, nil) != nil }
    private static var key: CFString { "bombilla.late" as CFString }

    /// Whether `frame` belongs to another moment than `t`: it starts after
    /// `t`, or it was over by then. `length` is how long one frame lasts on
    /// the timeline; without it only the first can be told. Half a frame is
    /// allowed: the right frame after leading frames that did not come out is
    /// dated one frame early (measured).
    static func isLate(_ frame: CVPixelBuffer, at t: Time, length: Double?) -> Bool {
        guard let d = CVBufferCopyAttachment(frame, kCVBufferMovieTimeKey, nil) as? [String: Any],
              let value = d[kCVBufferTimeValueKey as String] as? Double,
              let scale = d[kCVBufferTimeScaleKey as String] as? Double, scale > 0 else { return false }
        let ahead = value / scale - t.seconds
        return ahead > 0.001 || length.map { -ahead > $0 * 1.5 } ?? false
    }
}
