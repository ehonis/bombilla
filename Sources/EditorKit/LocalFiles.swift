import EditorCore
import Foundation
import Synchronization

/// The small stand-ins for footage, kept inside the project in `previews`.
///
/// A preview has the frames, times, sound, colors and orientation of its
/// file at a smaller size, so edits made on it are right for the original.
/// It is found by the file's name, size and date: nothing in the project
/// names it, so previews can be made, deleted and copied around at any time.
public enum Previews {
    public static func folder(_ package: URL) -> URL { package.appendingPathComponent("previews", isDirectory: true) }

    /// The name of a file's preview.
    public static func name(_ file: String, fingerprint: String, picture: Bool) -> String {
        let stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        let safe = String(stem.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_" ? Character($0) : "-" })
        return "\(safe.prefix(60))-\(fingerprint)." + (picture ? "png" : "mov")
    }

    public static func url(_ a: MediaAsset, package: URL) -> URL {
        folder(package).appendingPathComponent(name(a.path, fingerprint: a.fingerprint, picture: a.kind == .image))
    }

    /// Whether a file can have one: recorded footage, sound and pictures.
    public static func fits(_ a: MediaAsset) -> Bool { a.kind == .file || a.kind == .image }

    /// The preview of a file, when it was made.
    public static func made(_ a: MediaAsset, package: URL) -> URL? {
        guard fits(a) else { return nil }
        let u = url(a, package: package)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
}

/// Disks that are being ejected: their files count as gone already, so
/// nothing opens them again.
public enum Disks {
    private struct State {
        var volumes: [String: UUID] = [:] { didSet { links = [:] } }
        var links: [String: Bool] = [:]

        func contains(_ path: String) -> Bool {
            volumes.keys.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }
    private static let going = Mutex(State())

    /// A card put back and ejected again has the same path. The first
    /// eject's fallback must not undo the second.
    @discardableResult public static func leaving(_ volume: String) -> UUID {
        let id = UUID()
        going.withLock { $0.volumes[volume] = id }
        return id
    }

    /// It is out, or it was not ejected after all; whether it was leaving.
    @discardableResult public static func stayed(_ volume: String, attempt: UUID? = nil) -> Bool {
        going.withLock {
            guard let id = $0.volumes[volume], attempt == nil || attempt == id else { return false }
            $0.volumes[volume] = nil
            return true
        }
    }

    public static func isLeaving(_ path: String) -> Bool {
        let (known, volumes) = going.withLock { state -> (Bool?, [String: UUID]) in
            if state.volumes.isEmpty { return (false, [:]) }
            if state.contains(path) { return (true, [:]) }
            return (state.links[path], state.volumes)
        }
        if let known { return known }
        // Drawing asks repeatedly. Follow a link outside the lock, once per eject.
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return going.withLock {
            let answer = $0.contains(real)
            if $0.volumes == volumes { $0.links[path] = answer }
            return answer
        }
    }
}

extension MediaAsset {
    /// Where the original is on this Mac; nil when it is not here.
    public func original(package: URL?) -> String? {
        if Disks.isLeaving(path) { return nil }
        if FileManager.default.fileExists(atPath: path) { return path }
        // A file kept in the project, such as a recorded voice, moves with it.
        if let package, let r = path.range(of: ".\(Previews.packageExtension)/") {
            let own = package.appendingPathComponent(String(path[r.upperBound...])).path
            if FileManager.default.fileExists(atPath: own) { return own }
        }
        return nil
    }

    /// The asset with the file to read on this Mac: the original, or its
    /// preview when the original is elsewhere. With `small`, the preview
    /// whenever there is one. Unchanged when there is neither.
    public func here(package: URL?, small: Bool = false) -> MediaAsset {
        guard Previews.fits(self) else { return self }
        var a = self
        if small, let package, let p = Previews.made(self, package: package) { a.path = p.path; return a }
        if let o = original(package: package) { a.path = o } else if let package, let p = Previews.made(self, package: package) { a.path = p.path }
        return a
    }
}

extension Previews { static var packageExtension: String { ProjectStore.packageExtension } }

extension Project {
    /// The project with the files to read on this Mac. For looking and
    /// rendering only: what a command stores is the original's path.
    public func here(package: URL?, small: Bool = false) -> Project {
        var p = self
        for i in p.media.indices { p.media[i] = p.media[i].here(package: package, small: small) }
        return p
    }

    /// The project without the clips whose footage is nowhere on this Mac.
    public func withoutMissing(package: URL?) -> Project {
        let gone = Set(mediaOnTimeline.filter { a in
            Previews.fits(a) && a.original(package: package) == nil && package.flatMap { Previews.made(a, package: $0) } == nil
        }.map(\.id))
        var p = self
        for i in p.tracks.indices { p.tracks[i].clips.removeAll { gone.contains($0.asset) } }
        return p
    }

    /// Media on the timeline as it is now.
    public var mediaOnTimeline: [MediaAsset] {
        let used = Set(tracks.flatMap { $0.clips.map(\.asset) })
        return media.filter { used.contains($0.id) }
    }

    /// Media the film is made of: on the timeline of any version, or a take
    /// attached to a card.
    public var mediaInUse: Set<EntityID> {
        var out = Set<EntityID>()
        for t in tracks + otherStates.flatMap(\.tracks) { out.formUnion(t.clips.map(\.asset)) }
        for card in plan { for take in card.takes where take.suggested == nil { out.insert(take.asset) } }
        return out
    }
}

extension EditorSession {
    /// The project as it is now, with the files to read on this Mac.
    public var local: Project { project.here(package: url) }
}
