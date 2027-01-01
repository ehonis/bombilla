import AVFoundation
import CryptoKit
import EditorCore
import EditorKit
import Foundation
import UniformTypeIdentifiers

/// Reading what a camera recorded: cards, folders, and copying from them.
public enum Footage {
    /// A file on a card or in a folder.
    public struct File: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case video, sound, picture }
        public var path: String
        public var name: String
        public var kind: Kind
        public var bytes: Int
        public var recorded: Date
        public var fingerprint: String
        public var info: MediaInfo?
        /// Why it cannot be used, when it cannot.
        public var problem: String?
    }

    public struct Listing: Codable, Sendable {
        public var folder: String
        public var files: [File]
        /// Other files by their ending, such as a camera's own index files.
        public var others: [String: Int]
    }

    /// A card, camera or disk that is connected.
    public struct Card: Codable, Sendable {
        public var name: String
        public var path: String
        public var bytes: Int
        public var free: Int
        /// It has the folders a camera makes.
        public var camera: Bool
    }

    /// Connected volumes, a camera's first.
    public static func cards() -> [Card] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsRootFileSystemKey, .volumeIsBrowsableKey]
        let fm = FileManager.default
        return (fm.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []).compactMap { u -> Card? in
            guard let v = try? u.resourceValues(forKeys: keys), v.volumeIsRootFileSystem != true, v.volumeIsBrowsable == true, u.path.hasPrefix("/Volumes/") else { return nil }
            let camera = ["DCIM", "PRIVATE", "AVCHD", "XDROOT"].contains { fm.fileExists(atPath: u.appendingPathComponent($0).path) }
            return Card(name: v.volumeName ?? u.lastPathComponent, path: u.path, bytes: v.volumeTotalCapacity ?? 0, free: v.volumeAvailableCapacity ?? 0, camera: camera)
        }.sorted { ($0.camera ? 0 : 1, $0.name) < ($1.camera ? 0 : 1, $1.name) }
    }

    static func kind(_ url: URL) -> File.Kind? {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if t.conforms(to: .audio) { return .sound }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        return t.conforms(to: .image) ? .picture : nil
    }

    /// Most files one listing reads.
    public static let limit = 10_000

    /// Everything in a folder and the folders in it, oldest recording first.
    public static func list(_ folder: String, progress: @escaping @Sendable (Int, Int) async throws -> Void = { _, _ in }) async throws -> Listing {
        let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).standardizedFileURL
        try check(root)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw EditorError(.notFound, "no folder at \(root.path)")
        }
        let (found, others) = try await MediaReads.files.run { try walk(root) }
        var files = [File?](repeating: nil, count: found.count)
        try await withThrowingTaskGroup(of: (Int, File).self) { group in
            var next = 0, done = 0
            func launch() { let i = next, (url, kind) = found[i]; next += 1; group.addTask { (i, try await read(url, kind)) } }
            for _ in 0..<min(6, found.count) { launch() }
            while let (i, f) = try await group.next() {
                files[i] = f
                done += 1
                try await progress(done, found.count)
                try Task.checkCancellation()
                if next < found.count { launch() }
            }
        }
        let sorted = files.compactMap { $0 }.sorted { ($0.recorded, $0.path) < ($1.recorded, $1.path) }
        return Listing(folder: root.path, files: sorted, others: others)
    }

    private static func check(_ url: URL) throws {
        try Task.checkCancellation()
        if Disks.isLeaving(url.path) {
            throw EditorError(.io, "\(url.path) is on a disk that is being ejected. Wait a moment, reconnect the disk if needed, and try again.")
        }
    }

    private static func walk(_ root: URL) throws -> ([(URL, File.Kind)], [String: Int]) {
        try check(root)
        guard FileManager.default.isReadableFile(atPath: root.path),
              let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw EditorError(.io, "cannot read \(root.path)")
        }
        var found: [(URL, File.Kind)] = [], others: [String: Int] = [:]
        for case let u as URL in e where (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            try check(root)
            if let k = kind(u) { found.append((u, k)) } else { others[u.pathExtension.uppercased(), default: 0] += 1 }
            guard found.count <= limit else { throw EditorError.invalid("\(root.path) holds more than \(limit) media files; name a folder in it", parameter: "path") }
        }
        return (found, others)
    }

    private static func details(_ url: URL, _ kind: File.Kind) -> File {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        return File(path: url.path, name: url.lastPathComponent, kind: kind, bytes: (a?[.size] as? NSNumber)?.intValue ?? 0,
                    recorded: a?[.modificationDate] as? Date ?? .distantPast, fingerprint: (try? Editor.fingerprint(url)) ?? "")
    }

    /// One file's facts. A file that cannot be read says why.
    static func read(_ url: URL, _ kind: File.Kind) async throws -> File {
        try await MediaReads.files.run {
            try check(url)
            var f = details(url, kind)
            try check(url)
            do { f.info = try await AVMediaProber.read(url) }
            catch is CancellationError { throw CancellationError() }
            catch { f.problem = (error as? EditorError)?.message ?? error.localizedDescription }
            try check(url)
            if let recorded = f.info?.recorded { f.recorded = Date(timeIntervalSince1970: recorded) }
            return f
        }
    }

    /// The files named, and those in the folders named, oldest name first.
    static func expand(_ paths: [String]) throws -> [String] {
        try paths.flatMap { raw -> [String] in
            let u = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
            guard (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return [u.path] }
            return try walk(u).0.map(\.0.path).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    /// The nearest folder above that exists.
    private static func existing(_ u: URL) -> URL {
        var u = u
        while u.path != "/", !FileManager.default.fileExists(atPath: u.path) { u = u.deletingLastPathComponent() }
        return u
    }

    /// Names the disk a file or folder is on, or would be on.
    static func volume(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: existing(u).path))?[.systemNumber] as? NSNumber)?.intValue ?? -1 }
    static func free(_ u: URL) -> Int? {
        let v = try? existing(u).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // Cards and network disks only know the plain one.
        return v?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? Int($0) : nil } ?? v?.volumeAvailableCapacity
    }

    /// Reads files as media to add to a project, each with an id of its own.
    static func assets(_ paths: [String]) async -> (assets: [MediaAsset], failed: [String: String]) {
        var out: [MediaAsset] = [], failed: [String: String] = [:]
        for raw in paths {
            let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
            do {
                guard FileManager.default.isReadableFile(atPath: url.path) else { throw EditorError(.notFound, "cannot read \(url.path)") }
                let info = try await AVMediaProber().probe(url)
                out.append(MediaAsset(id: .random("media"), path: url.path, name: url.lastPathComponent, fingerprint: try await MediaReads.files.run { try Editor.fingerprint(url) }, info: info,
                                      kind: info.video?.codec.hasPrefix("image/") == true ? .image : .file))
            } catch { failed[url.path] = (error as? EditorError)?.message ?? error.localizedDescription }
        }
        return (out, failed)
    }

    // MARK: finding

    /// Finds files again by name and size in folders, for media whose path is not here.
    public static func find(_ wanted: [MediaAsset], in folders: [String]) -> [EntityID: String] {
        guard !wanted.isEmpty else { return [:] }
        var names: [String: [MediaAsset]] = [:]
        for a in wanted { names[(a.path as NSString).lastPathComponent.lowercased(), default: []].append(a) }
        var out: [EntityID: String] = [:]
        for folder in folders {
            let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                guard let same = names[u.lastPathComponent.lowercased()], let size = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize else { continue }
                // Two cards can hold files of one name: the size, and then the date, tell them apart.
                for a in same where a.fingerprint.hasPrefix("\(size)-") && (out[a.id] == nil || (try? Editor.fingerprint(u)) == a.fingerprint) { out[a.id] = u.path }
            }
            if out.count == wanted.count { break }
        }
        return out
    }

    // MARK: copying

    /// Copies a file and reads the copy back to compare it. The copy keeps
    /// the dates. Returns where it went: beside a different file of the same
    /// name it gets a number; the same file already there is not copied again.
    static func copy(_ from: URL, into folder: URL, progress: @escaping @Sendable (Int) async throws -> Void) async throws -> URL {
        let fm = FileManager.default, print = try Editor.fingerprint(from), bytes = Int(print.prefix { $0 != "-" }) ?? 0
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var to = folder.appendingPathComponent(from.lastPathComponent), n = 2
        while fm.fileExists(atPath: to.path) {
            if try same(from, to) { try await progress(bytes); return to }
            to = folder.appendingPathComponent("\(from.deletingPathExtension().lastPathComponent) \(n).\(from.pathExtension)")
            n += 1
        }
        let tmp = folder.appendingPathComponent(".bombilla-copy-\(UUID().uuidString)")
        do {
            let digest = try await stream(from, to: tmp, progress)
            guard try ProjectFiles.digest(of: tmp) == digest else { throw EditorError(.io, "the copy of \(from.lastPathComponent) is not the same as the original; the card or the disk may be failing") }
            let a = try fm.attributesOfItem(atPath: from.path)
            try fm.setAttributes([.modificationDate: a[.modificationDate] as? Date ?? Date(), .creationDate: a[.creationDate] as? Date ?? Date()], ofItemAtPath: tmp.path)
            try fm.moveItem(at: tmp, to: to)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        return to
    }

    /// Whether two files hold the same.
    private static func same(_ a: URL, _ b: URL) throws -> Bool {
        let size = { (u: URL) in try u.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        guard try size(a) == size(b) else { return false }
        return try ProjectFiles.digest(of: a) == ProjectFiles.digest(of: b)
    }

    private static func stream(_ from: URL, to: URL, _ progress: @Sendable (Int) async throws -> Void) async throws -> String {
        guard FileManager.default.createFile(atPath: to.path, contents: nil) else { throw EditorError(.io, "cannot write to \(to.deletingLastPathComponent().path)") }
        let r = try FileHandle(forReadingFrom: from), w = try FileHandle(forWritingTo: to)
        defer { try? r.close(); try? w.close() }
        // Read back from the disk, not from memory.
        _ = fcntl(w.fileDescriptor, F_NOCACHE, 1)
        var sha = SHA256()
        while let d = try r.read(upToCount: 8 << 20), !d.isEmpty {
            try Task.checkCancellation()
            sha.update(data: d)
            try w.write(contentsOf: d)
            try await progress(d.count)
        }
        try w.synchronize()
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
