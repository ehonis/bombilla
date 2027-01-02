import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    /// The full self-test lends us a private keymap.
    func testSettings(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        app.showSettings(keys: false)
        guard let s = app.settingsWindow, let w = s.window else { return check("Settings opens", false, "") }
        defer { w.close() }
        _ = await front(w)
        let table = s.settingsTable
        s.filter.stringValue = ""
        s.applyFilter()
        _ = await until { table.numberOfRows > 10 }
        w.layoutIfNeeded()
        if let title = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField {
            check("Settings headings are 15 pt and cannot be selected",
                  title.font?.pointSize == 15 && !s.tableView(table, shouldSelectRow: 0)
                  && title.accessibilityRole()?.rawValue == "AXHeading", "\(String(describing: title.font))")
        } else { check("Settings has a heading", false, "") }

        s.showKeys(select: "q")
        func button(_ name: String) -> NSButton? {
            w.contentView?.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == name }
        }
        guard let reset = button("Restore defaults"), let change = button("Change key…"), let remove = button("Remove") else {
            return check("Keys has actions", false, "")
        }
        let initiallyOff = !reset.isEnabled
        change.performClick(nil)
        let opened = await until { w.attachedSheet?.firstResponder is NSTextView }
        let sheet = w.attachedSheet
        (sheet?.firstResponder as? NSTextView)?.insertText("ctrl+j", replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = try await call("keymap.set", ["key": .string("q"), "tool": .string("marker.add")])
        let updated = await until { s.bindings.contains { $0.key == "q" && $0.tool == "marker.add" } }
        let recording = opened && sheet === w.attachedSheet && (sheet?.firstResponder as? NSTextView)?.string == "ctrl+j"
        if let sheet { w.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        _ = await until { w.attachedSheet == nil }
        await pause(0.2)
        let map = runtime.keymap.current
        check("A changed key updates the list without interrupting Change or replacing the new action",
              updated && recording && !remove.isEnabled && s.pickedBinding == nil && map.binding(key: "ctrl+j") == nil
              && map.binding(key: "q")?.tool == "marker.add", "updated \(updated), recording \(recording)")

        s.showKeys(select: "q")
        let origin = s.keysTable.visibleRect.origin
        w.makeFirstResponder(s.keyFilter)
        _ = try await call("keymap.set", ["key": .string("ctrl+j"), "tool": .string("ui.split")])
        let live = await until { s.bindings == self.runtime.keymap.current.bindings }
        check("An unrelated key change keeps the selected row, search focus and scroll position",
              live && s.pickedBinding?.key == "q" && s.keyFilter.currentEditor() != nil && s.keysTable.visibleRect.origin == origin,
              "\(origin) to \(s.keysTable.visibleRect.origin)")
        let saved = runtime.keymap.current
        reset.performClick(nil)
        let asked = await until { w.attachedSheet != nil }
        if let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        _ = await until { w.attachedSheet == nil }
        check("Restoring defaults asks before removing custom keys and Cancel keeps them",
              initiallyOff && asked && runtime.keymap.current == saved, "initially off \(initiallyOff), asked \(asked)")
        _ = try await call("keymap.reset", [:])
        check("With the defaults restored there is nothing to reset", await until { !reset.isEnabled }, "")
    }
}
