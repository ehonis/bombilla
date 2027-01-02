import Darwin
import EditorCore
import EditorKit
import Foundation

/// What tells one file from another at the same path, for the price of one stat.
struct FileStamp: Hashable, Sendable {
    var size: Int64
    /// Nanoseconds.
    var changed: Int64
    /// Not part of a cache key: a copy put back with its date is the same file.
    var inode: UInt64

    init?(_ path: String) {
        var s = stat()
        guard !path.isEmpty, stat(path, &s) == 0 else { return nil }
        (size, inode) = (Int64(s.st_size), UInt64(s.st_ino))
        changed = Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec)
    }

    var text: String { "\(size)-\(changed)" }
}

/// Says to every Bombilla on this Mac (the app, the command line) that files
/// of a project's folder are in use: a shared lock on the folder, held for as
/// long as this lives. The system lets go of it when a program ends.
final class FolderLock: Sendable {
    let fd: Int32
    private let inode: UInt64

    init?(_ folder: URL) {
        fd = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0, let s = FileStamp(folder.path) else { return nil }
        inode = s.inode
        share()
    }

    /// Waits only while another one deletes old files there.
    func share() { flock(fd, LOCK_SH) }
    /// Whether nobody else uses the folder; until `share` nobody can start to.
    func alone() -> Bool { flock(fd, LOCK_EX | LOCK_NB) == 0 }

    deinit { if fd >= 0 { close(fd) } }

    /// False when the folder was thrown away and made anew.
    func isFor(_ folder: URL) -> Bool { FileStamp(folder.path)?.inode == inode }
}

/// Why a clip at another speed has no sound.
struct SoundFailure: Error, Equatable {
    enum Kind: Sendable { case source, cache, space }
    var kind: Kind
    var error: EditorError

    /// What went wrong while the file was written: a full disk is told apart,
    /// also where the system only says that it could not write.
    static func saving(_ error: Error, in folder: URL, needs bytes: Int) -> SoundFailure {
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
        if ExportEngine.outOfSpace(error) || free.map({ $0 < bytes }) == true { return .init(kind: .space, error: ExportEngine.cacheFull) }
        return .init(kind: .cache, error: EditorError(.io, "cannot write to \(folder.path): \(error.localizedDescription)"))
    }
}

/// A clip that is silent because its sound cannot be made. The film plays on.
public struct SoundProblem: Equatable, Sendable {
    public let clip: EntityID
    public let name: String
    public let start: Time
    /// How many more clips have no sound.
    public let others: Int
    let why: SoundFailure

    /// The first such clip on the timeline, if there is one.
    init?(_ p: Project, _ places: [EntityID: [SpeedRun.Place]], _ lease: StretchedSounds.Lease) {
        guard !lease.problems.isEmpty else { return nil }
        var silent: [(clip: Clip, why: SoundFailure)] = []
        for c in p.tracks.flatMap(\.clips) {
            if let run = places[c.id]?.first?.run, run.part == .run, let why = lease.problems[run] { silent.append((c, why)) }
        }
        guard let first = silent.min(by: { $0.clip.start < $1.clip.start }) else { return nil }
        (clip, start, others, why) = (first.clip.id, first.clip.start, silent.count - 1, first.why)
        name = p.media.first { $0.id == first.clip.asset }?.name ?? ""
    }

    /// For agents.
    public var message: String { "clip \(clip) at \(start.seconds) s is silent\(others > 0 ? ", and \(others) more" : ""): \(why.error.message)" }

    /// For the person: which clip, and what to do.
    public var text: String {
        let t = Int(start.seconds), at = "\(t / 60):" + String(format: "%02d", t % 60)
        let more = others == 0 ? " has" : others == 1 ? " and 1 more clip have" : " and \(others) more clips have"
        let fix = switch why.kind {
        case .space: "Free up space on this Mac, and it comes back by itself."
        case .cache: "Bombilla can’t write to \((StretchedSounds.cacheRoot.path as NSString).abbreviatingWithTildeInPath). Check that folder, and it comes back by itself."
        case .source: "Check that its file opens."
        }
        return "“\(name)” at \(at)\(more) no sound. \(fix)"
    }
}
