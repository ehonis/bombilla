import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testPalette(_ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit)
        timeline.select([])
        let before = timeline.pixelsPerSecond, history = paletteHistory
        defer {
            palette?.dismiss()
            paletteHistory = history
            timeline.pixelsPerSecond = before
        }
        func find(_ word: String) async -> Bool {
            press(40, "k", .command)
            for c in word { press(c == " " ? 49 : 0, String(c), []) }
            return await until { self.palette?.field.stringValue == word && self.palette?.ready == true }
        }
        var keys = runtime.keymap.current
        let excluded = ["Post.send", "post_send", "UI_key", "ui.perfTest", "ui.dragTest", "ui.footageTest"]
        for (i, tool) in excluded.enumerated() { keys.bindings.append(.init("ctrl+alt+\(i)", tool)) }
        let commands = paletteChoices(undo: false, redo: false, keymap: keys).filter {
            !$0.group.hasPrefix("Clip · ") && $0.group != "Marker" && $0.group != "Recent film"
        }
        let names = commands.map { $0.title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…")) }
        check("each palette command appears once", Set(names).count == names.count, "")
        check("no post, test or key forwarding in the palette", commands.allSatisfy { !excluded.contains($0.title) }, "")
        topRow.search.performClick(nil)
        check("Search opens the palette from the window", await until { self.palette?.ready == true }, "")
        palette?.dismiss()
        let all = await find("select all")
        press(36, "\r", [])
        let count = project?.tracks.flatMap(\.clips).count ?? 0
        let selected = await until { self.palette == nil && self.timeline.selection.count == count }
        check("Select All picks the clips from the palette", all && count > 0 && selected, "")
        timeline.select([])
        let found = await find("zoom in")
        check("⌘K finds a menu command with its key", found && palette?.matches.first?.key == "⌘=", palette?.field.stringValue ?? "closed")
        press(36, "\r", [])
        check("Return runs the command", await until { self.palette == nil && self.timeline.pixelsPerSecond > before }, "")
        let rev = revision
        let refused = await find("duplicate")
        press(36, "\r", [])
        try await Task.sleep(for: .milliseconds(100))
        check("a refused command stays open with a reason", refused && palette?.matches.first?.why != nil && revision == rev, "")
        press(53, "\u{1b}", [])
        check("Escape closes the palette", await until { self.palette == nil }, "")
        let typed = await find("jkl")
        check("J K L stay text while typing", typed && !runtime.player.isPlaying, "")
        press(17, "t", .command)
        press(17, "t", .command, again: true)
        press(26, "7", [.command, .option])
        press(16, "y", .command)
        press(6, "z", .command)
        // Replacing the query tells us AppKit reached the end of the keys.
        press(0, "a", .command)
        press(7, "x", [])
        let edited = await until { self.palette?.field.stringValue == "x" }
        check("palette keeps shortcuts out of the film and edits the query", edited && revision == rev && here == .edit &&
              project?.tracks.flatMap(\.clips).count == count && !historyPopup.isShown, "revision \(rev) → \(revision), \(here)")
        if historyPopup.isShown { historyPopup.close() }
        press(40, "k", .command)
        check("Command-K closes the palette", await until { self.palette == nil }, "")
    }

    func testWelcome(_ path: String, _ check: (String, Bool, String) -> Void) async throws {
        guard await until(3, { !self.welcome.isHidden }) else { return check("Welcome without a project", false, "") }
        for place in [PlaceName.share, .footage, .edit] {
            go(to: place)
            check("Welcome in " + place.title, !welcome.isHidden && welcome.new.window === window, "")
        }
        let commands = paletteChoices(undo: false, redo: false)
        window?.makeFirstResponder(welcome.new)
        press(48, "\t", [])
        check("Tab reaches the other starts", await until { self.window?.firstResponder === self.welcome.plan }, "")
        window?.makeFirstResponder(nil)
        for name in ["Accounts…", "Agent Notes", "Save Frame…"] {
            check(name + " needs a project", commands.first { $0.title == name }?.why == "Open a project first", "")
        }
        let file = URL(fileURLWithPath: path)
        let drag = FakeDrag([file], in: window)
        check("Welcome takes a Finder drop", draggingEntered(drag) == .copy && welcome.receiving, "")
        draggingExited(drag)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-start-\(UUID().uuidString).bombilla")
        defer { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        await startFilm(at: url, preset: "reel", in: .edit, files: [file], card: nil)
        check("starting from footage puts it on Main", project?.tracks.first?.clips.count == 1 && welcome.isHidden && here == .edit, "clips \(project?.tracks.first?.clips.count ?? -1), visible \(!welcome.isHidden), place \(here), \(toast.text)")
        let id = project?.id
        await startFilm(at: url, preset: "reel", in: .edit, files: [], card: nil)
        check("Replace refuses an open film", project?.id == id && toast.text.contains("is open. Close it first."), toast.text)
        try await runtime.editor.closeProject()
        _ = await until { self.project == nil }
        _ = await until { !self.welcome.isHidden }
        welcome.show([url.path])
        window?.makeFirstResponder(welcome.new)
        press(48, "\t", .shift)
        check("Shift-Tab reaches a recent film", await until { self.window?.firstResponder is WelcomeFilm }, "")
        window?.makeFirstResponder(nil)
        let foreign = url.deletingLastPathComponent().appendingPathComponent("other-\(UUID().uuidString).bombilla")
        let content = Data("unrelated file".utf8)
        try content.write(to: foreign)
        defer { try? FileManager.default.removeItem(at: foreign) }
        await startFilm(at: foreign, preset: "reel", in: nil, files: [], card: nil)
        check("Replace leaves other files alone", (try? Data(contentsOf: foreign)) == content && toast.text.contains("another name"), toast.text)
        let broken = foreign.deletingPathExtension().appendingPathExtension("link.bombilla")
        let destination = broken.path + ".missing"
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: destination)
        defer { try? FileManager.default.removeItem(at: broken) }
        await startFilm(at: broken, preset: "reel", in: nil, files: [], card: nil)
        check("Replace explains a broken link and leaves it alone", toast.text.contains("other than a Bombilla project") &&
              (try? FileManager.default.destinationOfSymbolicLink(atPath: broken.path)) == destination, toast.text)
        let cover = WelcomeFilm(url.path)
        await cover.load()
        check("a compacted film shows a picture", cover.picture != nil, "")
        let other = try await EditorSession.open(at: url)
        await startFilm(at: url, preset: "reel", in: nil, files: [], card: nil)
        check("Replace respects another editor's lock", project == nil && toast.text.contains("is open. Close it first."), toast.text)
        try await other.close()
        let journal = url.appendingPathComponent("journal.jsonl")
        try Data("{".utf8).write(to: journal)
        await cover.load()
        check("even a partial journal hides the source picture", cover.picture == nil, "")
        try FileManager.default.moveItem(at: journal, to: url.appendingPathComponent("missing"))
        await cover.load()
        check("an unreadable journal hides the picture", cover.picture == nil, "")
        try Data().write(to: journal)
        // A copy made without hidden files has no lock yet.
        try FileManager.default.removeItem(at: url.appendingPathComponent(".lock"))
        await startFilm(at: url, preset: "reel", in: .edit, files: [], card: nil)
        check("Replace opens a new film even without a lock file", project != nil && project?.id != id && project?.tracks.first?.clips.isEmpty == true, toast.text)
        try await runtime.editor.closeProject()
        _ = await until { self.project == nil }
    }
}
