import AppKit
import EditorCore
import EditorKit

/// Keys: what they may run, how a list shows them, and what a key does that is
/// held or that changes between two items. No tool is run here to find out.
extension MainWindowController {
    private func type(_ text: String, in field: NSTextField, of window: NSWindow) {
        window.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func testKeyRules(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        runtime.keymap.lend(.capcut)
        func frames(_ n: Double) -> Keymap.Binding { .init("ctrl+j", "player.step", .object(["frames": .number(n)])) }
        let said = [1e20, -1e300, 0.5, -3, 1].map { ShortcutsWindow.describe(frames($0), entries: []) }
        check("any saved number of frames has words", said == ["Forward 1e+20 frames", "Back 1e+300 frames", "Forward 0.5 frames", "Back 3 frames", "Forward 1 frame"], said.joined(separator: ", "))

        // One rule for keymap.set, the list and Add.
        let no = ["post.send", "post_send", "keymap.reset", "keymap_reset", "keymap.set", "keymap_set", "nothing.here"]
        let yes = ["settings.set", "settings_set", "clip_setSpeed", "ui.split", "ui_split", "player.step"]
        var wrong: [String] = []
        for name in no + yes {
            let ok = yes.contains(name)
            if (keyTool(name) != nil) != ok { wrong.append("keyTool \(name)") }
            let took = (try? await call("keymap.set", ["key": .string("ctrl+j"), "tool": .string(name)])) != nil
            if took != ok { wrong.append("keymap.set \(name)") }
            if took { _ = try await call("keymap.set", ["key": .string("ctrl+j")]) }
        }
        check("a key runs the same tools whoever sets it, and none that post or change the keys", wrong.isEmpty, wrong.joined(separator: ", "))

        // A keymap written by hand can name anything. No tool that posts is run, not even here.
        var byHand = Keymap.capcut
        byHand.bindings += [.init("ctrl+j", "keymap.reset"), .init("ctrl+k", "keymap_reset")]
        runtime.keymap.lend(byHand)
        _ = await front(window)
        go(to: .edit)
        window?.makeFirstResponder(timeline)
        func stands() -> Bool { runtime.keymap.current.bindings.contains { $0.tool == "keymap.reset" } }
        var ran: [String] = []
        for key in ["ctrl+j", "ctrl+k"] {
            show("-")
            await Hands.press(key)
            await pause(0.2)
            if !stands() || message?.0 != Self.noKey { ran.append("\(key): \(message?.0 ?? "")") }
            runtime.keymap.lend(byHand)
        }
        show("-")
        let row = paletteChoices().first { $0.title.hasPrefix("keymap.reset") }
        row?.run()
        await pause(0.2)
        if !stands() || message?.0 != Self.noKey || row?.why != Self.noKey { ran.append("palette: \(row?.why ?? "no row"), \(message?.0 ?? "")") }
        runtime.keymap.lend(byHand)
        await Hands.press("shift+cmd+f")
        let full = await until(3) { self.fullPicture?.isVisible == true }
        show("-")
        await Hands.press("ctrl+j")
        await pause(0.2)
        if !full || !stands() || message?.0 != Self.noKey { ran.append("full picture \(full): \(message?.0 ?? "")") }
        await Hands.press("escape")
        _ = await until(3) { self.fullPicture == nil }
        show("")
        check("a key in a hand-written keymap runs no more than one that was added", ran.isEmpty, ran.joined(separator: ", "))
        let listed = AddKeySheet.actions(app, advanced: true), barred = listed.filter { keyTool($0.tool) == nil }.map(\.tool)
        check("and Add's list leaves it out", !listed.isEmpty && barred.isEmpty && stands(), "\(listed.count) actions, \(barred)")
        let stuck = Keymap.capcut.bindings.filter { keyTool($0.tool) == nil }.map { "\($0.key) \($0.tool)" }
        check("every key of CapCut's is one that may run", stuck.isEmpty, stuck.joined(separator: ", "))

        // Two actions without words of their own.
        runtime.keymap.lend(.capcut)
        _ = try await call("keymap.set", ["key": .string("ctrl+j"), "tool": .string("marker.add"), "args": .object(["time": .number(3)])])
        _ = try await call("keymap.set", ["key": .string("ctrl+k"), "tool": .string("player.step"), "args": .object(["frames": .number(1e20)])])
        app.showSettings(keys: true)
        guard let s = app.settingsWindow, let w = s.window, await front(w) else { return check("Settings for the key rules", false, "") }
        defer { w.close() }
        func button(_ title: String) -> NSButton? { w.contentView?.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor } }
        let advanced = button("Advanced")
        if advanced?.state == .on { advanced?.performClick(nil) }
        s.reloadKeys()
        /// The words of a key's row.
        func line(_ key: String) -> String {
            guard let i = s.visible.firstIndex(where: { $0.key == key }) else { return "no row" }
            return (0..<s.keysTable.numberOfColumns).compactMap { s.keysTable.view(atColumn: $0, row: i, makeIfNecessary: true) }.flatMap(\.allSubviews)
                .compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        }
        func openAdd() async -> AddKeySheet? {
            button("Add…")?.performClick(nil)
            return await until(3) { w.attachedSheet?.isKeyWindow == true } ? s.adding : nil
        }
        func closeAdd() async {
            if let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .cancel) }
            _ = await until { w.attachedSheet == nil }
        }
        let plain = line("ctrl+j")
        let sheet = await openAdd()
        let titles = sheet?.all.map(\.title) ?? []
        await closeAdd()
        let codes = titles.filter { $0.contains("Custom") || $0.contains("marker.add  ") || runtime.tool($0) != nil }
        check("an action without words is a custom action in the list, and not in Add's", plain.contains("Custom action") && !plain.contains("marker.add") && !titles.isEmpty && codes.isEmpty, "\(plain); \(titles.count) titles, \(codes), active \(NSApp.isActive), key \(NSApp.keyWindow?.title ?? "none")")
        advanced?.performClick(nil)
        let tool = line("ctrl+j")
        if let sheet = await openAdd() {
            check("with Advanced on it shows as the tool it is, in both", tool.contains("marker.add") && sheet.all.contains { $0.title.hasPrefix("marker.add") }, tool)
            func refused(_ name: String, _ args: String = "") async -> String? {
                type(name, in: sheet.tool, of: sheet.panel)
                type(args, in: sheet.arguments, of: sheet.panel)
                sheet.recorder.listen()
                await Hands.press("ctrl+d")
                return sheet.add.isEnabled ? nil : sheet.note.stringValue
            }
            let a = await refused("post.send"), b = await refused("keymap_reset"), c = await refused("player.step", "{\"frames\": 1e20}"), d = await refused("player.step", "{\"frames\": 0.5}"), e = await refused("settings.set")
            check("Add refuses what no key runs and a count that cannot be, and says so",
                  a == "No key can run post.send" && b == "No key can run keymap.reset" && c?.isEmpty == false && d?.isEmpty == false && e == nil, [a, b, c, d, e].map { $0 ?? "taken" }.joined(separator: " | "))
        } else { check("Add with Advanced", false, "active \(NSApp.isActive), key \(NSApp.keyWindow?.title ?? "none"), sheet \(w.attachedSheet != nil)") }
        await closeAdd()
        advanced?.performClick(nil)
        s.showKeys(select: "ctrl+j")
        let picked = s.pickedBinding?.key ?? "none"
        button("Change key…")?.performClick(nil)
        let listens = s.recorder.isListening
        await Hands.press("ctrl+d")
        let moved = await until { self.runtime.keymap.current.binding(key: "ctrl+d")?.tool == "marker.add" && s.pickedBinding?.key == "ctrl+d" }
        button("Remove")?.performClick(nil)
        if await until(0.4, { w.attachedSheet != nil }), let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        let gone = await until { self.runtime.keymap.current.binding(key: "ctrl+d") == nil }
        check("Change and Remove work on a custom action", moved && gone, "picked \(picked), listening \(listens), moved \(moved), removed \(gone), active \(NSApp.isActive), key \(NSApp.keyWindow?.title ?? "none")")
    }

    func testHeldAndToggled(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        runtime.keymap.lend(.capcut)
        guard await front(window) else { return check("the editor for a held key", false, "") }
        go(to: .edit, tab: "Media")
        window?.makeFirstResponder(timeline)
        let landing = timelineSettings.landing
        for key in ["shift+cmd+j", "cmd+j", "ctrl+j"] {
            runtime.keymap.lend(.capcut)
            try runtime.keymap.replace(.init("g", "ui.landing"), with: key)
            _ = await until { app.entries.contains { ($0.representedObject as? AppDelegate.Entry)?.tool == "ui.landing" && $0.keyEquivalent == "j" } }
            var seen = [timelineSettings.landing]
            for _ in 0..<3 {
                let was = timelineSettings.landing
                await Hands.press(key)
                _ = await until(0.6) { self.timelineSettings.landing != was }
                seen.append(timelineSettings.landing)
            }
            check("\(key) changes between Make Room and Overwrite each time it is pressed", zip(seen, seen.dropFirst()).allSatisfy { $0 != $1 }, seen.map(\.rawValue).joined(separator: ", "))
        }
        // The menu is brought up to date a moment later: here the key is faster.
        func ready() -> NSMenuItem? { app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "ui.landing" && $0.keyEquivalent == "j" } }
        func pressed() -> Bool {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                             context: nil, characters: "J", charactersIgnoringModifiers: "J", isARepeat: false, keyCode: 38).map { NSApp.mainMenu?.performKeyEquivalent(with: $0) ?? false } ?? false
        }
        runtime.keymap.lend(.capcut)
        try runtime.keymap.replace(.init("g", "ui.landing"), with: "shift+cmd+j")
        _ = try await call("ui.landing", ["mode": .string("makeRoom")])
        let set = await until { ready() != nil && self.timelineSettings.landing == .makeRoom }
        try runtime.editor.settings.update { $0.timeline.landing = .overwrite }
        let took = pressed(), turned = await until { self.timelineSettings.landing == .makeRoom }
        _ = await until { ready() != nil }
        // The key was given up, and the menu still shows it. Another menu has the same key: it isn't what was pressed.
        var other = 0
        let spare = NSMenuItem(title: "Spare", action: nil, keyEquivalent: ""), same = ShotAction("Same key") { other += 1 }
        (same.keyEquivalent, same.keyEquivalentModifierMask) = ("j", [.command, .shift])
        spare.submenu = NSMenu(title: "Spare")
        spare.submenu?.addItem(same)
        NSApp.mainMenu?.addItem(spare)
        runtime.keymap.lend(.capcut)
        let shown = ready() != nil, none = !pressed() && other == 0
        NSApp.mainMenu?.removeItem(spare)
        await pause(0.3)
        check("a key pressed before the menu is up to date does what it means by then", set && took && turned && shown && none && timelineSettings.landing == .makeRoom,
              "set \(set), took \(took), turned \(turned), shown \(shown), nothing \(none), another menu \(other), \(timelineSettings.landing.rawValue)")
        _ = try await call("ui.landing", ["mode": .string(landing.rawValue)])

        runtime.keymap.lend(.capcut)
        app.showSettings(keys: true)
        guard let s = app.settingsWindow, let w = s.window, await front(w) else { return check("Settings for a held key", false, "") }
        defer { w.close() }
        s.showKeys(select: "q")
        await Hands.press("return")
        await Hands.press("cmd+w", repeats: 6)
        await pause(0.3)
        check("⌘W held while a key is recorded closes nothing", w.isVisible && project != nil, "Settings \(w.isVisible), film \(project != nil)")
        guard project != nil, w.isVisible else { return }
        // ⌘W had an action, so it was asked about.
        if let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        _ = await until { w.attachedSheet == nil }

        // The question for a taken key comes to the front while the key is still down.
        runtime.keymap.lend(.capcut)
        _ = await front(w)
        s.reloadKeys()
        s.showKeys(select: "q")
        await Hands.press("return")
        await Hands.press("cmd+b", repeats: 2, letGo: false)
        let asked = await until(2) { w.attachedSheet?.isKeyWindow == true }
        await Hands.press("cmd+b", repeats: 4, began: true, letGo: false)
        let held = HeldKey.code != nil && w.attachedSheet != nil
        // macOS may never tell that it was let go. Another key works all the same.
        await Hands.press("escape")
        let answered = await until(2) { w.attachedSheet == nil }
        await Hands.press("up")
        check("a held key stays away from the question it brings, and the next key counts", asked && held && answered && HeldKey.code == nil && runtime.keymap.current.binding(key: "cmd+b")?.tool == "ui.split",
              "asked \(asked), held \(held), Escape answered \(answered), still held \(HeldKey.code != nil), ⌘B \(runtime.keymap.current.binding(key: "cmd+b")?.tool ?? "free")")
        if let sheet = w.attachedSheet { w.endSheet(sheet, returnCode: .cancel) }
        runtime.keymap.lend(.capcut)
    }
}
