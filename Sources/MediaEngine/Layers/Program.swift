import EditorCore
import Foundation

/// Runs the program of a script layer: no shell in between, output to a file.
enum Program {
    struct Result: Sendable { var status: Int32; var output: String }

    static func run(_ argv: [String], in folder: URL, environment extra: [String: String], log: URL, timeout: Double) async throws -> Result {
        guard let first = argv.first, !first.isEmpty else { throw EditorError.invalid("the layer has no command", parameter: "command") }
        let p = Process()
        var env = ProcessInfo.processInfo.environment
        // An app started from the Finder has a bare PATH; Homebrew's folders are where ffmpeg, python and node usually are.
        env["PATH"] = (["/opt/homebrew/bin", "/usr/local/bin"] + (env["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)).joined(separator: ":")
        env.merge(extra) { $1 }
        p.environment = env
        p.currentDirectoryURL = folder
        let own = folder.appendingPathComponent(first)
        if first.hasPrefix("/") || FileManager.default.isExecutableFile(atPath: own.path) {
            p.executableURL = first.hasPrefix("/") ? URL(fileURLWithPath: first) : own
            p.arguments = Array(argv.dropFirst())
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = argv
        }
        p.standardInput = FileHandle.nullDevice
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let out = try FileHandle(forWritingTo: log)
        defer { try? out.close() }
        p.standardOutput = out
        p.standardError = out
        do { try p.run() } catch { throw EditorError(.io, "\(first) could not be started: \(error.localizedDescription)") }
        let deadline = Date().addingTimeInterval(timeout)
        var stopped: Date?
        while p.isRunning {
            if stopped == nil, Task.isCancelled || Date() > deadline { stopped = Date(); p.terminate() }
            if let stopped, Date().timeIntervalSince(stopped) > 5 { kill(p.processIdentifier, SIGKILL) }
            // A cancelled task does not sleep; this wait must.
            await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) { c.resume() } }
        }
        try Task.checkCancellation()
        if stopped != nil { throw EditorError(.io, "\(first) was stopped after \(Int(timeout)) s (setting layers.timeoutSeconds)") }
        let text = (try? Data(contentsOf: log)).map { String(decoding: $0.suffix(20_000), as: UTF8.self) } ?? ""
        return Result(status: p.terminationStatus, output: text)
    }
}
