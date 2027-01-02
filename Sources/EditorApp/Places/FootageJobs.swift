import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The long jobs about footage: previews, copies and looking for files that moved.
extension MainWindowController {
    struct ToolFailure: Error {
        let message: String
        var code: EditorError.Code?
    }

    /// Runs a tool that starts a job and waits for its result, telling how far it is.
    func follow(_ name: String, _ args: [String: JSONValue], progress: (_ id: String, _ part: Double, _ message: String) -> Void) async -> Result<JSONValue, ToolFailure> {
        guard let tool = runtime.tool(name) else { return .failure(ToolFailure(message: "no tool \(name)")) }
        await beforeTool?()
        do {
            let r = try await tool.call(runtime.editor, arguments: .object(args))
            guard let id = r["jobId"]?.stringValue else { return .success(r) }
            while true {
                let i = try await runtime.jobs.info(id)
                switch i.state {
                case .running: progress(id, i.progress, i.message)
                case .done: return .success(i.result ?? .null)
                case .cancelled: return .failure(ToolFailure(message: "stopped"))
                default: return .failure(ToolFailure(message: i.error ?? "it failed"))
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch { return .failure(ToolFailure(message: PlainWords.message(error), code: (error as? EditorError)?.code)) }
    }

    /// The same with the status bar for its messages.
    func followInStatus(_ what: String, _ name: String, _ args: [String: JSONValue]) async -> JSONValue? {
        switch await follow(name, args, progress: { _, part, message in show("\(what) \(Int(part * 100))%  \(message)") }) {
        case .success(let r): return r
        case .failure(let e):
            // Stopping it was the person's own doing.
            if e.message == "stopped" { show("\(what) stopped"); return nil }
            var line = plain(name, e.message, code: e.code, .object(args))
            let start = "Couldn’t \(PlainWords.doing(name) ?? "do that")"
            if !line.text.hasPrefix("Couldn’t") { line.text = "\(start). \(line.text)" }
            say(line, e.message)
            NSSound.beep()
            return nil
        }
    }

    /// File › Make Previews.
    func makePreviews() async {
        guard let r = await followInStatus("Previews", "footage.makePreviews", [:]) else { return }
        let bad = r["withoutPreview"]?.objectValue ?? [:], made = Int(r["made"]?.doubleValue ?? 0)
        if bad.isEmpty { return show(made == 0 ? "Every file has a preview" : "Made previews for \(made) file\(made == 1 ? "" : "s")") }
        show("Couldn’t make previews for \(bad.count) file\(bad.count == 1 ? "" : "s")",
             details: bad.sorted { $0.key < $1.key }.map { "\(($0.key as NSString).lastPathComponent): \($0.value.stringValue ?? "")" }.joined(separator: "\n"))
    }

    /// File › Copy Used Footage: says what would be copied, then does it.
    func copyFootage(to folder: URL, in session: EditorSession) async {
        guard let plan = await callTool("footage.copy", in: session, .object(["folder": .string(folder.path), "dryRun": .bool(true)])) else { return }
        let files = plan["files"]?.arrayValue ?? [], away = plan["notHere"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let a = NSAlert()
        if files.isEmpty {
            a.messageText = away.isEmpty ? "The footage the film uses is on that disk already" : "Nothing to copy"
            a.informativeText = away.isEmpty ? "" : "Not connected: " + away.joined(separator: ", ") + "."
            _ = await Sheets.run(a, on: window, about: self)
            return
        }
        a.messageText = "Copy \(files.count) file\(files.count == 1 ? "" : "s"), \(CardView.size(plan["megabytes"]?.doubleValue ?? 0))?"
        a.informativeText = "Only what the film uses, whole files. Every copy is compared with its original, and the project then uses the copies." + (away.isEmpty ? "" : "\n\nNot connected, so not copied: " + away.joined(separator: ", ") + ".")
        a.addButton(withTitle: "Copy")
        a.addButton(withTitle: "Cancel")
        guard await Sheets.run(a, on: window, about: self) == .alertFirstButtonReturn, let r = await holding(session, {
            await followInStatus("Copying", "footage.copy", ["folder": .string(folder.path)])
        }) else { return }
        show("Copied \(Int(r["copied"]?.doubleValue ?? 0)) files to \(folder.lastPathComponent)")
    }

    /// File › Find Missing Files.
    func findFootage(in folder: URL?, for session: EditorSession) async {
        guard let r = await callTool("footage.find", in: session, .object(folder.map { ["folders": .array([.string($0.path)])] } ?? [:])) else { return }
        let found = r["found"]?.arrayValue?.count ?? 0, left = r["stillMissing"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        show(left.isEmpty ? found == 0 ? "No file is missing" : "Found \(found) file\(found == 1 ? "" : "s")" : "Found \(found), still missing: " + left.joined(separator: ", "))
    }
}
