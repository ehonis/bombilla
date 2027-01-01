import AVFoundation
import EditorCore
import Foundation

/// When the frame that belongs at a moment of a composition starts, read from
/// the files themselves: a frame lasts until the next one in its file, however
/// long that is (24 frames in a 60 frame timeline, a phone that slows down in
/// the dark, slow motion), so no frame rate can say whether an older frame is
/// still the right one.
struct FrameTimes: @unchecked Sendable {
    struct File {
        /// Held: a track whose asset is gone gives nothing.
        let asset: AVURLAsset
        let track: AVAssetTrack
        let segments: [AVAssetTrackSegment]
    }
    /// By file and track, as the composition names them.
    private let files: [String: File]
    private let segments: [CMPersistentTrackID: [AVCompositionTrackSegment]]

    init(_ c: AVComposition, files: [File]) {
        self.files = Dictionary(files.map { (Self.key($0.asset.url, $0.track.trackID), $0) }) { $1 }
        segments = Dictionary(c.tracks(withMediaType: .video).map { ($0.trackID, $0.segments) }) { $1 }
    }

    private static func key(_ url: URL, _ track: CMPersistentTrackID) -> String { "\(track) \(url.path)" }

    /// The composition time at which the frame of `track` shown at `t`
    /// starts. Nil lets an older frame pass, so it is only for what ordinary
    /// files do not reach with a frame in hand (measured): the compositor is
    /// given none in a gap or after the end of the video, and every kind of file
    /// that can be imported has sample cursors. That holds only while the moment
    /// itself says which edit it is in: a microsecond before a gap there is
    /// still a frame, and it needs its start. An edit that holds one frame has
    /// no length in the file; that frame does not come out of a jump at all,
    /// however often it is asked for.
    func start(_ track: CMPersistentTrackID, at t: CMTime) -> Double? {
        guard let all = segments[track] else { return nil }
        var (a, b) = (0, all.count)
        while a < b { let m = (a + b) / 2; if all[m].timeMapping.target.end <= t { a = m + 1 } else { b = m } }
        guard a < all.count, !all[a].isEmpty, let url = all[a].sourceURL, let file = files[Self.key(url, all[a].sourceTrackID)] else { return nil }
        let map = all[a].timeMapping
        func inFile(_ t: CMTime) -> CMTime { CMTimeMapTimeFromRangeToRange(t, fromRange: map.target, toRange: map.source) }
        // Track time to media time and back, through the edit list: an edit can
        // also change the speed (a QuickTime file slowed down without encoding).
        // The moment picks the edit, and no rounding below leaves it. Mapped times
        // are whole nanoseconds: two more, or a moment on an edit's first frame
        // can fall into the one before.
        let moment = inFile(t) + CMTime(value: 2, timescale: 1_000_000_000), edits = file.segments
        guard var i = edits.firstIndex(where: { !$0.isEmpty && $0.timeMapping.target.containsTime(moment) }),
              edits[i].timeMapping.source.duration > .zero else { return nil }
        var edit = edits[i].timeMapping
        // A microsecond later, or a frame starting exactly at `t` is missed when the
        // times of a clip at another speed round down.
        let microsecond = CMTime(value: 1, timescale: 1_000_000), later = inFile(t + microsecond)
        let media = CMTimeMapTimeFromRangeToRange(later < edit.target.end ? later : moment, fromRange: edit.target, toRange: edit.source)
        guard let frame = file.track.makeSampleCursor(presentationTimeStamp: media)?.presentationTimeStamp else { return nil }
        // An edit can begin in the middle of a frame, which then starts with the
        // edit. If the edit before ends on that same frame (a split that leaves
        // nothing out), the frame can carry its start there: after a step it
        // does, after a jump it does not (measured). The earlier one fits both.
        while frame < edit.source.start, i > 0, !edits[i - 1].isEmpty {
            let before = edits[i - 1].timeMapping
            guard before.source.duration > .zero,
                  file.track.makeSampleCursor(presentationTimeStamp: before.source.end - microsecond)?.presentationTimeStamp == frame else { break }
            (i, edit) = (i - 1, before)
        }
        let start = CMTimeMapTimeFromRangeToRange(CMTimeMaximum(frame, edit.source.start), fromRange: edit.source, toRange: edit.target)
        let back = (start - map.source.start).seconds
        return map.target.start.seconds + back * map.target.duration.seconds / map.source.duration.seconds
    }
}
