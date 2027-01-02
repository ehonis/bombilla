import AppKit
import EditorCore
import EditorKit

/// The self-test's part on lists and search fields without the system's blue, one
/// name for one thing, and what stands on a comment in the narrowest library.
extension MainWindowController {
    func testLooks(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        try await testQuietLists(app, check)
    }

    // MARK: lists and search fields

    private func testQuietLists(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        app.showSettings(keys: true)
        app.showShortcuts(nil)
        guard let s = app.settingsWindow, let shortcuts = app.shortcutsWindow else { return check("windows with lists of keys", false, "") }
        defer { s.window?.close(); shortcuts.window?.close() }
        let add = AddKeySheet(app: app, advanced: false)
        add.panel.orderFront(nil)
        defer { add.panel.close() }

        let fields: [(String, NSSearchField)] = [("Media", mediaPanel.browser.search), ("Footage", footagePlace.card.browser.search), ("Words", wordsPanel.search), ("Agent Notes", planPlace.notes.search),
                                                 ("Settings", s.filter), ("Keys", s.keyFilter), ("Keyboard Shortcuts", shortcuts.filter), ("Add", add.search)]
        /// The text stands between the magnifier and the clear button, in the middle of the field.
        func crooked(_ f: NSSearchField) -> Bool {
            guard let c = f.cell as? NSSearchFieldCell else { return true }
            // One in a place that was not opened yet has no size.
            let box = NSRect(x: 0, y: 0, width: 220, height: f.intrinsicContentSize.height), text = c.searchTextRect(forBounds: box)
            return abs(text.midY - box.midY) > 1.5 || text.minX < c.searchButtonRect(forBounds: box).maxX - 1 || text.maxX > c.cancelButtonRect(forBounds: box).minX + 1
        }
        /// What is wrong with a field; VoiceOver asks its cell.
        func wrong(_ f: NSSearchField) -> String? {
            !(f is SoftSearchField) ? "the system's" : f.focusRingType != .none || f.isBezeled ? "with the system's ring or box" : f.cell?.accessibilitySubrole() != .searchField ? "no search field for VoiceOver: \(f.cell?.accessibilitySubrole()?.rawValue ?? "nothing")"
                : (f.cell as? NSSearchFieldCell)?.cancelButtonCell == nil ? "no clear button" : crooked(f) ? "its text is out of place" : nil
        }
        let others = fields.compactMap { name, f in wrong(f).map { "\(name): \($0)" } }
        check("every search field is ours, without the system's blue ring, and still a search field with its clear button", others.isEmpty, others.joined(separator: "; "))

        for (name, w, table, field) in [("Settings › Keys", s.window, s.keysTable as NSTableView, s.keyFilter), ("Keyboard Shortcuts", shortcuts.window, shortcuts.table, shortcuts.filter), ("Add", add.panel, add.table, add.search)] {
            guard await front(w), table.numberOfRows > 2 else { check("a list in \(name)", false, "\(table.numberOfRows) rows"); continue }
            table.selectRowIndexes([1], byExtendingSelection: false)
            /// The chosen row as it is drawn: how much of it is the system's blue, our amber, and a shade lighter than the list.
            func row() -> (blue: Int, amber: Int, fill: Int) {
                w?.contentView?.layoutSubtreeIfNeeded()
                guard let v = table.rowView(atRow: 1, makeIfNecessary: true), let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return (-1, -1, -1) }
                v.cacheDisplay(in: v.bounds, to: rep)
                var n = (blue: 0, amber: 0, fill: 0)
                for y in 0..<rep.pixelsHigh { for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { continue }
                    let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
                    if b > r + 0.3, b > 0.5 { n.blue += 1 } else if r > b + 0.3, r > 0.6 { n.amber += 1 } else if abs(r - g) < 0.03, abs(g - b) < 0.03, r > 0.17, r < 0.24 { n.fill += 1 }
                } }
                return n
            }
            w?.makeFirstResponder(table)
            _ = await until { table.rowView(atRow: 1, makeIfNecessary: true)?.isEmphasized == true }
            let here = row()
            w?.makeFirstResponder(field)
            _ = await until { table.rowView(atRow: 1, makeIfNecessary: true)?.isEmphasized == false }
            let away = row(), amber = field.layer?.borderColor == Theme.you.cgColor && field.layer?.borderWidth == FocusRing.width
            check("the chosen row in \(name) is a quiet one, with the amber ring only while the list has the keyboard",
                  here.blue == 0 && away.blue == 0 && here.fill > 500 && away.fill > 500 && here.amber > away.amber + 200, "with the keyboard \(here), without \(away)")
            check("  and its search field has the amber ring then", amber, "\(field.layer?.borderWidth ?? 0)")
            w?.makeFirstResponder(table)
            _ = await until { (field as? SoftSearchField)?.isEditingText == false }
            check("  and gives it back", field.layer?.borderColor != Theme.you.cgColor && field.currentEditor() == nil, "")
        }
        check("both lists of keys are laid out alike", shortcuts.table.headerView == nil && shortcuts.table.rowHeight == s.keysTable.rowHeight && shortcuts.change.title == "Change key…", "\(shortcuts.table.rowHeight)")
        func group(_ title: String) -> String { shortcuts.rows.first { $0.action == title }?.group ?? "none" }
        let groups = ["ui.fullPicture", "ui.loop", "ui.followPlayhead", "ui.follow", "ui.deleteRange", "ui.comment", "ui.select"].map(ShortcutsWindow.group)
        check("what plays is under Playback and what cuts under Timeline", groups == ["Playback", "Playback", "Playback", "Timeline", "Timeline", "Timeline", "Selection"], groups.joined(separator: ", "))
        _ = await front(window)
    }

    #if DEBUG
    /// States of the lists, for pictures (`ui.stage`).
    func stageList(_ what: String) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        // Only what is in front has the keyboard, and shows it.
        NSApp.activate(ignoringOtherApps: true)
        if what.hasPrefix("shortcuts") {
            app.showShortcuts(nil)
            guard let s = app.shortcutsWindow else { return }
            s.window?.makeKeyAndOrderFront(nil)
            if s.table.selectedRow < 0 { s.table.selectRowIndexes([3], byExtendingSelection: false) }
            s.window?.makeFirstResponder(what == "shortcutsFocused" ? s.table : what == "shortcutsSearch" ? s.filter : nil)
            return
        }
        app.showSettings(keys: true)
        guard let s = app.settingsWindow else { return }
        s.window?.makeKeyAndOrderFront(nil)
        if what == "addKey" {
            s.window?.contentView?.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Add…" }?.performClick(nil)
            // A sheet has no name of its own, and `ui.screenshot` goes by names.
            s.adding?.panel.title = "Add a key"
            s.adding?.table.selectRowIndexes([2], byExtendingSelection: false)
            s.adding?.panel.makeFirstResponder(s.adding?.table)
            return
        }
        if s.keysTable.selectedRow < 0 { s.keysTable.selectRowIndexes([3], byExtendingSelection: false) }
        s.window?.makeFirstResponder(what == "keysFocused" ? s.keysTable : what == "keysSearch" ? s.keyFilter : nil)
    }
    #endif
}
