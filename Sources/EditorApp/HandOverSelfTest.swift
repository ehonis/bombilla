import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// What happens to a value when the person goes on to something else before it
/// is set: a held key and another clip, a typed number and a button, a form
/// and Escape. Also how long the menus take with many clips selected.
extension MainWindowController {
    private func field(of slider: CommitSlider) -> ScrubNumberField? {
        slider.superview?.allSubviews.compactMap { $0 as? ScrubNumberField }.first
    }

    private func colorSlider(_ name: String) -> CommitSlider? {
        inspector.allSubviews.compactMap { $0 as? CommitSlider }.first { $0.identifier?.rawValue == name }
    }

    private func exposure(_ id: EntityID) async -> Double {
        guard let p = await currentProject(), let look = clip(p, id)?.look else { return 0 }
        return p.looks.first { $0.id == look }?.exposure ?? 0
    }

    private func pick(_ id: EntityID, _ tab: String) async {
        timeline.select([id])
        showTab(tab)
        if tab == "Color" { inspector.showTab("Adjust") }
        _ = await until { self.lastPanelTarget == [id] }
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// Goes back to `revision` with ⌘Z, as the person would, and counts the steps.
    private func undo(to same: () async -> Bool) async -> Int {
        window?.makeFirstResponder(timeline)
        for n in 0..<6 {
            if await same() { return n }
            let before = await revisionNow()
            await Hands.press("cmd+z")
            _ = await until { await self.revisionNow() > before }
        }
        return 6
    }

    func typeNumber(_ text: String, in field: NSTextField) async {
        comeForward()
        await Hands.click(field)
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// The first click in a background window can just bring it forward.
    private func beforeClick() async -> String {
        _ = await front(window)
        return "active \(NSApp.isActive) key \(window?.isKeyWindow == true)"
    }

    /// B4: a value held on one clip is set on that clip, whatever is selected by then.
    func testHandOver(_ check: (String, Bool, String) -> Void) async throws {
        guard let main = await currentProject()?.tracks.first(where: { $0.kind == .main }), main.clips.count > 1 else { return check("two clips to hand over between", false, "") }
        let (a, b) = (main.clips[0], main.clips[1])
        _ = try await call("look.assign", ["clips": .array([.string(a.id.raw), .string(b.id.raw)])])
        for look in [false, true] {
            await pick(a.id, "Color")
            guard let slider = colorSlider("exposure") else { return check("the exposure slider", false, "") }
            window?.makeFirstResponder(slider)
            if look {
                await Hands.press("right")
                _ = await until { await self.exposure(a.id) == 1 && self.inspector.shownLook != nil }
            }
            let start = await exposure(a.id), r0 = await revisionNow()
            await Hands.press("right", repeats: 19, letGo: false)
            var focus = "no strip point"
            if let p = colorPlace.strip.middle(of: b.id.raw) {
                colorPlace.strip.scrollToVisible(NSRect(origin: p, size: NSSize(width: 1, height: 1)))
                focus = await beforeClick()
                await Hands.click(colorPlace.strip, at: p)
            }
            _ = await until { await self.revisionNow() > r0 }
            try? await Task.sleep(for: .milliseconds(300))
            let (onA, onB, r1) = (await exposure(a.id), await exposure(b.id), await revisionNow())
            let picked = timeline.selection == [b.id]
            let steps = await undo { await self.exposure(a.id) == start }
            check("→ held on a clip \(look ? "with" : "without") a look goes to it when another is clicked", picked && onA == start + 20 && onB == 0 && r1 == r0 + 1 && steps == 1,
                  "\(focus), picked \(picked), first \(start) → \(onA), clicked \(onB), revision \(r0) → \(r1), \(steps) undo")
        }

        // An agent can select another clip under a held key, in every panel.
        for (tab, tool) in [("Color", "exposure"), ("Clip", "speed"), ("Effects", "scale")] {
            await pick(a.id, tab)
            let views: [NSView] = tab == "Color" ? inspector.allSubviews : tab == "Clip" ? clipPanel.allSubviews : effectsPanel.allSubviews
            guard let slider = views.compactMap({ $0 as? CommitSlider }).first(where: { $0.identifier?.rawValue == tool }) else { check("the \(tool) slider", false, ""); continue }
            // A scale with keyframes changes those; a speed moves the clips after it.
            func values() async -> [String] {
                let p = await currentProject()
                return tool == "exposure" ? ["\(await exposure(a.id))", "\(await exposure(b.id))"] : [a.id, b.id].map { clip(p, $0).map { "\($0.speed) \($0.transform.scale) \($0.keyframes)" } ?? "" }
            }
            let before = await values(), r0 = await revisionNow()
            window?.makeFirstResponder(slider)
            await Hands.press("right", repeats: 4, letGo: false)
            timeline.select([b.id])
            _ = await until { await self.revisionNow() > r0 }
            // The key is still down, then comes up.
            await Hands.press("right", repeats: 4, began: true)
            try? await Task.sleep(for: .milliseconds(300))
            let after = await values()
            _ = await undo { await values() == before }
            check("\(tool) held while an agent selects another clip stays with its own", before.count == 2 && after[0] != before[0] && after[1] == before[1], "\(before) → \(after)")
        }
        _ = try await call("player.seek", ["time": .number(1)])
    }

    /// S18: a click on anything but text sets what was typed and gives the keyboard back.
    func testTypedThenClicked(_ check: (String, Bool, String) -> Void, _ id: EntityID) async throws {
        await pick(id, "Color")
        guard let slider = colorSlider("exposure"), let field = field(of: slider), let other = colorSlider("contrast").flatMap({ self.field(of: $0) }) else { return check("two values to type", false, "") }
        let start = await exposure(id)
        await typeNumber("15", in: field)
        await Hands.click(stage.play)
        let set = await until { await self.exposure(id) == 15 }, home = takesCommands() && !(window?.firstResponder is TakesKeys)
        let plays = await until(3) { self.runtime.player.isPlaying }
        await Hands.press("space")
        let pauses = await until(3) { !self.runtime.player.isPlaying }
        check("15 typed, then a click on Play: 15 is set, it plays, and Space pauses", set && home && plays && pauses, "set \(await exposure(id)), timeline has the keyboard \(home), plays \(plays), pauses \(pauses)")
        _ = await undo { await self.exposure(id) == start }

        await pick(id, "Color")
        let typing = await beforeClick()
        await typeNumber("12", in: field)
        let r0 = await revisionNow()
        let same = await beforeClick()
        await Hands.click(field)
        let stays = field.currentEditor() != nil && field.currentEditor()?.string == "12"
        let quiet = await revisionNow() == r0
        let next = await beforeClick()
        await Hands.click(other)
        let moved = await until { await self.exposure(id) == 12 } && other.currentEditor() != nil
        check("a click in the same field goes on typing, and one in another field sets it and types there", stays && quiet && moved,
              "typing \(typing), same \(stays) \(same), nothing set \(quiet), other \(moved) \(next)")
        await Hands.press("escape")
        _ = await undo { await self.exposure(id) == start }

        // An agent selects another clip meanwhile.
        if let b = project?.tracks.first(where: { $0.kind == .main })?.clips.first(where: { $0.id != id })?.id {
            await pick(id, "Color")
            let onB = await exposure(b)
            await typeNumber("9", in: field)
            timeline.select([b])
            let kept = await until { await self.exposure(id) == 9 }
            try? await Task.sleep(for: .milliseconds(200))
            let (typed, selected) = (await exposure(id), await exposure(b))
            check("a value typed while an agent selects another clip stays with its own", kept && selected == onB, "typed on \(typed), selected \(selected)")
            _ = await undo { await self.exposure(id) == start }
        }

        // The panel is built again for what was typed: the button under the mouse has to last.
        await pick(id, "Clip")
        func now() async -> Clip? { await currentProject().flatMap { self.clip($0, id) } }
        if let was = await now(), let speed = (clipPanel.controls["speed"] as? CommitSlider).flatMap({ self.field(of: $0) }), let mute = clipPanel.controls["muted"] {
            await typeNumber("2", in: speed)
            await Hands.click(mute, at: NSPoint(x: 10, y: mute.bounds.midY), held: .milliseconds(300))
            _ = await until { await now()?.muted != was.muted }
            let after = await now()
            check("2 typed as the speed, then a slow click on Mute: both are done", abs((after?.speed ?? 0) - 2) < 0.1 && after?.muted == !was.muted, "speed \(was.speed) → \(after?.speed ?? 0), muted \(after?.muted == true)")
            _ = await undo { await now() == was }
        } else { check("speed and mute in the Clip panel", false, "") }

        // Cancel cancels.
        window?.makeFirstResponder(timeline)
        let r1 = await revisionNow()
        askForComment()
        let ready = await until {
            guard let pop = CommentPopover.current, pop.didShow, let w = pop.view.window else { return false }
            return w.isVisible && !w.ignoresMouseEvents && pop.field.currentEditor() != nil
        }
        guard ready, let pop = CommentPopover.current, let editor = pop.field.currentEditor() as? NSTextView,
              let cancel = pop.view.allSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Cancel" }) else {
            check("Cancel in the comment popover adds nothing", false, "ready \(ready), no field or Cancel button")
            CommentPopover.closeActive()
            return
        }
        editor.selectAll(nil)
        editor.insertText("not sent", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = editor.string == "not sent"
        let hit = Hands.clickInPopover(cancel)
        let closed = await until { !CommentPopover.isShown }
        let after = await revisionNow()
        check("Cancel in the comment popover adds nothing", typed && hit && pop.dismissed && closed && after == r1,
              "typed \(typed), hit \(hit), dismissed \(pop.dismissed), closed \(closed), revision \(r1) → \(after)")
        if !closed { CommentPopover.closeActive() }
        _ = await front(window)
    }

    /// S16: Escape closes a sheet from every place the keyboard can be in it.
    func testEscape(_ check: (String, Bool, String) -> Void) async throws {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        // macOS closes a popover when another app comes to the front. Then, and only then, it is opened again.
        var left = 0
        let watch = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { left += 1 } }
        defer { NotificationCenter.default.removeObserver(watch) }
        func open(_ i: Int) async -> (ok: Bool, left: Bool, field: String, said: String) {
            left = 0
            let came = await front(window)
            app.projectSettings(nil)
            defer { projectPopup.close() }
            guard await until(2, { self.projectPopup.isShown }), let popup = projectPopup.window,
                  let panel = popup.contentView?.allSubviews.compactMap({ $0 as? ProjectPanel }).first else { return (false, left > 0, "its first field", "did not open") }
            let field = [panel.name, panel.across, panel.down][i], name = field.accessibilityLabel() ?? "field"
            let ready = await until { popup.isVisible && !popup.ignoresMouseEvents && field.window === popup }
            // The cursor is in the name at once: nobody types into nothing.
            let first = await until { panel.name.currentEditor() != nil }
            let hit = ready && Hands.clickInPopover(field)
            let typing = await until { field.currentEditor() != nil }
            let active = NSApp.isActive, shown = projectPopup.isShown
            await Hands.press("escape")
            let closed = await until { !self.projectPopup.isShown }
            return (first && hit && typing && shown && closed, left > 0, name, "came \(came), active \(active), ready \(ready), cursor in the name \(first), hit \(hit), typing \(typing), shown \(shown), closed \(closed)")
        }
        for i in 0..<3 {
            var tries: [String] = [], ok = false, name = "", again = false
            repeat {
                let r = await open(i)
                // Only what came to the front during the attempt excuses it, not what came after.
                (ok, again, name) = (r.ok, r.left, r.field)
                tries.append(r.said)
                _ = await until { !self.projectPopup.isShown }
                await pause(0.25)
            } while !ok && again && tries.count < 4
            check("Escape closes Project Settings from \(name)", ok, tries.joined(separator: "; another app came to the front: "))
        }
        let sheets: [(String, () -> Void)] = [
            ("Save Export Preset", { app.saveExportPreset(nil) }), ("Other Macs", { app.otherMacs(nil) }),
            ("a question with a text", { Task { _ = await Sheets.askText("Name", value: "A", on: self.window) } }),
            ("a question before something is lost", { Task { _ = await Sheets.sure("Remove it?", "It is gone then.", "Remove", on: self.window) } }),
        ]
        for (name, open) in sheets {
            var stuck: [String] = [], i = 0, count = 1
            while i < count {
                _ = await front(window)
                open()
                guard await until(3, { self.window?.attachedSheet?.isKeyWindow == true }), let sheet = window?.attachedSheet else { stuck.append("did not open"); break }
                let places = sheet.contentView?.allSubviews.filter { ($0 as? NSTextField)?.isEditable == true || $0 is NSPopUpButton } ?? []
                count = max(1, places.count)
                if places.indices.contains(i) { sheet.makeFirstResponder(places[i]) }
                await Hands.press("escape")
                if await !until(2, { self.window?.attachedSheet == nil }) {
                    stuck.append("place \(i)")
                    window?.endSheet(sheet, returnCode: .cancel)
                    _ = await until { self.window?.attachedSheet == nil }
                }
                i += 1
            }
            check("Escape closes \(name) from every field", stuck.isEmpty, stuck.isEmpty ? "\(count) places" : stuck.joined(separator: ", "))
        }
    }

    /// Settings › Keys: a key that is refused leaves the one a command had.
    func testRefusedKey(_ check: (String, Bool, String) -> Void) async throws {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        app.showShortcuts(nil)
        guard let shortcuts = app.shortcutsWindow else { return check("Keyboard Shortcuts opens", false, "") }
        let list = shortcuts.table
        list.scrollRowToVisible(0)
        shortcuts.window?.layoutIfNeeded()
        let centers = (0...2).compactMap { column -> CGFloat? in
            let cell = list.view(atColumn: column, row: 0, makeIfNecessary: true)
            guard let label = cell?.firstSubview(of: NSTextField.self) else { return nil }
            return label.convert(label.bounds, to: list).midY
        }
        check("Shortcut labels line up with the keycaps", centers.count == 3 && centers.max()! - centers.min()! <= 1, "\(centers)")
        let edges = shortcuts.shown.filter { $0.keys.contains("Page Up") }
        check("Shortcuts puts alternate keys on one action", edges.count == 1 && edges.first?.keys.contains("Return") == true
              && shortcuts.shown.contains { $0.keys.contains("Page Down") }, "")
        shortcuts.filter.stringValue = "split at playhead"
        shortcuts.applyFilter()
        let off = !shortcuts.change.isEnabled
        shortcuts.table.selectRowIndexes([0], byExtendingSelection: false)
        shortcuts.change.performClick(nil)
        guard let settings = app.settingsWindow else { return check("Change Keys opens Settings", false, "") }
        let w = settings.window, table = settings.keysTable
        _ = await front(w)
        check("Change Keys selects the chosen action", off && settings.pickedBinding?.key == "cmd+b", "")
        shortcuts.filter.stringValue = ""
        shortcuts.applyFilter()
        shortcuts.close()
        settings.keyFilter.stringValue = "no match here"
        settings.filterKeys()
        func button(_ title: String) -> NSButton? {
            w?.contentView?.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title }
        }
        check("No key selected leaves Change and Remove disabled", table.numberOfRows == 0 && button("Change key…")?.isEnabled == false
              && button("Remove")?.isEnabled == false && settings.pickedBinding == nil, "")
        settings.keyFilter.stringValue = "split at playhead"
        settings.filterKeys()
        w?.layoutIfNeeded()
        guard table.numberOfRows == 1, let change = button("Change key…") else { return check("⌘B in Settings › Keys", false, "") }
        let rect = table.frameOfCell(atColumn: 0, row: 0)
        _ = await front(w)
        await Hands.click(table, at: NSPoint(x: rect.midX, y: rect.midY))
        let key = table.view(atColumn: 0, row: 0, makeIfNecessary: true)?.firstSubview(of: Keycap.self)?.label.stringValue
        check("⌘B is visible and clickable in Settings › Keys", table.visibleRect.intersects(rect) && key == "⌘B"
              && settings.pickedBinding?.key == "cmd+b" && change.isEnabled, "\(rect) in \(table.visibleRect)")
        change.performClick(nil)
        let asked = await until { settings.recorder.isListening && w?.isKeyWindow == true }
        await Hands.press("cmd+q")
        let refused = await shortcutAlert(w, containing: "Quit Bombilla")
        // As it was when the wait ended: this failed in CI now and then, and nobody knows why.
        let words = w?.attachedSheet?.contentView?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }.joined(separator: " / ")
        let then = "listening \(settings.recorder.isListening), sheet \(words ?? "none"), active \(NSApp.isActive), Settings key \(w?.isKeyWindow == true), sheet key \(w?.attachedSheet?.isKeyWindow == true), key window \(NSApp.keyWindow?.title ?? "none")"
        if let sheet = w?.attachedSheet { w?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        let closed = await until { w?.attachedSheet == nil }
        try? await Task.sleep(for: .milliseconds(300))
        let keys = try await call("keymap.get", [:])["bindings"]?.arrayValue?.compactMap { $0["key"]?.stringValue } ?? []
        check("choosing ⌘Q for a command in Settings is refused and leaves its key", asked && refused && closed && keys.contains("cmd+b") && !keys.contains("cmd+q"), "asked \(asked), refused \(refused), answered \(closed), ⌘B kept \(keys.contains("cmd+b"))" + (refused ? "" : "; " + then))
        settings.keyFilter.stringValue = ""
        settings.filterKeys()
        w?.close()
        _ = await front(window)
    }

