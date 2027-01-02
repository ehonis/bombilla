import AppKit
import EditorCore
import EditorKit

/// The boxes that check a card's files for import, worked with the mouse and the keys.
extension MainWindowController {
    /// Two files that can be imported are listed, and checked.
    func testTickBoxes(_ check: (String, Bool, String) -> Void) async {
        let card = footagePlace.card, grid = card.browser.grid, before = card.ticked, old = grid.picked
        let boxes = grid.tiles.sorted { $0.key < $1.key }.map(\.value).filter { !$0.tick.isHidden }
        guard await front(window), boxes.count >= 2, case let (a, b) = (boxes[0], boxes[1]) else { return check("two boxes on a card", false, "\(grid.tiles.count) tiles") }
        func path(_ t: FootageTile) -> String { t.item.asset.path }
        /// How much of a box as it is drawn is blue and how much amber, and how light it is.
        func look(_ v: NSView) -> (blue: Int, amber: Int, light: Double) {
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return (-1, -1, -1) }
            v.cacheDisplay(in: v.bounds, to: rep)
            var n = (blue: 0, amber: 0, light: 0.0)
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { continue }
                if c.blueComponent > c.redComponent + 0.2 { n.blue += 1 } else if c.redComponent > c.blueComponent + 0.25 { n.amber += 1 }
                n.light += c.greenComponent
            } }
            return n
        }
        // Without the files selected a click is about one file.
        grid.picked = []
        window?.makeFirstResponder(grid)
        await Hands.click(b.tick)
        let one = await until { card.ticked == before.subtracting([path(b)]) }
        check("a click on a file's box unchecks that file and selects nothing", one && grid.picked.isEmpty && window?.firstResponder === grid, "\(card.ticked.count) of \(before.count), selected \(grid.picked.count)")
        let on = look(a.tick), off = look(b.tick)
        check("a checked box is amber and an empty one is not, without the system's blue in the front window",
              window?.isKeyWindow == true && on.blue == 0 && off.blue == 0 && on.amber > 50 && off.amber == 0 && off.light > 0, "checked \(on), empty \(off)")
        // VoiceOver finds the cell of a button among what its tile holds, and asks that.
        let said = [a, b].map { t in (t.tick.cell?.accessibilityRole(), t.tick.cell?.accessibilityLabel(), (t.tick.cell?.accessibilityValue() as? NSNumber)?.intValue) }
        let found = [a, b].allSatisfy { t in t.accessibilityChildren()?.contains { $0 as AnyObject === t.tick.cell || $0 as AnyObject === t.tick } == true }
        check("VoiceOver hears a checkbox, which file it imports and its state",
              found && said.allSatisfy { $0.0 == .checkBox } && said.map(\.1) == ["Import " + a.item.name, "Import " + b.item.name] && said.map(\.2) == [1, 0], "in its tile \(found), \(said)")
        b.tick.hovered = true
        let under = look(b.tick)
        b.tick.isHighlighted = true
        let down = look(b.tick)
        (b.tick.hovered, b.tick.isHighlighted) = (false, false)
        check("an empty box gets lighter under the pointer, and again when it is pressed", under.light > off.light + 1 && down.light > under.light + 1, "\(off.light), \(under.light), \(down.light)")

        // The keys on the box itself.
        window?.makeFirstResponder(b.tick)
        let ring = look(b.tick)
        check("the box with the keyboard has the amber ring", ring.amber > 50, "\(ring)")
        await Hands.press("space")
        check("Space checks the box that has the keyboard, and only that one", await until { card.ticked == before } && grid.picked.isEmpty, "\(card.ticked.count) of \(before.count)")

        // Several selected files go together.
        grid.picked = Set([a, b].map(\.item.id))
        await Hands.click(a.tick)
        let none = await until { card.ticked.isEmpty }, kept = grid.picked.count == 2
        await Hands.click(b.tick)
        check("a click on the box of one of several selected files checks them all", await until { card.ticked == before } && none && kept && grid.picked.count == 2, "\(card.ticked.count) of \(before.count), selected \(grid.picked.count)")
        // While files come in: nothing is checked, and the tile behind the box hears nothing of it either.
        // The card is busy for it, as in an import: a change of the project on its way would free the boxes otherwise.
        (card.busy, grid.canTick) = (true, false)
        await Hands.click(a.tick)
        let two = grid.picked.count
        card.projectChanged()
        grid.picked = []
        await Hands.click(a.tick)
        let fresh = grid.picked.count
        await Hands.click(a.tick, count: 2)
        let opened = card.viewer.isOpen
        if opened { card.viewer.close() }
        let held = card.ticked == before && a.tick.state == .on && !a.tick.isEnabled
        (card.busy, grid.canTick) = (false, true)
        check("the boxes hold still while files are imported", held && a.tick.isEnabled && two == 2 && fresh == 0 && !opened,
              "checks kept \(held), \(two) of 2 still selected, \(fresh) selected by a click, opened by a double-click \(opened)")
        grid.picked = old
        window?.makeFirstResponder(grid)
    }

    #if DEBUG
    /// The boxes on a folder with a film twice, alone (`ui.handTest`).
    func testTickBoxes(with film: URL, _ check: (String, Bool, String) -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-boxes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["One.mov", "Two.mov"] { try FileManager.default.copyItem(at: film, to: folder.appendingPathComponent(name)) }
        go(to: .footage)
        let card = footagePlace.card
        card.open(.init(title: "Folder", path: folder.path, symbol: "folder"))
        _ = await until(10) { card.rows.count >= 2 && !card.ticked.isEmpty }
        await testTickBoxes(check)
    }

    /// Each state of the box side by side on the files of a folder, for pictures (`ui.stage`).
    func stageTicks(size: CGFloat, held: Bool) {
        let card = footagePlace.card, grid = card.browser.grid
        grid.size = size
        grid.fit()
        let tiles = grid.tiles.sorted { $0.key < $1.key }.map(\.value)
        guard tiles.count >= 5 else { return }
        for t in tiles { (t.tick.hovered, t.tick.isHighlighted) = (false, false) }
        card.tickAll()
        for i in [1, 2, 3] { card.tick(only: tiles[i].item, false) }
        // Checked; empty; empty and selected; empty under the pointer; checked with the keyboard.
        grid.picked = [tiles[2].item.id]
        tiles[3].tick.hovered = true
        window?.makeFirstResponder(tiles[4].tick)
        grid.canTick = !held
    }
    #endif
}
