import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testFootageFocus(_ file: EntityID, _ check: (String, Bool, String) -> Void) async {
        guard let window else { return }
        let grid = footagePlace.card.browser.grid
        func ask() async {
            let agent = EditContext(author: Author(kind: .agent, id: "self-test"))
            _ = try? await EditContext.$current.withValue(agent) {
                try await self.call("ui.place", ["place": .string("footage")])
            }
        }
        go(to: .edit, tab: "Media")
        mediaPanel.select([])
        await ask()
        check("Footage leaves the keyboard alone without a selection", here == .footage && window.firstResponder !== grid, "")
        mediaPanel.select([file])
        go(to: .edit, tab: "Media")
        _ = await front(window)
        let field = mediaPanel.browser.search
        field.selectText(nil)
        await ask()
        check("an agent opening Footage leaves the search field in use", here == .edit && field.currentEditor() != nil, here.rawValue)
        if let app = NSApp.delegate as? AppDelegate {
            app.showSettings(nil)
            let settings = app.settingsWindow?.window
            let away = await front(settings)
            let editing = field.currentEditor() != nil
            await ask()
            check("an agent can open Footage when Settings has the keyboard", away && editing && here == .footage, here.rawValue)
            settings?.close()
            _ = await front(window)
        }
        window.makeFirstResponder(nil)
        go(to: .edit)
        topRow.search.performClick(nil)
        let open = await until { self.palette?.ready == true }
        await ask()
        check("an agent opening Footage leaves the palette in use", open && palette != nil && here == .edit, here.rawValue)
        palette?.dismiss()
        go(to: .edit)
        let sheet = NSPanel()
        window.beginSheet(sheet, completionHandler: nil)
        await ask()
        check("an agent opening Footage leaves a sheet in place", window.attachedSheet === sheet && here == .edit, here.rawValue)
        window.endSheet(sheet)
        _ = await until { window.attachedSheet == nil }
        await testFootageScroll(file, check)
        go(to: .plan, tab: "Board")
    }

    private func testFootageScroll(_ file: EntityID, _ check: (String, Bool, String) -> Void) async {
        guard let before = project, let source = try? before.asset(file), let window else { return }
        let frame = window.frame, browser = footagePlace.card.browser, grid = browser.grid
        defer {
            browser.showAll()
            mediaPanel.select([file])
            window.setFrame(frame, display: true)
        }
        resize(width: 1000, height: 700)
        let files = (1...40).map { i in
            var copy = source
            copy.id = .random("media")
            copy.name = "Scroll test \(i)"
            return copy
        }
        guard await perform([AddMedia(assets: files)], in: openSession) else { return check("a long list of footage", false, "") }
        go(to: .footage)
        browser.search.stringValue = "Scroll test"
        browser.changed()
        window.contentView?.layoutSubtreeIfNeeded()
        if let first = grid.items.first {
            mediaPanel.select([first.id])
            grid.scroll(NSPoint(x: 0, y: grid.frame.height))
            let top = grid.visibleRect.minY
            go(to: .edit)
            go(to: .footage)
            check("a visit to Edit keeps the end of the list in view with the first file selected",
                  grid.items.count == 40 && top > 0 && grid.visibleRect.minY == top && grid.picked == [first.id],
                  "\(top) to \(grid.visibleRect.minY)")
            let named = footagePlace.card.note.stringValue.contains(first.name)
            comeForward()
            press(36, "\r", [])
            let added = await until { self.here == .edit && self.project?.tracks != before.tracks }
            let clip = timeline.selection.first.flatMap { self.clip(project, $0) }
            check("Return adds the file named in the footer even when scrolled out of view", named && added && clip?.asset == first.id, here.rawValue)
            if project?.tracks != before.tracks { _ = try? await call("history.undo", [:]) }
        } else { check("the long list is visible", false, "") }
        _ = try? await call("history.undo", [:])
        _ = await until { self.project == before }
    }
}
