import AppKit
import EditorCore
import EditorKit

/// Settings worked as a person does: switches, menus and numbers in the rows,
/// and keys that are pressed.
extension MainWindowController {
    private func type(_ text: String, in field: NSTextField, then key: String) async -> Bool {
        await Hands.click(field)
        let open = await until { field.currentEditor() != nil }
        guard open, let editor = field.currentEditor() as? NSTextView else { return false }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        await Hands.press(key)
        return true
    }

    func testSettingControls(_ s: SettingsWindow, _ w: NSWindow, _ check: (String, Bool, String) -> Void) async throws {
        let before = runtime.editor.settings.current
        defer {
            try? runtime.editor.settings.update { $0 = before }
            s.filter.stringValue = ""
            s.reload()
        }
        func now() -> UserSettings { runtime.editor.settings.current }
        func row(_ path: String) -> SettingRow? { s.list.rows.first { $0.path == path } }
        w.layoutIfNeeded()

        let odd = s.list.rows.filter { r in
            r.frame.height != 32 || abs(r.bounds.maxX - r.control.frame.maxX - 14) > 0.5
        }.map(\.path)
        check("Settings rows are 32 high with the control 14 pt from the edge", !s.list.rows.isEmpty && odd.isEmpty,
              odd.prefix(4).joined(separator: ", ") + " \(s.list.rows.first.map { "\($0.frame.height), \($0.bounds.maxX - $0.control.frame.maxX)" } ?? "")")
        check("lists and raw values wait under Advanced", !s.list.rows.contains { $0.kind == .json || $0.path.hasPrefix("openSections") || $0.path == "recentProjects" }, "")
        let bare = s.list.rows.filter { r in
            switch r.kind {
            case .flag: !(r.control is Toggle)
            case .choice(let all): (r.control as? SoftPopUp)?.itemArray.compactMap { $0.representedObject as? String } != all
            case .number: !(r.control is ScrubNumberField)
            case .text: !(r.control is SoftField)
            case .json: true
            }
        }.map(\.path)
        check("every setting has the control of its kind, and a menu has the choices of the data", bare.isEmpty, bare.prefix(4).joined(separator: ", "))

        if let snap = row("timeline.snapping") {
            let was = now().timeline.snapping
            let arm = ProcessInfo.processInfo.environment["BOMBILLA_PROBE"] ?? "", t0 = ProcessInfo.processInfo.systemUptime
            func say(_ x: String) { FileHandle.standardError.write(Data("PROBE \(arm) \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)) ms: \(x)\n".utf8)) }
            func state() -> String { "key \(w.isKeyWindow) active \(NSApp.isActive) seen \(w.occlusionState.contains(.visible)) number \(w.windowNumber) frame \(w.frame) control \(snap.control.convert(snap.control.bounds, to: nil)) in window \(snap.control.window === w)" }
            say(state())
            if arm == "wait" { _ = await until { w.occlusionState.contains(.visible) }; say("waited: " + state()) }
            let eye = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { e in
                let hit = e.window?.contentView?.superview?.hitTest(e.locationInWindow)
                say("\(e.type == .leftMouseDown ? "down" : "up") at \(e.locationInWindow) window \(e.windowNumber) hit \(hit.map { "\(Swift.type(of: $0))" } ?? "nothing") same \(hit === snap.control); " + state())
                return e
            }
            defer { if let eye { NSEvent.removeMonitor(eye) } }
            await Hands.click(snap.control)
            let flipped = await until { now().timeline.snapping == !was }
            say("flipped \(flipped); " + state())
            check("a click on a switch in Settings sets it, without a question", flipped && w.attachedSheet == nil, "\(now().timeline.snapping)")
        } else { check("Snapping is in Settings", false, "") }
        if let land = row("timeline.landing"), let menu = land.control as? SoftPopUp {
            menu.selectItem(withTitle: "Overwrite")
            menu.sendAction(menu.action, to: menu.target)
            check("When placing clips is a menu with its two choices", menu.itemTitles == ["Make room", "Overwrite"] && now().timeline.landing == .overwrite, "\(menu.itemTitles)")
        } else { check("When placing clips is a menu", false, "") }

        if let pause = row("cutRules.silence.minPause"), let field = pause.control as? ScrubNumberField {
            let typed = await type("0.4", in: field, then: "return")
            let saved = await until { now().cutRules.silence.minPause == 0.4 }
            check("a number typed in Settings is saved by Return and shows its unit", typed && saved && field.formatted(field.value) == "0.4 s", "\(now().cutRules.silence.minPause), \(field.stringValue)")
            w.makeFirstResponder(nil)
            let again = await type("9", in: field, then: "escape")
            check("Escape puts the old number back", again && now().cutRules.silence.minPause == 0.4 && field.stringValue == "0.4 s" && field.currentEditor() == nil, "\(now().cutRules.silence.minPause), \(field.stringValue)")
            let text = await type("soon", in: field, then: "return")
            let words = pause.refusal
            w.makeFirstResponder(nil)
            check("a word where a number belongs is refused under the row", text && words == "Must be a number" && now().cutRules.silence.minPause == 0.4 && field.stringValue == "0.4 s" && w.attachedSheet == nil, "\(words ?? "nothing said"), \(field.stringValue)")
        } else { check("Minimum pause is a number field", false, "") }
        if let loud = row("cutRules.voiceLoudnessLUFS"), let field = loud.control as? ScrubNumberField {
            let typed = await type("12", in: field, then: "return")
            let said = loud.refusal, high = loud.frame.height
            w.makeFirstResponder(nil)
            check("a number out of range is refused under its row and the old one stays", typed && said == "Must be from -70 to 0" && high == 50 && now().cutRules.voiceLoudnessLUFS == -16 && field.stringValue == "−16 LUFS",
                  "\(said ?? "nothing said"), \(high), \(field.stringValue)")
            let fine = await type("-14", in: field, then: "return")
            w.makeFirstResponder(nil)
            check("a number that fits takes the refusal away", fine && loud.refusal == nil && now().cutRules.voiceLoudnessLUFS == -14, "\(loud.refusal ?? "")")
        } else { check("Voice loudness is a number field", false, "") }
    }

