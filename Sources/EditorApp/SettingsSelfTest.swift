import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func shortcutAlert(_ window: NSWindow?, containing text: String) async -> Bool {
        await until {
            window?.attachedSheet?.contentView?.allSubviews.contains {
                ($0 as? NSTextField)?.stringValue.contains(text) == true
            } == true
        }
    }

    /// The full self-test lends us a private keymap.
    func testSettings(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        app.showSettings(keys: false)
        guard let s = app.settingsWindow, let w = s.window else { return check("Settings opens", false, "") }
        defer { w.close() }
        _ = await front(w)
        // Opened for the first time, it is not on the screen yet, and a click goes by the place it had before.
        _ = await until { w.occlusionState.contains(.visible) }
        s.filter.stringValue = ""
        s.applyFilter()
        w.layoutIfNeeded()
        if let title = s.list.headings.first {
            check("Settings headings are 15 pt and cannot be selected",
                  title.font?.pointSize == 15 && !title.isSelectable && title.accessibilityRole()?.rawValue == "AXHeading", "\(String(describing: title.font))")
        } else { check("Settings has a heading", false, "") }
        try await testSettingControls(s, w, check)

        s.showKeys(select: "q")
        func button(_ name: String) -> NSButton? {
            w.contentView?.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == name }
        }
        guard let reset = button("Restore defaults"), let change = button("Change key…"), let remove = button("Remove") else {
            return check("Keys has actions", false, "")
        }
        let initiallyOff = !reset.isEnabled
        change.performClick(nil)
        let opened = s.recorder.isListening && !s.recorder.isHidden && w.attachedSheet == nil
        _ = try await call("keymap.set", ["key": .string("ctrl+j"), "tool": .string("ui.split")])
        let other = await until { s.bindings.contains { $0.key == "ctrl+j" } } && s.recorder.isListening && w.firstResponder === s.recorder
        _ = try await call("keymap.set", ["key": .string("q"), "tool": .string("marker.add")])
        let updated = await until { s.bindings.contains { $0.key == "q" && $0.tool == "marker.add" } }
        let map = runtime.keymap.current
        check("A changed key updates the list without interrupting Change or replacing the new action",
              opened && other && updated && !s.recorder.isListening && s.recorder.isHidden && !remove.isEnabled && s.pickedBinding == nil
              && map.binding(key: "q")?.tool == "marker.add", "opened \(opened), went on \(other), updated \(updated), listening \(s.recorder.isListening)")
        _ = try await call("keymap.reset", [:])
        _ = try await call("keymap.set", ["key": .string("q"), "tool": .string("marker.add")])
        _ = await until { s.bindings == self.runtime.keymap.current.bindings }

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
        try await testTakenKey(s, w, change, check)
    }

    private func testTakenKey(_ settings: SettingsWindow, _ w: NSWindow, _ change: NSButton,
                              _ check: (String, Bool, String) -> Void) async throws {
        func answer(_ response: NSApplication.ModalResponse) async {
            if let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: response) }
            _ = await until { w.attachedSheet == nil }
        }
        func ask() async -> Bool {
            settings.showKeys(select: "q")
            change.performClick(nil)
            guard await until(3, { settings.recorder.isListening }) else { return false }
            await Hands.press("cmd+b")
            return await shortcutAlert(w, containing: "Split at Playhead will lose ⌘B")
        }
        let before = runtime.keymap.current
        let asked = await ask()
        await answer(.alertSecondButtonReturn)
        check("Cancel keeps both shortcuts after naming the action that would lose ⌘B", asked && runtime.keymap.current == before, "")

        let again = await ask()
        _ = try await call("keymap.set", ["key": .string("cmd+b"), "tool": .string("marker.add")])
        let changed = runtime.keymap.current
        if let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        let refused = await shortcutAlert(w, containing: "The other shortcut changed")
        await answer(.alertFirstButtonReturn)
        check("A new holder of ⌘B is kept and the refusal appears on Settings", again && refused && runtime.keymap.current == changed, "")

        _ = try await call("keymap.reset", [:])
        _ = await until { settings.bindings == before.bindings }
        let last = await ask()
        await answer(.alertFirstButtonReturn)
        let moved = await until {
            let map = self.runtime.keymap.current
            return map.binding(key: "q") == nil && map.binding(key: "cmd+b")?.tool == before.binding(key: "q")?.tool
        }
        check("Use ⌘B gives the key to the chosen action", last && moved, "")
        try await testKeyList(settings, w, change, check)
        _ = try await call("keymap.reset", [:])
    }
}
