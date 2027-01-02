import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testCoveredMenu(_ cover: String, _ check: (String, Bool, String) -> Void) async {
        let name = "The menu bar cannot change the film behind " + cover
        guard let app = NSApp.delegate as? AppDelegate,
              let item = app.entries.first(where: { ($0.representedObject as? AppDelegate.Entry)?.tool == "marker.add" }),
              let action = item.action else { return check(name, false, "Missing marker command") }
        let prior = revision, disabled = !app.enabled(item)
        let sent = NSApp.sendAction(action, to: item.target, from: item)
        try? await Task.sleep(for: .milliseconds(100))
        check(name, disabled && sent && revision == prior, "disabled \(disabled), sent \(sent)")
    }

    func testPalette(_ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit)
        _ = await front(window)
        let saved = clipboard
        defer { clipboard = saved }
        timeline.select([])
        let before = timeline.pixelsPerSecond, history = paletteHistory
        defer {
            palette?.dismiss()
            paletteHistory = history
            timeline.pixelsPerSecond = before
        }
        func find(_ word: String) async -> Bool {
            // Another app can take the keyboard between searches.
            comeForward()
            press(40, "k", .command)
            for c in word { press(c == " " ? 49 : 0, String(c), []) }
            return await until { self.palette?.field.stringValue == word && self.palette?.ready == true }
        }
        await testButtonKeys(topRow.search, "Search in Edit", check)
        await testPaletteHandover(check)
        try await testPaletteHistory(check)
        timeline.select([])
        var keys = runtime.keymap.current
        let excluded = ["Post.send", "post_send", "UI_key", "ui.perfTest", "ui.dragTest", "ui.footageTest"]
        for (i, tool) in excluded.enumerated() { keys.bindings.append(.init("ctrl+alt+\(i)", tool)) }
        let commands = paletteChoices(keymap: keys).filter {
            !$0.group.hasPrefix("Clip · ") && $0.group != "Marker" && $0.group != "Recent film"
        }
        let names = commands.map { $0.title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…")) }
        check("each palette command appears once", Set(names).count == names.count, "")
        let twins = ["muted", "soloed"].map { JSONValue.object(["what": .string($0)]) }
        var pair = runtime.keymap.current
        for (i, args) in twins.enumerated() { pair.bindings.append(.init("ctrl+alt+\(i)", "clip.setAudio", args)) }
        let rows = paletteChoices(keymap: pair).filter { $0.title.hasPrefix("clip.setAudio") }
        check("two keys for one tool with other arguments are two commands", rows.map(\.title) == ["clip.setAudio what muted", "clip.setAudio what soloed"] && Set(rows.map(\.key)).count == 2, rows.map(\.title).joined(separator: ", "))
        check("no post, test or key forwarding in the palette", commands.allSatisfy { !excluded.contains($0.title) }, "")
        if let app = NSApp.delegate as? AppDelegate {
            let missing = app.menuItems.compactMap { item -> String? in
                guard !item.isHidden, item.submenu == nil, !item.isSeparatorItem, let action = item.action,
                      action != #selector(AppDelegate.showPalette(_:)) else { return nil }
                let title = item.title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…"))
                return names.contains(title) ? nil : title
            }
            check("the palette lists every menu command", missing.isEmpty && !names.isEmpty, missing.joined(separator: ", "))
        }
        check("the palette shows single-key menu hints", commands.contains { $0.title == "Play Forward" && $0.key == "L" }, "")
        topRow.search.performClick(nil)
        check("Search opens the palette from the window", await until { self.palette?.ready == true }, "")
        await testCoveredMenu("the palette", check)
        palette?.dismiss()
        let buttons = stage.allSubviews.compactMap { $0 as? SoftButton }.filter { $0 !== stage.loop }
        for button in buttons {
            let action = button.action
            button.action = nil
            button.performClick(nil)
            button.action = action
        }
        check("Search and the transport release after a click", topRow.search.color != Theme.you && buttons.count == 5
              && buttons.allSatisfy { $0.color != Theme.you }, "\(buttons.count) buttons")
        let all = await find("select all")
        press(36, "\r", [])
        let count = project?.tracks.flatMap(\.clips).count ?? 0
        let selected = await until { self.palette == nil && self.timeline.selection.count == count }
        check("Select All picks the clips from the palette", all && count > 0 && selected, "")
        clipboard = nil
        let stale = paletteChoices().first { $0.tool == "clip.remove" && $0.why == nil }
        let picked = timeline.selection, priorMessage = message?.1
        timeline.select([])
        stale?.run()
        check("A palette delete that lost its selection stays quiet", stale != nil && message?.1 == priorMessage, message?.0 ?? "")
        timeline.select(Array(picked))
        let copy = await find("copy")
        let prior = await revisionNow()
        press(2, "d", .command)
        press(6, "z", .command)
        press(36, "\r", [])
        let copied = await until { self.palette == nil && self.copiedClips.count == count }
        check("the palette runs Copy on the selected clips", copy && copied && count > 0, "copied \(copiedClips.count)")
        let unchanged = await revisionNow() == prior
        check("⌘D and ⌘Z behind the palette leave the film alone", selected && copied && unchanged, "")
        timeline.select([])
        _ = try await call("marker.add", ["time": .number(1), "name": .string("Palette marker")])
        let added = await until { self.project?.markers.contains { $0.name == "Palette marker" } == true && self.canUndo }
        let undo = await find("undo")
        let named = palette?.matches.first?.title == undoMenuTitle && palette?.matches.first?.why == nil
        press(36, "\r", [])
        let gone = await until { self.palette == nil && self.project?.markers.contains { $0.name == "Palette marker" } == false }
        check("the palette runs the named Undo on the film", added && undo && named && gone, "")
        let found = await find("zoom in")
        check("⌘K finds a menu command with its key", found && palette?.matches.first?.key == "⌘=", palette?.field.stringValue ?? "closed")
        press(36, "\r", [])
        check("Return runs the command", await until { self.palette == nil && self.timeline.pixelsPerSecond > before }, "")
        let rev = revision
        let refused = await find("duplicate")
        press(36, "\r", [])
        try await Task.sleep(for: .milliseconds(100))
        check("a refused command stays open with a reason", refused && palette?.matches.first?.why != nil && revision == rev, "")
        let row = palette?.allSubviews.compactMap { $0 as? PaletteRow }.first { !$0.isHidden }
        if let row { await Hands.click(row) }
        check("clicking a refused command keeps the query focused", row != nil && palette?.field.currentEditor() != nil
              && palette?.field.currentEditor() === window?.firstResponder, "")
        press(53, "\u{1b}", [])
        check("Escape closes the palette", await until { self.palette == nil }, "")
        let typed = await find("jkl")
        check("J K L stay text while typing", typed && !runtime.player.isPlaying, "")
        let editor = palette?.field.currentEditor() as? NSTextView
        press(0, "a", .control)
        let start = await until { editor?.selectedRange() == NSRange(location: 0, length: 0) }
        press(14, "e", .control)
        let end = await until { editor?.selectedRange() == NSRange(location: 3, length: 0) }
        check("Control-A and Control-E move through the palette query", start && end, "")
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
        await testWelcomePlaces(check)
        _ = await front(window)
        welcome.show([])
        await testButtonKeys(welcome.new, "New film", check)
        let original = here
        go(to: .footage)
        window?.makeFirstResponder(topRow.search)
        let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                                   context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        if !pressed("tab", tab) { window?.selectNextKeyView(nil) }
        check("Tab immediately after changing places on Welcome skips hidden views",
              (window?.firstResponder as? NSView)?.isHiddenOrHasHiddenAncestor == false && window?.firstResponder !== topRow.search, "")
        go(to: original)
        await testWelcomeRing(nil, check)
        let commands = paletteChoices()
        window?.makeFirstResponder(welcome.new)
        press(48, "\t", [])
        check("Tab reaches the other starts", await until { self.window?.firstResponder === self.welcome.plan }, "")
        _ = await front(window)
        window?.makeFirstResponder(welcome.open)
        press(48, "\t", [])
        func outsideWelcome() -> Bool {
            guard let view = self.window?.firstResponder as? NSView else { return false }
            return !view.isDescendant(of: self.welcome)
        }
        check("Tab leaves the last Welcome button for the window", await until { outsideWelcome() }, String(describing: window?.firstResponder))
        window?.makeFirstResponder(nil)
        check("Accounts works without a project", commands.contains { $0.title == "Accounts…" && $0.why == nil }, "")
        for name in ["Agent Notes", "Save Frame…"] {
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
        check("Replace refuses an open film", project?.id == id && toast.text.contains("is open. Close it first"), toast.text)
        try await testShareTab(url, check)
        try await runtime.editor.closeProject()
        _ = await until { self.project == nil }
        _ = await until { !self.welcome.isHidden }
        welcome.show([url.path])
        if let film = welcome.subviews.compactMap({ $0 as? WelcomeFilm }).first {
            await testButtonKeys(film, "a recent film", check)
            await testWelcomeRing(film, check)
        } else { check("a recent film for Tab", false, "") }
        window?.makeFirstResponder(welcome.new)
        press(48, "\t", .shift)
        check("Shift-Tab reaches a recent film", await until { self.window?.firstResponder is WelcomeFilm }, "")
        press(48, "\t", .shift)
        check("Shift-Tab leaves the first recent film for the window", await until { outsideWelcome() }, String(describing: window?.firstResponder))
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
        check("Replace respects another editor's lock", project == nil && toast.text.contains("is open. Close it first"), toast.text)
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
        try await testOtherFilm(url, check)
        try await runtime.editor.closeProject()
        await testFilmDrop(url, check)
        try await runtime.editor.closeProject()
        _ = await until { self.project == nil }
    }
}
