import EditorCore
import EditorKit
import Foundation

/// What one Mac asks Bombilla's command line on another, as one line of JSON
/// on its standard input. Answers come back one per line: how far it is,
/// then the result or what went wrong. ssh carries it; nothing listens on
/// the network.
public struct MacRequest: Codable, Sendable {
    public enum Act: String, Codable, Sendable {
        /// Who is there: version, where it works, free space.
        case hello
        case cards, list
        /// Reads files as media and makes their previews in a folder to fetch.
        case previews
        /// Finds media of a project there.
        case find
        case export
        /// Deletes what was kept there for a project, or for all.
        case clear
    }

    /// Raised when the two ends would no longer understand each other.
    public static let version = 1

    public var act: Act
    public var version = Self.version
    public var path: String?
    public var paths: [String]?
    public var footage: UserSettings.FootageSettings?
    public var folders: [String]?
    public var media: [MediaAsset]?
    public var preset: ExportPreset?
    /// Export what has only a preview, too.
    public var draft: Bool?
    public var id: String?

    public init(_ act: Act) { self.act = act }
}

struct MacHello: Codable, Sendable {
    var app: String
    var version: Int
    /// The folder this Mac's work is kept in there.
    var work: String
    var free: Int
}

struct MacPreviews: Codable, Sendable {
    var assets: [MediaAsset]
    var failed: [String: String]
    /// The folder that holds the previews, named as in a project.
    var folder: String
}

struct MacExport: Codable, Sendable {
    var report: ExportEngine.Report
    var file: String
}

struct MacAnswer: Codable, Sendable {
    var progress: Double?
    var message: String?
    var result: JSONValue?
    var error: String?
}

/// Another Mac, reached with ssh and rsync, both part of macOS.
public struct MacLink: Sendable {
    let name: String
    let mac: UserSettings.OtherMac
    /// The ssh program of this link; tests in this process put another in its place.
    var ssh = MacLink.ssh

    public init(_ name: String, settings: UserSettings) throws {
        guard let m = settings.macs[name] else {
            let known = settings.macs.keys.sorted().joined(separator: ", ")
            throw EditorError(.notFound, "no Mac named \(name); " + (known.isEmpty ? "add one with mac.set" : "there is \(known)"))
        }
        (self.name, mac) = (name, m)
        try Self.check(m)
    }

    static func check(_ m: UserSettings.OtherMac) throws {
        // It becomes an argument of ssh: never an option, never a second word.
        guard !m.ssh.isEmpty, !m.ssh.hasPrefix("-"), !m.ssh.contains(where: { $0.isWhitespace || $0 == ":" || $0.isNewline }) else {
            throw EditorError.invalid("ssh is a name from ~/.ssh/config or user@host", parameter: "ssh")
        }
        guard !m.tool.isEmpty else { throw EditorError.invalid("tool is the path of Bombilla's command line there", parameter: "tool") }
    }

