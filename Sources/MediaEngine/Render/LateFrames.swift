import AVFoundation
import EditorCore
import Foundation

/// Notices a picture that was drawn from the frame of another moment.
///
/// After a jump on a timeline with open-GOP video on more than one track,
/// AVFoundation can ask the compositor for the new time while one track still
/// has the frame it showed before, and it does not ask again: the wrong
/// picture stays (how often: docs/architecture.md). Asked again, it got the
/// right frame after 1 to 7 drawings. So the compositor compares the date
/// each frame carries with the start of the frame its file has for that moment
/// (`FrameTimes`) and tells the player, which draws again while it is paused
/// there (`PlayerController.redrawLate`).
///
/// A picture that stays the same through `limit` drawings is taken as it is.
/// Three kinds did on the files tried: a leading frame in the middle of a clip, which does not come
/// out of a jump; the keyframe after leading frames that were stepped
/// through, which is the right picture with the date of the frame before it;
/// and a frame stepped to just after the file's own edit list changes the
/// speed, also right, with a date counted at the speed before.
final class LateFrames: @unchecked Sendable {
    /// How often a landing is drawn with a late frame before it is accepted.
    static let limit = 24

    let times: FrameTimes
    private let lock = NSLock()
    private var tell: (@Sendable (Time) -> Void)?
    /// The moment last drawn late, and how often since the player landed.
    private var open: (time: Time, drawings: Int)?

    init(_ times: FrameTimes) { self.times = times }

    /// Called with the time of every late picture that is worth drawing again, once it was handed over.
    func onLate(_ f: @escaping @Sendable (Time) -> Void) { lock.withLock { tell = f } }

    func drew(_ t: Time) { lock.withLock { tell }?(t) }

    /// Only the film in the player has a listener: stills and exports have none.
    var isPlayers: Bool { lock.withLock { tell != nil } }

    /// A new landing: what was drawn before it does not count.
    func landing() { lock.withLock { open = nil } }

    /// Counts a picture with a late frame; false once it is to be taken as it is.
    func isOpen(_ t: Time) -> Bool {
        lock.withLock {
            let n = open?.time == t ? open!.drawings + 1 : 1
            open = (t, n)
            return n <= Self.limit
        }
    }

    /// Marks a picture that is to be drawn again, so whoever reads it can
    /// know. Pictures are reused, so the mark is also taken off.
    static func mark(_ picture: CVPixelBuffer, late: Bool) {
        if late { CVBufferSetAttachment(picture, key, kCFBooleanTrue, .shouldPropagate) } else { CVBufferRemoveAttachment(picture, key) }
    }
    static func isMarked(_ picture: CVPixelBuffer) -> Bool { CVBufferCopyAttachment(picture, key, nil) != nil }
    private static var key: CFString { "bombilla.late" as CFString }

    /// Writes on a picture which build of the film drew it: the player's layer can show one of the item
    /// before for a while after an edit (see `FilmScreen`). On its surface, as what hangs on the buffer
    /// does not reach the one the layer gives out (measured).
    func sign(_ picture: CVPixelBuffer) {
        if let s = CVPixelBufferGetIOSurface(picture)?.takeUnretainedValue() { IOSurfaceSetValue(s, Self.build, name) }
    }
    static func signature(of picture: CVPixelBuffer) -> String? {
        CVPixelBufferGetIOSurface(picture).flatMap { IOSurfaceCopyValue($0.takeUnretainedValue(), build) as? String }
    }
    private static var build: CFString { "bombilla.build" as CFString }
    private let name = UUID().uuidString as CFString

    /// Whether `frame` belongs to another moment than `t`: it starts after
    /// `t`, or its file has a newer one by then. A frame without a date, or
    /// an older one from a file that cannot be asked, passes.
    func isLate(_ frame: CVPixelBuffer, of track: CMPersistentTrackID, at t: CMTime) -> Bool {
        guard let d = CVBufferCopyAttachment(frame, kCVBufferMovieTimeKey, nil) as? [String: Any],
              let value = d[kCVBufferTimeValueKey as String] as? Double,
              let scale = d[kCVBufferTimeScaleKey as String] as? Double, scale > 0 else { return false }
        let date = value / scale, slack = 0.001   // times are rounded to several scales on the way
        if date > t.seconds - slack { return date > t.seconds + slack }
        return times.start(track, at: t).map { date < $0 - slack } ?? false
    }
}
