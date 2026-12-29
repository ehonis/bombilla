import CryptoKit
import EditorCore
import Foundation

/// Files kept inside a project, in the package's `files` folder, each named
/// by what it holds: the source, assets and fonts of layers and finished
/// files imported with them. A file is never changed, so undo, versions and
/// a crash can always go back to it.
public struct ProjectFiles: Sendable {
    public let folder: URL

    public init(package: URL) { folder = package.appendingPathComponent("files", isDirectory: true) }

    public func url(_ stored: String) -> URL { folder.appendingPathComponent(stored) }

    public static func digest(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// Digest of a file, read in pieces: a finished video may be large.
    public static func digest(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { sha.update(data: d) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func name(_ digest: String, like path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext.isEmpty || ext.count > 8 || !ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) ? digest : digest + "." + ext
    }

    /// Keeps `data`; `path` gives the kind of file. Returns the stored name.
    public func store(_ data: Data, as path: String) throws -> String {
        let name = Self.name(Self.digest(data), like: path)
        if (try? read(name)) == nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url(name), options: .atomic)
        }
        return name
    }

    /// Keeps a copy of a file (a clone, where the disk can).
    public func store(file: URL) throws -> String {
        let name = Self.name(try Self.digest(of: file), like: file.path)
        if let there = try? Self.digest(of: url(name)), name.hasPrefix(there) { return name }
        // Not there, or damaged.
        try? FileManager.default.removeItem(at: url(name))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmp = folder.appendingPathComponent(".new-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: file, to: tmp)
            try FileManager.default.moveItem(at: tmp, to: url(name))
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        return name
    }

    /// What a stored file holds. A file that is not what its name says was
    /// changed outside the editor and is refused.
    public func read(_ stored: String) throws -> Data {
        guard CodeLayer.stored(stored), let d = try? Data(contentsOf: url(stored)) else { throw EditorError(.notFound, "the project's file \(stored) is missing from its files folder") }
        guard stored.hasPrefix(Self.digest(d)) else { throw EditorError(.io, "the project's file \(stored) was changed outside the editor") }
        return d
    }

    /// Writes a layer's files into a folder, as its code expects them.
    public func write(_ files: [String: String], to dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (path, stored) in files.sorted(by: { $0.key < $1.key }) {
            guard CodeLayer.safe(path) else { throw EditorError.invalid("\"\(path)\" is not a path inside the folder") }
            let to = dir.appendingPathComponent(path)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try read(stored).write(to: to, options: .atomic)
        }
    }

    /// Keeps every file of a folder; hidden files and links are left out.
    public func store(folder dir: URL) throws -> [String: String] {
        guard let e = FileManager.default.enumerator(atPath: dir.path) else { throw EditorError(.notFound, "no folder at \(dir.path)") }
        var out: [String: String] = [:], bytes = 0
        for case let path as String in e {
            let name = (path as NSString).lastPathComponent
            let kind = e.fileAttributes?[.type] as? FileAttributeType
            if name == "node_modules" || name.hasPrefix(".") {
                if kind == .typeDirectory { e.skipDescendants() }
                continue
            }
            guard kind == .typeRegular else { continue }
            bytes += (e.fileAttributes?[.size] as? Int) ?? 0
            guard out.count < 2000, bytes < 2 << 30 else {
                throw EditorError.invalid("\(dir.path) holds more than 2000 files or 2 GB; give the layer only what it needs", parameter: "folder")
            }
            out[path] = try store(file: dir.appendingPathComponent(path))
        }
        guard !out.isEmpty else { throw EditorError(.notFound, "no files in \(dir.path)") }
        return out
    }
}
