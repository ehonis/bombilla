import AppKit
import EditorKit
import MediaEngine

/// Closing the project and quitting ask the same questions first: code that
/// is not saved, and work that would stop.
extension MainWindowController {
    /// ⌘W on the editor closes the project and leaves the window with
    /// Welcome; on Welcome it closes the window.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard project != nil else { return true }
        leaveProject()
        return false
    }

    /// Closes the open project, after asking about what is still going on.
    func leaveProject() {
        Task {
            guard let leaving = await runtime.editor.session, await mayLeave(), await runtime.editor.session === leaving else { return }
            await runTool("project.close", .object([:]))
        }
    }

    /// Finder, menu commands and palette recents all reach runTool. A new
    /// film can also replace a package before calling the creation tool.
    func maySwitchFilms() async -> Bool {
        let leaving = await runtime.editor.session
        for w in codeWindows.values {
            if let window = w.window, window.attachedSheet != nil {
                window.makeKeyAndOrderFront(nil)
                return false
            }
            guard await w.mayGo() else { return false }
        }
        return await runtime.editor.session === leaving
    }

    /// True when the project may go. Work that would be cut off has ended by
    /// then and taken its half-made files with it.
    func mayLeave(quitting: Bool = false) async -> Bool {
        guard await maySwitchFilms() else { return false }
        if let app = NSApp.delegate as? AppDelegate, let model = app.posting, !model.leave() {
            app.showPost(nil)
            guard quitting, window?.attachedSheet == nil else { return false }
            let info = (model.trouble.map { $0 + ".\n\n" } ?? "").replacingOccurrences(of: "..", with: ".")
            guard await Sheets.sure("Your draft is not saved", info + "Quit now and what you wrote since it was last saved is lost.", "Quit", on: window) else { return false }
        }
        let doing = ["export": "An export is still running", "footage.import": "Footage is still being imported", "footage.copy": "Footage is still being copied"]
        let running = await runtime.jobs.list().filter { $0.state == .running && doing[$0.kind] != nil }
        let posting = await (NSApp.delegate as? AppDelegate)?.posting?.poster.isUploading == true
        guard !running.isEmpty || posting else { return true }

        let a = NSAlert(), what = quitting ? "Quit" : "Close"
        a.messageText = running.first.flatMap { doing[$0.kind] } ?? "A post is still on its way"
        var info: [String] = []
        if !running.isEmpty { info.append("\(what) now and it stops. Nothing half-made is left behind.") }
        if posting {
            let post = running.isEmpty ? "it" : "a post that is on its way"
            info.append(quitting ? "Quit now and \(post) stops. You can go on with it from File › Post." : "\(post.capitalizedFirst) goes on while Bombilla is open.")
        }
        a.informativeText = info.joined(separator: "\n")
        let keep = a.addButton(withTitle: quitting ? "Keep Bombilla Open" : "Keep the Project Open")
        a.addButton(withTitle: running.isEmpty ? what : "Stop and \(what)")
        // A sheet that is already up would keep this one waiting.
        guard quitting || window?.attachedSheet == nil else { return false }
        let answer = quitting && window?.attachedSheet != nil ? a.runModal() : await Sheets.run(a, on: window, about: self, keep: keep)
        guard answer == .alertSecondButtonReturn else { return false }
        for job in running { try? await runtime.jobs.cancel(job.id) }
        for _ in 0..<100 {
            guard await runtime.jobs.list().contains(where: { j in j.state == .running && running.contains { $0.id == j.id } }) else { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}
