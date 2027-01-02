import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    private func footageEvent(_ view: NSView, _ type: NSEvent.EventType, _ at: NSPoint, shift: Bool = false) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(at, to: nil), modifierFlags: shift ? .shift : [],
                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window!.windowNumber,
                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func testCheckedFiles(_ check: (String, Bool, String) -> Void) async {
        let card = footagePlace.card, grid = card.browser.grid
        window?.contentView?.layoutSubtreeIfNeeded()
        let before = card.ticked
        guard let first = grid.tiles[0], let last = grid.tiles[2] else { return check("three card files for Space", false, "") }
        for tile in [first, last] {
            let point = NSPoint(x: tile.picture.midX, y: tile.picture.midY)
            tile.mouseDown(with: footageEvent(tile, .leftMouseDown, point, shift: tile === last))
            tile.mouseUp(with: footageEvent(tile, .leftMouseUp, point, shift: tile === last))
        }
        check("highlighting files leaves the checked count alone", grid.picked.count == 3 && card.ticked == before && card.note.stringValue.hasPrefix("2 checked for import"), card.note.stringValue)
        press(49, " ", [])
        let cleared = await until { card.ticked.isEmpty }
        press(49, " ", [])
        let restored = await until { card.ticked == before }
        check("Space toggles the highlighted group and skips unreadable files", cleared && restored, "\(card.ticked)")
        await testTickBoxes(check)
    }

    func testMarkedFile(_ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, grid = card.browser.grid
        card.browser.filters.selectedSegment = 1
        card.browser.changed()
        defer { card.browser.showAll() }
        window?.contentView?.layoutSubtreeIfNeeded()
        let videos = grid.tiles.values.filter { $0.item.canMark && $0.item.local != nil && $0.item.length > 5 }
        guard let first = videos.first, let next = videos.dropFirst().first, let before = project else {
            return check("two files to mark", false, "")
        }
        let initial = revision
        let a = first.item.id, id = next.item.id
        mediaPanel.select([a, id])
        let box = next.picture
        next.mouseMoved(with: footageEvent(next, .mouseMoved, NSPoint(x: box.midX, y: box.midY)))
        press(34, "i", [])
        let group = await until { self.window?.firstResponder === grid && next.item.asset.marks != nil }
        check("marking a selected file keeps the group", group && grid.picked == [a, id], "\(grid.picked)")
        go(to: .edit, tab: "Media")
        mediaPanel.select([a])
        go(to: .footage)
        window?.makeFirstResponder(nil)
        guard let next = grid.tiles.values.first(where: { $0.item.id == id }) else { return check("the second file is visible", false, "") }
        func skim(_ seconds: Double) {
            let box = next.picture
            next.mouseMoved(with: footageEvent(next, .mouseMoved, NSPoint(x: box.minX + box.width * seconds / next.item.length, y: box.midY)))
        }
        skim(2)
        press(34, "i", [])
        check("a mark after visiting Edit selects the skimmed tile and focuses the grid",
              await until { grid.picked == [id] && self.window?.firstResponder === grid }, "\(grid.picked)")
        skim(5)
        press(31, "o", [])
        let named = await until { card.note.stringValue.contains("Return adds \(next.item.name) · 3 s") }
        check("Footage names the marked file and range", named, card.note.stringValue)
        go(to: .edit)
        go(to: .footage)
        comeForward()
        check("the selected file regains the keyboard after Edit", window?.firstResponder === grid, "")
        press(36, "\r", [])
        let added = await until { self.here == .edit }
        let result = timeline.selection.first.flatMap { clip(project, $0) }
        check("Return adds the file marked under the pointer", added && result?.asset == id && result?.sourceStart == Time(seconds: 2) && result?.sourceEnd == Time(seconds: 5), "\(String(describing: result))")
        for _ in initial..<revision { _ = try await call("history.undo", [:]) }
        _ = await until { self.project == before }
        go(to: .footage)
    }
}
