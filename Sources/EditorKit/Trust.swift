import EditorCore
import Foundation

/// Which code this Mac may run. A project can hold programs, and a project
/// can come from anywhere, so code runs only when it was written here or the
/// person allowed it. Approval is for the code itself (its files and
/// command), never for a project's name or place: changed code is new code.
/// Kept in the settings folder, outside every project. No tool grants it.
public final class TrustStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var allowed: Set<String>
    /// When the file was last changed as we read it.
    private var read: Date?

    public init(directory: URL) {
        url = directory.appendingPathComponent("allowed-code.json")
        read = Self.changed(url)
        allowed = Self.saved(url)
    }

    public func allows(_ code: String) -> Bool {
        lock.withLock {
            if allowed.contains(code) { return true }
            // The command line may have allowed it meanwhile.
            let now = Self.changed(url)
            if now != read {
                read = now
                allowed.formUnion(Self.saved(url))
            }
            return allowed.contains(code)
        }
    }

    private static func changed(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
    private static func saved(_ url: URL) -> Set<String> { (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url))) ?? [] }

    public func allow(_ codes: some Sequence<String>) throws {
        try lock.withLock {
            // Another process (the command line) may have added some.
            let saved = Self.saved(url)
            let all = allowed.union(saved).union(codes)
            if all != saved {
                let e = JSONEncoder()
                e.outputFormatting = [.sortedKeys, .prettyPrinted]
                try e.encode(all.sorted()).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            allowed = all
        }
    }
}

/// Code of a project that this Mac has not been allowed to run.
public struct ForeignCode: Sendable {
    public var name: String
    /// What would run: the command, the page, or the folder.
    public var runs: String
    public var code: String
    /// Its files, and what each is stored as (see `ProjectFiles`).
    public var files: [String: String]
}

extension Editor {
    /// Refuses code that came with the project until the person allows it.
    public nonisolated func checkMayRun(_ a: MediaAsset, package: URL) throws {
        guard let code = a.codeID(package: package), !trust.allows(code) else { return }
        throw EditorError(.conflict, "\(a.name) is code that came with the project; only the person can allow it, in the app or with `bombilla allow <project>`")
    }
}

extension TrustStore {
    /// The code in a project, in all its versions, that may not run here yet.
    public func foreign(in p: Project, package: URL) -> [ForeignCode] {
        var seen = Set<String>()
        return (p.media + p.versions.flatMap(\.state.layers)).compactMap { a in
            guard a.layer?.runsCode != false, let code = a.codeID(package: package), !allows(code), seen.insert(code).inserted else { return nil }
            let runs = switch a.layer?.engine {
            case .script: (a.layer?.command ?? []).joined(separator: " ")
            case .some: "web page \(a.layer?.entry ?? "")"
            case nil: "HyperFrames composition, the folder \(a.path) in the project"
            }
            return ForeignCode(name: a.name, runs: runs, code: code, files: a.layer?.files ?? [:])
        }
    }
}

extension CodeLayer {
    /// Whether anything of it is run when it renders.
    public var runsCode: Bool { !isNative && (engine == .html || command != nil) }

    /// Names the code of a layer: everything that decides what runs, and
    /// nothing else. Its controls are data. Nil when it holds no code. Files
    /// that nothing runs yet count: a command added later would run them.
    public var codeID: String? {
        guard runsCode || !isNative && !files.isEmpty else { return nil }
        // Each part under its own name, so no two layers read the same.
        struct Code: Encodable { var engine: String, entry: String?, command: [String]?, files: [String: String] }
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return "layer:" + ProjectFiles.digest((try? e.encode(Code(engine: engine.rawValue, entry: entry, command: command, files: files))) ?? Data())
    }
}

extension MediaAsset {
    /// Names the code this asset runs, if any. A HyperFrames folder is edited
    /// in place by other programs, so it is named by the folder itself: a
    /// copy, or a project from another Mac, is another folder.
    public func codeID(package: URL) -> String? {
        if let layer { return layer.codeID }
        guard isHyperFrames else { return nil }
        let folder = package.appendingPathComponent(path, isDirectory: true)
        guard let a = try? FileManager.default.attributesOfItem(atPath: folder.path),
              let node = a[.systemFileNumber] as? NSNumber, let volume = a[.systemNumber] as? NSNumber else { return nil }
        return "hyperframes:\(id.raw):\(volume):\(node):\(Int((a[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0))"
    }
}