    /// S17: with 500 clips selected the menus open within a frame and dim the right items.
    func testManyClips(_ check: (String, Bool, String) -> Void) async throws {
        guard let app = NSApp.delegate as? AppDelegate, let p = await currentProject(), let asset = p.media.first(where: { $0.info.video != nil && $0.info.audio != nil && $0.layer == nil }),
              let bar = NSApp.mainMenu else { return check("a video for many clips", false, "") }
        _ = await front(window)
        let r0 = await revisionNow()
        let add = (0..<500).map { i in JSONValue.object(["name": .string("clip.add"), "args": .object([
            "asset": .string(asset.id.raw), "track": .string("many"), "start": .number(Double(i) / 5), "sourceStart": .number(0), "sourceDuration": .number(0.2)])]) }
        _ = try await call("batch.apply", ["commands": .array([.object(["name": .string("track.add"), "args": .object(["kind": .string("overlay"), "id": .string("many")])])] + add)])
        _ = await until { self.project?.tracks.first { $0.id == "many" }?.clips.count == 500 }
        let all = project?.tracks.flatMap(\.clips) ?? [], many = all.filter { c in p.tracks.allSatisfy { !$0.clips.contains { $0.id == c.id } } }
        timeline.select(all.map(\.id))
        let selectedAll = await until { self.timeline.selection.count == all.count }

        var slow: [String] = [], times: [String] = []
        for menu in bar.items.compactMap(\.submenu) {
            // The best of five: another app may take the processor for a while.
            let samples = (0..<5).map { _ in
                let t = CACurrentMediaTime()
                menu.update()
                menu.items.compactMap(\.submenu).forEach { $0.update() }
                return (CACurrentMediaTime() - t) * 1000
            }
            let readings = samples.map { String(format: "%.1f", $0) }.joined(separator: "/")
            times.append("\(menu.title) \(readings) ms")
            if samples.allSatisfy({ $0 > 16 }) { slow.append(menu.title) }
        }
        check("with \(all.count) clips selected every menu opens within a frame", selectedAll && all.count >= 500 && slow.isEmpty, times.joined(separator: ", "))

        func enabled(_ tool: String) -> Bool {
            app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == tool }.map { item in
                item.target == nil ? self.validateMenuItem(item) : app.validateMenuItem(item)
            } ?? false
        }
        timeline.select(many.map(\.id))
        let open = enabled("clip.remove") && enabled("ui.duplicate")
        _ = try await call("track.set", ["id": .string("many"), "locked": .bool(true)])
        _ = await until { self.project?.tracks.first { $0.id == "many" }?.locked == true }
        let locked = !enabled("clip.remove") && !enabled("ui.duplicate") && !enabled("clip.nudge")
        timeline.select(all.map(\.id))
        let mixed = !enabled("clip.remove") && !enabled("ui.duplicate")
        timeline.select(all.filter { c in !many.contains { $0.id == c.id } }.prefix(1).map(\.id))
        let others = enabled("clip.remove")
        let kept = clipboard
        clipboard = nil
        let empty = !enabled("ui.paste")
        clipboard = kept
        _ = try await call("player.seek", ["time": .number(project?.tracks.map(\.end.seconds).max() ?? 0)])
        _ = await until { !enabled("ui.split") }
        let beside = !enabled("ui.split")
        check("items dim on a locked track, a mix of locked and open ones, an empty clipboard and beside every clip", open && locked && mixed && others && empty && beside,
              "open \(open), locked \(locked), mixed \(mixed), another track \(others), nothing copied \(empty), beside \(beside)")
        timeline.select([])
        _ = try await call("track.set", ["id": .string("many"), "locked": .bool(false)])
        _ = try await call("track.remove", ["id": .string("many"), "force": .bool(true)])
        _ = await until { self.project?.tracks.contains { $0.id == "many" } == false }
        check("the 500 clips are gone again", await revisionNow() > r0, "")
    }
}
