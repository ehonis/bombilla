import EditorCore
import Foundation

/// A finished export as it was when it was written: which cut it shows, and how it was made.
public struct ExportRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var project: String
    /// The project's package, so its cut can be compared while another one is open.
    public var package: String?
    public var path: String
    public var date: Date
    /// The preset's name, and the format it stood for then.
    public var preset: String?
    public var format: ExportPreset?
    public var version: String?, versionName: String?
    /// Its `Version.made`.
    public var made: String?
    /// `Project.renderDigest()` of the cut that was exported.
    public var digest: String
    /// Size and time of the file.
    public var fingerprint: String
    /// The same with its number on the disk, which tells it after it was moved or renamed there.
    public var mark: String?
    /// The Mac that made it, when not this one.
    public var on: String?

    public init(project: Project, package: URL?, path: String, date: Date = Date(), preset: String?, format: ExportPreset?, digest: String, fingerprint: String, mark: String? = nil, on: String? = nil) {
        id = "export_" + IDGenerator.newSeed()
        (self.project, self.package, self.path, self.date) = (project.id.raw, package?.path, path, date)
        (self.preset, self.format, self.digest, self.fingerprint, self.mark, self.on) = (preset, format, digest, fingerprint, mark, on)
        version = (project.version ?? project.lastVersion)?.raw
        made = project.openCut.made
        versionName = project.versions.first { $0.id == project.version }?.name
    }

    /// Whether the cut this was made from is another one by now. Of its own version: work on
    /// another one leaves this film as it was, and where its version is gone nothing can be compared.
    public func changed(at now: Project) -> Bool { film(in: now).map { (try? $0.renderDigest()) != digest } ?? false }

    /// The project with the version this was made from in front; nil where that one is gone.
    public func film(in now: Project) -> Project? {
        guard now.versions.isEmpty else { return now.versions.first { isOf($0.id, $0.made) }.flatMap { now.showing($0.id) } }
        return now.lastVersion.map { isOf($0, now.lastMade) } ?? (version == nil) ? now : nil
    }

    /// Whether `now` shows the version this was made from: only then does an export give this film
    /// again. A version that was removed is shown by no other, also when just one is left.
    public func isShown(in now: Project) -> Bool {
        now.id.raw == project && film(in: now).map { $0.version == now.version } ?? false
    }

    /// Whether the project this was made from is still at its place while `open` is another one
    /// with its id: a copy, with a cut of its own.
    public func isCopy(_ open: URL) -> Bool {
        func number(_ p: String) -> [NSNumber]? {
            guard let a = try? FileManager.default.attributesOfItem(atPath: p), let n = a[.systemFileNumber] as? NSNumber, let d = a[.systemNumber] as? NSNumber else { return nil }
            return [d, n]
        }
        guard let package, FileManager.default.fileExists(atPath: package + "/project.json") else { return false }
        if let there = ProjectStore.peek(at: URL(fileURLWithPath: package)), there.id.raw != project { return false }
        return number(package) != number(open.path)
    }

    /// A film without versions became the first of them (`AddVersion`).
    private func isOf(_ id: EntityID, _ made: String?) -> Bool { made == self.made && version.map { $0 == id.raw } ?? id.raw.hasSuffix("_before") }
}

/// What was exported, kept in the settings folder: one file for each project.
public final class ExportBook: Sendable {
    /// A list shows this many different files.
    public static let listed = 10
    /// Writes that are kept of one project, whatever became of the file.
    static let kept = 100

    let folder: URL

    public init(directory: URL) { folder = directory.appendingPathComponent("exports", isDirectory: true) }