    /// The list of keys and the sheet that adds to it, on the lent keymap.
    func testKeyList(_ s: SettingsWindow, _ w: NSWindow, _ change: NSButton, _ check: (String, Bool, String) -> Void) async throws {
        _ = try await call("keymap.reset", [:])
        _ = await until { s.bindings == self.runtime.keymap.current.bindings }
        func map() -> Keymap { runtime.keymap.current }
        let start = map()

        s.showKeys(select: "q")
        let at = s.keysTable.selectedRow
        change.performClick(nil)
        await Hands.press("escape")
        check("Escape ends the wait for a key and changes nothing", !s.recorder.isListening && s.recorder.isHidden && map() == start && w.isVisible && w.firstResponder === s.keysTable,
              "listening \(s.recorder.isListening), hidden \(s.recorder.isHidden), the same \(map() == start), key \(w.isKeyWindow), \(w.firstResponder.map { "\(Swift.type(of: $0))" } ?? "")")
        change.performClick(nil)
        await Hands.press("ctrl+j")
        let moved = await until { map().binding(key: "ctrl+j")?.tool == "timeline.deleteToEdge" && s.pickedBinding?.key == "ctrl+j" }
        check("a pressed key takes the old one's place in the list and stays chosen", moved && s.keysTable.selectedRow == at && map().binding(key: "q") == nil, "row \(at) → \(s.keysTable.selectedRow)")

        // Split loses ⌘B, and is still there to be given another.
        change.performClick(nil)
        await Hands.press("cmd+b")
        _ = await until { w.attachedSheet != nil }
        if let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        _ = await until { w.attachedSheet == nil && map().key(for: "ui.split") == nil }
        s.keyFilter.stringValue = "split at playhead"
        s.filterKeys()
        s.keysTable.selectRowIndexes([0], byExtendingSelection: false)
        let lost = s.keysTable.numberOfRows == 1 && s.pickedBinding?.key == ""
        change.performClick(nil)
        await Hands.press("ctrl+j")
        check("an action that lost its key stays in the list and takes a new one", await until { map().key(for: "ui.split") == "ctrl+j" } && lost, "in the list \(lost)")

        // Two keys of one action: nothing is lost, so nothing is asked.
        _ = try await call("keymap.reset", [:])
        _ = await until { s.bindings == self.runtime.keymap.current.bindings }
        s.showKeys(select: "return")
        change.performClick(nil)
        await Hands.press("up")
        check("a key its own action has already is taken without a question", await until { map().binding(key: "return") == nil } && w.attachedSheet == nil && map().binding(key: "up")?.tool == "player.jump", "")
        _ = try await call("keymap.reset", [:])

        guard let add = w.contentView?.allSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Add…" }) else { return check("Keys has Add", false, "") }
        add.performClick(nil)
        guard await until(3, { w.attachedSheet?.isKeyWindow == true }), let sheet = s.adding else { return check("Add opens one sheet", false, "") }
        let plain = sheet.tool.superview == nil && sheet.arguments.superview == nil && sheet.shown.count > 40
        (sheet.search.currentEditor() as? NSTextView)?.insertText("freeze", replacementRange: NSRange(location: NSNotFound, length: 0))
        let found = await until { sheet.shown.map(\.tool) == ["clip.freezeFrame"] }
        await Hands.press("return")
        let waits = sheet.recorder.isListening
        await Hands.press("cmd+q")
        let refused = !sheet.add.isEnabled
        sheet.recorder.listen()
        await Hands.press("ctrl+j")
        let ready = sheet.add.isEnabled
        await Hands.press("return")
        let added = await until { map().binding(key: "ctrl+j")?.tool == "clip.freezeFrame" && w.attachedSheet == nil && s.pickedBinding?.key == "ctrl+j" }
        check("Add finds an action by name and takes the key that is pressed, in one sheet", plain && found && waits && refused && ready && added,
              "no tool name \(plain), found \(found), waits \(waits), ⌘Q refused \(refused), ready \(ready), added \(added)")
        if let left = w.attachedSheet { w.endSheet(left, returnCode: .cancel) }
    }
}