    /// The ssh program; a test of the whole app puts another in its place.
    private static var ssh: String { ProcessInfo.processInfo.environment["BOMBILLA_SSH"] ?? "/usr/bin/ssh" }
    /// Never a question: there may be nobody to answer it.
    private static let options = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15"]

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Asks one thing and waits for its answer. Stopping the task ends the other side too.
    func ask<T: Decodable>(_ r: MacRequest, as: T.Type, environment: [String: String] = [:],
                           progress: @Sendable (Double, String) async throws -> Void = { _, _ in }) async throws -> T {
        let tool = mac.tool.hasPrefix("~/") ? "\"$HOME\"/" + Self.quoted(String(mac.tool.dropFirst(2))) : Self.quoted(mac.tool)
        let env = environment.sorted { $0.key < $1.key }.map { "\($0.key)=\(Self.quoted($0.value)) " }.joined()
        let p = Process(), into = Pipe(), out = Pipe(), problems = Pipe()
        p.executableURL = URL(fileURLWithPath: ssh)
        p.arguments = Self.options + [mac.ssh, env + tool + " remote"]
        (p.standardInput, p.standardOutput, p.standardError) = (into, out, problems)
        let said = Tail(problems.fileHandleForReading)
        do { try p.run() } catch { throw EditorError(.io, "ssh could not be started: \(error.localizedDescription)") }
        let running = Unchecked(p)
        return try await withTaskCancellationHandler {
            // Its end stays open until the answer is here: the other side stops when it closes.
            try into.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(r) + [0x0A])
            var result: JSONValue?
            for try await line in out.fileHandleForReading.bytes.lines {
                // A login script may print something of its own.
                guard let a = try? JSONDecoder().decode(MacAnswer.self, from: Data(line.utf8)) else { continue }
                if let e = a.error { p.terminate(); throw EditorError(.io, "\(name): \(e)") }
                if let r = a.result { result = r; break }
                do { try await progress(a.progress ?? 0, a.message ?? "") } catch { p.terminate(); throw error }
            }
            try? into.fileHandleForWriting.close()
            try Task.checkCancellation()
            guard let result else {
                // It has closed its output, so nothing more can come.
                let status = await p.finish(within: 5)
                try Task.checkCancellation()
                throw EditorError(.io, Self.explain(name, mac, status: status, said: said.text))
            }
            do { return try result.decode(T.self) } catch { throw EditorError(.io, "\(name) runs another version of Bombilla; install the same on both") }
        } onCancel: { running.value.stop() }
    }

    private static func explain(_ name: String, _ mac: UserSettings.OtherMac, status: Int32, said: String) -> String {
        let last = said.split(separator: "\n").suffix(3).joined(separator: " ")
        return switch status {
        case 255: "cannot reach \(name): \(last). `ssh \(mac.ssh) true` must work without asking for a password"
        case 127, 126: "Bombilla is not at \(mac.tool) on \(name); run scripts/install.sh there, or set tool with mac.set"
        default: "\(name) stopped before it answered (status \(status)): \(last)"
        }
    }

    /// Who is there. With a project, also makes the folder its export works in.
    func hello(project: EntityID? = nil) async throws -> MacHello {
        var r = MacRequest(.hello)
        r.id = project?.raw
        let h = try await ask(r, as: MacHello.self)
        guard h.version == MacRequest.version else { throw EditorError(.conflict, "\(name) has Bombilla \(h.app), which does not go with this one (\(Editor.version)); install the same on both") }
        return h
    }

    /// Makes a folder there equal to one here; only what differs travels.
    func send(_ from: URL, to: String) async throws { try await sync(from.path + "/", "\(mac.ssh):\(to)/", ["--delete"], what: "sending to") }
    /// Copies a folder's files, or one file, from there.
    func fetch(folder: String, to: URL) async throws { try await sync("\(mac.ssh):\(folder)/", to.path + "/", [], what: "fetching from") }
    func fetch(file: String, to: URL) async throws { try await sync("\(mac.ssh):\(file)", to.path, [], what: "fetching from") }

    private func sync(_ from: String, _ to: String, _ more: [String], what: String) async throws {
        let p = Process(), problems = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/rsync")
        p.arguments = ["-rtL"] + more + ["-e", ([ssh] + Self.options).joined(separator: " "), from, to]
        (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, problems)
        let said = Tail(problems.fileHandleForReading)
        do { try p.run() } catch { throw EditorError(.io, "rsync could not be started: \(error.localizedDescription)") }
        let status = await p.finish()
        try Task.checkCancellation()
        guard status == 0 else { throw EditorError(.io, "\(what) \(name) failed: \(said.text.split(separator: "\n").suffix(3).joined(separator: " "))") }
    }

    /// The end of what a program writes, read as it comes so it never waits for us.
    private final class Tail: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        init(_ h: FileHandle) {
            h.readabilityHandler = { [weak self] h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil } else { self?.add(d) }
            }
        }
        private func add(_ d: Data) { lock.withLock { data = (data + d).suffix(4000) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }
}