    private func locked<T>(_ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX) == 0 else { if fd >= 0 { close(fd) }; throw EditorError(.io, "the exports in \(folder.path) cannot be changed") }
        defer { close(fd) }
        return try work()
    }

    /// A project's id comes from its file and becomes the name of one here.
    private func url(_ project: String) -> URL? {
        guard project.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil else { return nil }
        return folder.appendingPathComponent(project + ".json")
    }

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970; return d }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        (e.dateEncodingStrategy, e.outputFormatting) = (.millisecondsSince1970, [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return e
    }()

    private static func read(_ url: URL) -> [ExportRecord] { (try? decoder.decode([ExportRecord].self, from: Data(contentsOf: url))) ?? [] }

    /// Where the same film goes when it is made again: "Film 2.mp4" beside "Film.mp4", then "Film 3.mp4".
    /// No name that stands for another export of it is used twice, even where that file is gone.
    public func free(beside file: URL, of project: String) -> URL {
        let folder = file.deletingLastPathComponent(), known = Set(all(of: project).map(\.path))
        func at(_ name: String) -> URL { folder.appendingPathComponent(name).appendingPathExtension(file.pathExtension) }
        func taken(_ u: URL) -> Bool { known.contains(u.path) || FileManager.default.fileExists(atPath: u.path) }
        #if DEBUG
        SlowDisk.wait(file.path)
        #endif
        var name = file.deletingPathExtension().lastPathComponent, n = 2
        // "Film 2" counts on only where there is a "Film": "Trip 2026" is a name.
        if let space = name.lastIndex(of: " "), let last = Int(name[name.index(after: space)...]), last > 1, last < 10_000, taken(at(String(name[..<space])))  {
            (name, n) = (String(name[..<space]), last + 1)
        }
        while taken(at("\(name) \(n)")) { n += 1 }
        return at("\(name) \(n)")
    }

    /// Everything kept of a project, newest first.
    public func all(of project: String) -> [ExportRecord] { url(project).map(Self.read) ?? [] }

    /// The newest export at each path: what was there before it is gone.
    public func recent(of project: String) -> [ExportRecord] {
        var paths = Set<String>()
        return Array(all(of: project).filter { paths.insert($0.path).inserted }.prefix(Self.listed))
    }

    public func add(_ record: ExportRecord) throws {
        guard let url = url(record.project) else { throw EditorError.invalid("this project's id cannot name a file") }
        try locked {
            let all = [record] + Self.read(url), held = all.count > Self.kept ? held() : []
            var paths = Set<String>()
            let stay = all.enumerated().filter { i, r in
                let newest = paths.insert(r.path).inserted
                if i < Self.kept || (newest && paths.count <= Self.listed) { return true }
                return held.contains { ($0.file == r.path && newest) || Editor.fits($0.fingerprint ?? "", r.fingerprint) }
            }
            try Self.encoder.encode(stay.map(\.element)).write(to: url, options: .atomic)
        }
    }

    private struct Held: Decodable { var file: String, fingerprint: String?, state: String }

    /// The films in drafts and the queue: what is known of them stays, however much is exported
    /// since. The posts lie beside this folder, each in a file (`PostBook` in Posting writes them).
    private func held() -> [Held] {
        struct Draft: Decodable { var parts: [Held] }
        let posts = folder.deletingLastPathComponent().appendingPathComponent("posts")
        let files = (try? FileManager.default.contentsOfDirectory(at: posts, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Draft.self, from: Data(contentsOf: $0)) }
            .flatMap(\.parts).filter { $0.state == "draft" && !$0.file.isEmpty }
    }

    /// Changes when an export was added, by whoever made it.
    public var stamp: Date? { (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date }

    /// Everything that is kept, read once for many questions.
    struct Index: Sendable {
        fileprivate let all: [String: [ExportRecord]]

        /// The export a file is. At the place it was written its size and time tell; anywhere else its
        /// number has to fit too. nil: Bombilla did not make it, or it cannot be told for sure.
        func record(of file: String, mark: String) -> ExportRecord? {
            let same = all[Editor.fingerprint(of: mark)] ?? []
            return same.filter { $0.path == file }.max { $0.date < $1.date } ?? same.filter { $0.mark == mark }.max { $0.date < $1.date }
        }
    }

    func index() -> Index {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        return Index(all: Dictionary(grouping: files.flatMap(Self.read), by: \.fingerprint))
    }

    public func record(of file: String) -> ExportRecord? {
        (try? Editor.mark(URL(fileURLWithPath: file))).flatMap { index().record(of: file, mark: $0) }
    }
}
