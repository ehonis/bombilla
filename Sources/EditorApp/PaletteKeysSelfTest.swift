import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testPaletteHandover(_ check: (String, Bool, String) -> Void) async {
        guard let window else { return }
        for key in ["return", "space"] {
            window.makeFirstResponder(topRow.search)
            await Hands.press(key, repeats: 3)
            check("Holding \(key) on Search leaves the palette open and empty", palette?.field.stringValue == "" && !runtime.player.isPlaying, "")
            palette?.dismiss()
        }
        runtime.player.pause()
        let request = runtime.player.playRequest
        let b = topRow.search, old = b.target, action = b.action
        let counter = PopupTarget { window.makeFirstResponder(self.timeline) }
        b.target = counter
        b.action = #selector(PopupTarget.changed)
        window.makeFirstResponder(b)
        await Hands.press("space", letGo: false)
        let moved = await until { window.firstResponder === self.timeline }
        await Hands.press("space", repeats: 1, began: true)
        await pause(0.3)
        check("Space held through a button handing on focus does not play", moved && runtime.player.playRequest == request && !runtime.player.isPlaying, "requests \(runtime.player.playRequest - request)")
        runtime.player.pause()
        b.target = old
        b.action = action
        withExtendedLifetime(counter) {}

        togglePalette()
        guard let palette else { return check("A palette to refresh", false, "") }
        defer { palette.dismiss() }
        var ran = ""
        let pressed = Palette.Choice("One", "Test") { ran = "one" }
        let replacement = Palette.Choice("Two", "Test") { ran = "two" }
        let gone = Palette.Choice("Two edits", "Test", tool: "history.undo") { ran = "old" }
        palette.field.stringValue = "two"
        palette.show([replacement, gone])
        _ = palette.control(palette.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        palette.refreshHistory()
        _ = palette.control(palette.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        check("Return waits for a fresh choice after a palette result disappears", ran.isEmpty && palette.matches.count == 1 && palette.selected == -1, "")
        palette.field.stringValue = ""
        palette.show([pressed, replacement])
        window.contentView?.layoutSubtreeIfNeeded()
        guard let row = palette.allSubviews.compactMap({ $0 as? PaletteRow }).first(where: { $0.tag == 0 }) else { return check("A row to hold", false, "") }
        var during = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            during = row.isHighlighted
            palette.show([replacement, pressed])
        }
        await Hands.click(row, held: .milliseconds(220))
        _ = await until { !ran.isEmpty }
        check("A pressed palette row follows its command through a refresh", during && ran == "one", ran)
    }

    func testButtonKeys(_ button: NSButton, _ name: String, _ check: (String, Bool, String) -> Void) async {
        let target = button.target, action = button.action, state = button.state
        defer {
            button.target = target
            button.action = action
            button.state = state
            window?.makeFirstResponder(nil)
        }
        var clicks = 0
        let counter = PopupTarget { clicks += 1 }
        button.target = counter
        button.action = #selector(PopupTarget.changed)
        for key in ["return", "space"] {
            clicks = 0
            window?.makeFirstResponder(button)
            await Hands.press(key, repeats: 4)
            let held = clicks
            await Hands.press(key)
            check("held \(key) presses \(name) once and a fresh press works", held == 1 && clicks == 2, "held \(held), total \(clicks)")
        }
        withExtendedLifetime(counter) {}
    }

    func testWelcomeRing(_ film: WelcomeFilm?, _ check: (String, Bool, String) -> Void) async {
        guard let window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let buttons: [NSView] = [rail, topRow.search] + [film].compactMap { $0 } + [welcome.new, welcome.plan, welcome.footage, welcome.open]
        // macOS may add more stops, for instance the project button.
        var stops = Set(buttons)
        var seen: Set<NSView> = [rail]
        var view = rail.nextValidKeyView
        while let v = view, seen.insert(v).inserted {
            if !v.isHiddenOrHasHiddenAncestor { stops.insert(v) }
            view = v.nextValidKeyView
        }
        func walk(_ backwards: Bool) async -> [NSView] {
            window.makeFirstResponder(rail)
            var order: [NSView] = []
            for _ in 0..<stops.count {
                guard let start = window.firstResponder as? NSView else { break }
                order.append(start)
                press(48, "\t", backwards ? .shift : [])
                if !(await until(1, { window.firstResponder !== start })) { break }
            }
            return window.firstResponder === rail ? order : []
        }
        let forward = await walk(false), backward = await walk(true)
        let once = Set(forward) == stops && forward.count == stops.count && forward.filter { buttons.contains($0) } == buttons
        let reverse = backward == [rail] + forward.dropFirst().reversed()
        check("Tab and Shift-Tab visit every stop once \(film == nil ? "without" : "with") a recent film", once && reverse,
              "expected \(stops.count), forward \(forward.count), backward \(backward.count), reversed \(reverse)")
        window.makeFirstResponder(nil)
    }

    func testPaletteHistory(_ check: (String, Bool, String) -> Void) async throws {
        guard let clip = project?.tracks.first?.clips.first else { return check("a clip for palette Undo", false, "") }
        timeline.select([clip.id])
        go(to: .color, tab: "Grade")
        func exposure() -> ScrubNumberField? {
            let slider = inspector.allSubviews.compactMap { $0 as? CommitSlider }.first { $0.identifier?.rawValue == "exposure" }
            return slider?.superview?.allSubviews.compactMap { $0 as? ScrubNumberField }.first
        }
        func undo(_ what: String, from revision: Int) async -> Bool {
            press(40, "k", .command)
            for c in "undo" { press(0, String(c), []) }
            let ready = await until {
                guard let row = self.palette?.matches.first else { return false }
                return self.revision == revision + 1 && row.title == self.undoMenuTitle && row.title.contains(what) && row.why == nil
            }
            press(36, "\r", [])
            let ran = await until { self.palette == nil && self.revision == revision + 2 }
            if !ran {
                palette?.dismiss()
                if await revisionNow() == revision + 1 { _ = try? await call("history.undo", [:]) }
            }
            return ready && ran
        }

        _ = await until { exposure() != nil }
        guard let field = exposure() else { return check("Exposure for palette Undo", false, "") }
        let before = await revisionNow()
        await typeNumber("15", in: field)
        let color = await undo("adjust color", from: before)
        check("⌘K immediately after Exposure names and undoes the typed change once", color && project?.looks.isEmpty == true, redoMenuTitle)

        go(to: .edit)
        window?.makeFirstResponder(timeline)
        let prior = await revisionNow(), marks = project?.markers
        press(46, "m", [])
        let marker = await undo("add marker", from: prior)
        check("M followed immediately by ⌘K names and undoes one marker", marker && project?.markers == marks, redoMenuTitle)

        timeline.select([clip.id])
        press(40, "k", .command)
        // "Undo add clip" matches the group Edit. The agent's "add marker"
        // matches in the title, so it moves ahead of Delete in the results.
        press(14, "e", [])
        _ = await until { self.palette?.field.stringValue == "e" }
        guard let palette, let editor = palette.field.currentEditor() as? NSTextView,
              let index = palette.matches.firstIndex(where: { $0.title == "Delete" }) else {
            return check("a query for agent edits", false, "")
        }
        defer { palette.dismiss() }
        // Leave room for the chosen command to move within the visible rows.
        for _ in 0..<(index + 2) { press(125, "\u{f701}", [.function, .numericPad]) }
        for _ in 0..<2 { press(126, "\u{f700}", [.function, .numericPad]) }
        let moved = await until { palette.selected == index && palette.first > 0 }
        let scroll = palette.first
        let selection = NSRange(location: 0, length: 1)
        editor.setSelectedRange(selection)
        func kept() -> Bool {
            palette.field.stringValue == "e" && editor.selectedRange() == selection && palette.field.currentEditor() === editor
                && palette.first == scroll && palette.matches.indices.contains(palette.selected)
                && palette.matches[palette.selected].title == "Delete"
                && palette.matches.contains { $0.title == "Copy" && $0.why == nil }
        }
        let agent = EditContext(author: Author(kind: .agent, name: "Visitor", id: "visitor"))
        try await EditContext.$current.withValue(agent) {
            _ = try await call("marker.add", ["time": .number(1), "name": .string("Visitor mark")])
            let updated = await until {
                palette.matches.contains { $0.title == self.undoMenuTitle && $0.title.contains("Visitor") && $0.why == nil }
                    && palette.matches.contains { $0.title == "Redo" && $0.why == "Nothing to redo" }
            }
            check("an agent edit updates palette Undo without moving the query or choice",
                  moved && updated && kept() && palette.selected != index, "Delete \(index) → \(palette.selected), \(undoMenuTitle)")
            _ = try await call("history.undo", [:])
            let undone = await until {
                palette.matches.contains { $0.title == self.redoMenuTitle && $0.title.contains("Visitor") && $0.why == nil }
                    && palette.matches.contains { $0.title == self.undoMenuTitle && ($0.why == nil) == self.canUndo }
            }
            check("an agent undo updates palette Redo without moving the query or choice",
                  undone && kept() && palette.selected == index, "Delete \(index) → \(palette.selected), \(redoMenuTitle)")
        }
    }
}
