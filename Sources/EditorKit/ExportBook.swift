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
    /// `Project.renderDigest()` of the cut that was exported.
    public var digest: String
    /// Size and time of the file, which also tell it after it was moved or renamed.
    public var fingerprint: String
    /// The Mac that made it, when not this one.
    public var on: String?

    public init(project: Project, package: URL?, path: String, date: Date = Date(), preset: String?, format: ExportPreset?, digest: String, fingerprint: String, on: String? = nil) {
        id = "export_" + IDGenerator.newSeed()
        (self.project, self.package, self.path, self.date) = (project.id.raw, package?.path, path, date)
        (self.preset, self.format, self.digest, self.fingerprint, self.on) = (preset, format, digest, fingerprint, on)
        version = project.version?.raw
        versionName = project.versions.first { $0.id == project.version }?.name
    }

    /// Whether the cut this was made from is another one by now. Of its own
    /// version: work on another one leaves this film as it was.
    public func changed(at now: Project) -> Bool { (try? film(in: now).renderDigest()) != digest }

    /// The project with the version this was made from in front.
    public func film(in now: Project) -> Project { itsVersion(in: now).flatMap { now.showing($0) } ?? now }

    /// Whether `now` shows the version this was made from: only then does an export give this film again.
    public func isShown(in now: Project) -> Bool { now.id.raw == project && itsVersion(in: now) == now.version }

    private func itsVersion(in now: Project) -> EntityID? {
        // A film without versions becomes the first of them. One whose version was removed is compared with what is there.
        guard let version else { return now.versions.first?.id }
        return now.versions.first { $0.id.raw == version }?.id ?? now.version
    }
}

/// What was exported, kept in the settings folder: one file for each project.
public final class ExportBook: Sendable {
    /// A list shows this many. More are kept, for drafts that hold an older file.
    public static let listed = 10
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
            let all = [record] + Self.read(url)
            try Self.encoder.encode(Array(all.prefix(Self.kept))).write(to: url, options: .atomic)
        }
    }

    /// Changes when an export was added, by whoever made it.
    public var stamp: Date? { (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date }

    /// The export a file is, by its size and time, wherever it is now. nil: Bombilla did not make it,
    /// or something else took its place.
    public func record(of file: String) -> ExportRecord? {
        guard let mark = try? Editor.fingerprint(URL(fileURLWithPath: file)) else { return nil }
        return record(of: file, fingerprint: mark)
    }

    func record(of file: String, fingerprint: String) -> ExportRecord? {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        let same = files.flatMap(Self.read).filter { $0.fingerprint == fingerprint }
        return same.first { $0.path == file } ?? same.max { $0.date < $1.date }
    }

    /// The export a file is, when its film was cut differently since.
    /// `open` is the project in the window; another one is read from its folder.
    public func outdated(_ file: String, open: Project?) -> ExportRecord? {
        guard let r = record(of: file) else { return nil }
        if let open, open.id.raw == r.project { return r.changed(at: open) ? r : nil }
        guard let package = r.package, let there = ProjectStore.peek(at: URL(fileURLWithPath: package)), there.id.raw == r.project else { return nil }
        return r.changed(at: there) ? r : nil
    }
}
