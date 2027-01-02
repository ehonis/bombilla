import AppKit
import Carbon.HIToolbox
import EditorCore
import EditorKit
import MediaEngine

/// Clicks and keys as the mouse and keyboard send them: posted to the app, so
/// the window, the key monitor and the menus each take their turn.
@MainActor
enum Hands {
    private static let codes: [String: Int] = [
        "space": kVK_Space, "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home, "up": kVK_UpArrow, "return": kVK_Return, "escape": kVK_Escape, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "v": kVK_ANSI_V, "d": kVK_ANSI_D, "f": kVK_ANSI_F, "j": kVK_ANSI_J, "q": kVK_ANSI_Q, "s": kVK_ANSI_S, "k": kVK_ANSI_K, "n": kVK_ANSI_N, "w": kVK_ANSI_W, "z": kVK_ANSI_Z, "g": kVK_ANSI_G, "m": kVK_ANSI_M,
        "0": kVK_ANSI_0, "2": kVK_ANSI_2, "4": kVK_ANSI_4, "8": kVK_ANSI_8,
    ]

    /// Presses a key ("cmd+b") in the window in front; `repeats` as when it is
    /// held, without `letGo` it stays down, and `began` goes on with one that is.
    static func press(_ name: String, repeats: Int = 0, began: Bool = false, letGo: Bool = true) async {
        guard let key = KeyChord.parse(name), let code = codes[String(name.split(separator: "+").last ?? "")] else { return }
        // Another app may have come in front meanwhile; keys only go to the active one.
        for _ in 0..<20 where !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .milliseconds(100))
        }
        var mods = key.modifiers
        if ["left", "right", "up", "home"].contains(where: name.hasSuffix) { mods.formUnion([.function, .numericPad]) }
        let characters = code == kVK_Delete ? "\u{7f}" : key.keyEquivalent
        func post(_ type: NSEvent.EventType, again: Bool = false) {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: again, keyCode: UInt16(code)) else { return }
            NSApp.postEvent(e, atStart: false)
        }
        if !began { post(.keyDown) }
        for _ in 0..<repeats { post(.keyDown, again: true) }
        if letGo { post(.keyUp) }
        try? await Task.sleep(for: .milliseconds(120 + repeats * 10))
    }

    /// Clicks a view, in its middle unless told where; `held` is how long the button stays down,
    /// and `count` is 2 for the second click of a double-click.
    static func click(_ view: NSView, at p: NSPoint? = nil, held: Duration = .zero, count: Int = 1) async {
        let place = p ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        view.scrollToVisible(NSRect(origin: place, size: .zero).insetBy(dx: -8, dy: -8))
        view.window?.layoutIfNeeded()
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: type, location: view.convert(place, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { return }
            // A button follows the mouse in a loop of its own, so the release has to be on its way already.
            if type == .leftMouseUp, held > .zero {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(held.components.attoseconds) / 1e18) { NSApp.postEvent(e, atStart: false) }
            } else {
                NSApp.postEvent(e, atStart: false)
            }
        }
        try? await Task.sleep(for: .milliseconds(150) + held)
    }

    /// A popover can have a field editor while its parent is still the key window.
    /// Send the press to the window that owns the control, with the release
    /// waiting for its tracking loop, as in the inspector's mouse checks.
    static func clickInPopover(_ control: NSControl) -> Bool {
        guard let window = control.window else { return false }
        window.layoutIfNeeded()
        let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        guard let hit = window.contentView?.superview?.hitTest(point),
              hit === control || hit === control.currentEditor() else { return false }
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return false }
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        return true
    }
}

/// Who has the keyboard, what a held key writes, and where the project's keys count.
extension MainWindowController {
    /// Brings a window to the front; keys only go to the app in front.
    func front(_ w: NSWindow?) async -> Bool {
        await until(3) {
            NSApp.activate(ignoringOtherApps: true)
            w?.makeKeyAndOrderFront(nil)
            return NSApp.isActive && NSApp.keyWindow === w
        }
    }

    func revisionNow() async -> Int { await runtime.editor.session?.revision ?? -1 }

    func testKeys(_ check: (String, Bool, String) -> Void) async throws {
        guard let first = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first else { return check("a clip for the keys", false, "") }
        guard await front(window) else { return check("the editor comes to the front for the keys", false, "active \(NSApp.isActive)") }
        timeline.select([first.id])
        _ = await until { self.lastPanelTarget == [first.id] }
        try await testClicks(check, first.id)
        try await testHeldKey(check, first.id)
        try await testHandOver(check)
        try await testTypedThenClicked(check, first.id)
        try await testGate(check, first)
        try await testPlanMenu(check)
        try await testEscape(check)
        try await testRefusedKey(check)
        try await testManyClips(check)
        timeline.select([])
    }

    /// B1: a click leaves the keyboard with the timeline, Tab moves it, Escape brings it back.
    private func testClicks(_ check: (String, Bool, String) -> Void, _ clip: EntityID) async throws {
        let frame = project?.settings.frameRate.frameDuration.seconds ?? 1.0 / 30
        func now() -> Double { runtime.player.currentTime.seconds }
        func leaves(_ name: String, _ view: NSView?, at p: NSPoint? = nil) async throws {
            guard let view else { return check("a click on \(name)", false, "not there") }
            _ = try await call("player.seek", ["time": .number(1)])
            await Hands.click(view, at: p)
            let kept = takesCommands() && !(window?.firstResponder is TakesKeys)
            await Hands.press("space")
            let plays = await until(3) { self.runtime.player.isPlaying }
            await Hands.press("space")
            _ = await until(3) { !self.runtime.player.isPlaying }
            _ = try await call("player.seek", ["time": .number(1)])
            _ = await until { abs(now() - 1) < frame / 2 }
            await Hands.press("right")
            let steps = await until { abs(now() - 1 - frame) < frame / 2 }
            check("after a click on \(name), Space plays and → steps a frame", kept && plays && steps, "timeline has the keyboard \(kept), plays \(plays), steps \(steps)")
        }
        if await currentProject()?.plan.isEmpty == true { _ = try await call("plan.add", ["what": .string("A card")]) }
        _ = await until { !self.planStrip.plan.rows.isEmpty }
        try await leaves("a panel's icon", rail.allSubviews.first { $0.accessibilityLabel() == "Color" })
        showTab("Color")
        let tile = inspector.gallery.tile(1)
        try await leaves("a look", inspector.gallery, at: NSPoint(x: tile.midX, y: tile.midY))
        go(to: .edit)
        await pause(0.2)
        if let first = planStrip.plan.rows.first {
            timeline.scrollView?.contentView.scroll(to: .zero)
            try await leaves("the plan strip", planStrip, at: NSPoint(x: planStrip.rect(of: first).midX, y: 20))
            check("the strip chooses its card in Plan", here == .edit && planPanel.open == first.card.id, here.title)
        } else { check("a card on the plan strip", false, "") }
        showTab("Color")
        inspector.showTab("Curves")
        try await leaves("the curve", inspector.curveEditor)
        inspector.showTab("Adjust")

        timeline.select([clip])
        _ = await until { self.lastPanelTarget == [clip] }
        try? await Task.sleep(for: .milliseconds(200))
        window?.makeFirstResponder(inspector.gallery)
        let from = inspector.gallery.cursor, before = now()
        await Hands.press("right")
        let moved = inspector.gallery.cursor != from && now() == before
        await Hands.press("escape")
        // Color has no timeline view. Check that the next arrow steps the film.
        let released = takesCommands() && !(window?.firstResponder is TakesKeys)
        await Hands.press("right")
        let stepped = await until { abs(now() - before - frame) < frame / 2 }
        check("with the looks focused → goes to the next one, and after Escape → steps a frame", moved && released && stepped, "look \(from) → \(inspector.gallery.cursor)")
    }

    /// B2 and S9: one held key and one typed value are one undo step each.
    private func testHeldKey(_ check: (String, Bool, String) -> Void, _ clip: EntityID) async throws {
        let row = inspector.allSubviews.compactMap { $0 as? CommitSlider }.first { $0.identifier?.rawValue == "exposure" }
        guard let slider = row, let field = slider.superview?.allSubviews.compactMap({ $0 as? ScrubNumberField }).first else { return check("the exposure slider", false, "") }
        func stored() async -> Double {
            guard let p = await currentProject(), let id = self.clip(p, clip)?.look else { return 0 }
            return p.looks.first { $0.id == id }?.exposure ?? 0
        }
        let start = await stored(), r0 = await revisionNow()
        window?.makeFirstResponder(slider)
        await Hands.press("right", repeats: 29)
        _ = await until { await self.revisionNow() > r0 }
        try? await Task.sleep(for: .milliseconds(300))
        let r1 = await revisionNow(), held = await stored()
        await Hands.press("cmd+z")
        let back = await until { await stored() == start && slider.doubleValue == start }
        check("→ held for 30 repeats on a slider is one change, and one ⌘Z takes it back", r1 == r0 + 1 && held > start && back, "revision \(r0) → \(r1), \(start) → \(held) → \(await stored())")

        window?.makeFirstResponder(slider)
        await Hands.press("home")
        _ = await until { await stored() == slider.minValue }
        let r2 = await revisionNow()
        await Hands.press("home")
        try? await Task.sleep(for: .milliseconds(300))
        let least = await stored(), r3 = await revisionNow()
        check("Home at the lowest value changes nothing", least == slider.minValue && r3 == r2, "\(least), revision \(r2) → \(r3)")
        await Hands.press("cmd+z")
        _ = await until { await stored() == start && slider.doubleValue == start }

        await typeNumber("20", in: field)
        await Hands.press("return")
        let set = await until { await stored() == 20 }
        _ = await until { slider.doubleValue == 20 }
        await Hands.press("cmd+z")
        let undone = await until { await stored() == start }
        check("after typing a value and Return, ⌘Z puts the value back", set && undone, "typed \(set), now \(await stored())")
        window?.makeFirstResponder(timeline)
    }

    private func testPlanMenu(_ check: (String, Bool, String) -> Void) async throws {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let projectItem = app.menuItem(for: #selector(AppDelegate.newProject(_:)))
        let cardItem = app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "ui.addCard" }
        go(to: .plan, tab: "Board")
        let board = planPlace.board
        let old = project?.plan.map(\.id) ?? []
        if let last = old.last { planPanel.show(card: last) }
        window?.makeFirstResponder(board)
        let bound = projectItem?.keyEquivalent.isEmpty == true && cardItem?.keyEquivalent == "n"
        let before = await steps()
        await Hands.press("cmd+n")
        let added = await until { self.project?.plan.count == old.count + 1 }
        let id = planPanel.open
        let once = await steps() == before + 1
        check("⌘N adds one card in Plan", bound && added && once && window?.attachedSheet == nil, "binding \(bound), added \(added), once \(once)")
        if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .cancel) }
        if added, let id, !old.isEmpty {
            window?.makeFirstResponder(board)
            await Hands.press("alt+cmd+left")
            let left = await until { self.project?.plan.firstIndex { $0.id == id } == old.count - 1 }
            await Hands.press("alt+cmd+right")
            let back = await until { self.project?.plan.last?.id == id }
            let moved = await steps() == before + 3
            check("⌥⌘ arrows move the selected shot once per press", left && back && moved, "left \(left), back \(back), two moves \(moved)")
        }
        await testNextCard(check)
        for place in [PlaceName.plan, .footage, .color, .share] {
            go(to: place)
            window?.makeFirstResponder(nil)
            let cuts = ["clip.remove", "ui.split", "clip.nudge", "ui.landing", "ui.snap"]
            let items = app.entries.filter { item in
                guard let entry = item.representedObject as? AppDelegate.Entry else { return false }
                return cuts.contains(entry.tool)
            }
            let live = items.filter { $0.target == nil ? self.validateMenuItem($0) : app.validateMenuItem($0) }
            check("editing menus stay dim in \(place.title)", items.count >= cuts.count && live.isEmpty, live.map(\.title).joined(separator: ", "))
        }
        go(to: .edit, tab: "Words")
        check("⌘N belongs to New Project again in Edit", projectItem?.keyEquivalent == "n" && cardItem?.keyEquivalent.isEmpty == true, "")
        let count = project?.plan.count
        wordsPanel.search.selectText(nil)
        let editor = wordsPanel.search.currentEditor() as? NSTextView
        editor?.insertText("shot", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typing = editor?.string == "shot"
        await Hands.press("cmd+n")
        let opened = await until { self.window?.attachedSheet != nil }
        check("⌘N while typing in Edit opens New Project", typing && opened && project?.plan.count == count, "typing \(typing), sheet \(opened)")
        if let panel = window?.attachedSheet as? NSSavePanel { panel.cancel(nil) }
        else if opened { await Hands.press("escape") }
        _ = await until { self.window?.attachedSheet == nil }
        _ = await front(window)
        go(to: .edit, tab: "Clip")
    }

    /// A fresh card takes the keyboard even when the key that made it is still down.
    private func testNextCard(_ check: (String, Bool, String) -> Void) async {
        func what() -> NSTextField? { planPanel.controls["card.what"] as? NSTextField }
        for (title, held) in [("Wide", false), ("Detail", true), ("", true)] {
            let from = title.isEmpty ? "the board" : "What"
            let name = "⌘N\(held ? " held" : "") from \(from) adds just the next card"
            guard let old = project?.plan, let index = old.firstIndex(where: { $0.id == planPanel.open }) else {
                return check(name, false, "no card selected")
            }
            if title.isEmpty {
                window?.makeFirstResponder(planPlace.board)
                guard window?.firstResponder === planPlace.board else { return check(name, false, "board has no focus") }
            } else {
                what()?.selectText(nil)
                guard let editor = what()?.currentEditor() as? NSTextView else { return check(name, false, "no editor") }
                editor.insertText(title + "abc", replacementRange: editor.selectedRange())
                await Hands.press("delete", repeats: 2)
                check("held Delete removes three letters in What", editor.string == title, editor.string)
            }
            await Hands.press("cmd+n", letGo: !held)
            let ready = await until {
                self.planPanel.open != old[index].id && what()?.currentEditor() != nil
            }
            if held {
                await Hands.press("cmd+n", repeats: 1, began: true, letGo: false)
                await Hands.press("cmd+n", repeats: 3, began: true)
            }
            let cards = await currentProject()?.plan ?? []
            let saved = cards.indices.contains(index) && cards[index].id == old[index].id
                && cards[index].what == (title.isEmpty ? old[index].what : title)
            let next = cards.count == old.count + 1 && cards[index + 1].id == planPanel.open && cards[index + 1].what.isEmpty
            check(name, ready && saved && next && window?.attachedSheet == nil, "focus \(ready), saved \(saved), \(old.count) → \(cards.count)")
            if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .cancel) }
        }
    }

    /// B3: the project's keys count in the editor alone, with nothing over it and nobody typing.
    private func testGate(_ check: (String, Bool, String) -> Void, _ first: Clip) async throws {
        go(to: .edit, tab: "Clip")
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let middle = first.start + Time(seconds: first.duration.seconds / 2)
        func aim() async throws {
            timeline.select([first.id])
            _ = try await call("player.seek", ["time": .number(middle.seconds)])
            _ = await until { abs(self.timeline.playhead.seconds - middle.seconds) < 0.05 }
        }
        func still(_ place: String, ready: Bool) async throws {
            try await aim()
            let before = await revisionNow()
            await Hands.press("cmd+b")
            await Hands.press("cmd+d")
            try? await Task.sleep(for: .milliseconds(250))
            let after = await revisionNow()
            check("⌘B and ⌘D change nothing \(place)", ready && before == after, "there \(ready), revision \(before) → \(after)")
        }
        let windows: [(String, () -> NSWindow?)] = [
            ("from Settings", { app.showSettings(nil); return app.settingsWindow?.window }),
            ("from Keyboard Shortcuts", { app.showShortcuts(nil); return app.shortcutsWindow?.window }),
        ]
        for (name, open) in windows {
            let w = open()
            try await still(name, ready: await front(w))
            w?.close()
        }
        _ = await front(window)
        app.showHistory(nil)
        try await still("from History", ready: await until { self.historyList.window?.isKeyWindow == true })
        historyPopup.close()
        _ = await front(window)
        app.saveExportPreset(nil)
        _ = await until { self.window?.attachedSheet != nil }
        let keySheet = await front(window?.attachedSheet)
        let sheet = keySheet && window?.attachedSheet?.isKeyWindow == true
        try await still("under a sheet", ready: sheet)
        if let s = window?.attachedSheet { window?.endSheet(s, returnCode: .cancel) }
        _ = await until { self.window?.attachedSheet == nil }

        _ = await front(window)
        try await aim()
        askForComment()
        try await still("while a comment is written", ready: await until { CommentPopover.isShown })
        CommentPopover.closeActive()
        _ = await until { !CommentPopover.isShown }

        _ = await front(window)
        if let t = await currentProject()?.tracks.first {
            timeline.beginInlineRename(of: t)
            try await still("in a rename field", ready: InlineRename.current?.field.currentEditor() != nil)
            InlineRename.current?.cancel()
        }
        try await aim()
        let before = await revisionNow()
        await Hands.press("cmd+b")
        let split = await until { await self.revisionNow() == before + 1 }
        await Hands.press("cmd+z")
        _ = await until { await self.revisionNow() == before + 2 }
        check("⌘B on the timeline splits the clip", split, "")
    }

    /// ⌘W closes the project and stays; while an export runs it asks first.
    func testClosing(_ check: (String, Bool, String) -> Void) async {
        guard let url = await runtime.editor.session?.url, await front(window) else { return check("the editor comes to the front for ⌘W", false, "") }
        window?.makeFirstResponder(timeline)
        let job = await runtime.jobs.start("export") { _ in
            try await Task.sleep(for: .seconds(60))
            return .null
        }
        func answer(_ i: Int) -> Bool {
            let buttons = window?.attachedSheet?.contentView?.allSubviews.compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty && !$0.isHidden } ?? []
            let titles = [["Keep the Project Open"], ["Stop and Close"]][i]
            guard let b = buttons.first(where: { titles.contains($0.title) }) else { return false }
            b.performClick(nil)
            return true
        }
        await Hands.press("cmd+w")
        let asked = await until { self.window?.attachedSheet != nil }
        let kept = answer(0)
        _ = await until { self.window?.attachedSheet == nil }
        let running = (try? await runtime.jobs.info(job).state) == .running
        let open = project != nil && running
        check("⌘W during an export asks, and the project can stay open", asked && kept && open, "asked \(asked), still open \(open)")

        _ = await front(window)
        await Hands.press("cmd+w")
        _ = await until { self.window?.attachedSheet != nil }
        let stop = answer(1)
        let closed = await until(8) { self.project == nil }
        let stopped = (try? await runtime.jobs.info(job).state) == .cancelled
        check("Stop and Close ends the export and closes the project", stop && closed && stopped, "closed \(closed), export stopped \(stopped)")

        _ = try? await call("project.open", ["path": .string(url.path)])
        _ = await until { self.project != nil }
        _ = await front(window)
        showTab("Clip")
        window?.contentView?.layoutSubtreeIfNeeded()
        let overlay = playerView.overlay
        let clip = project?.tracks.first(where: { $0.kind == .main })?.clips.first
        var ready = false
        if let clip {
            await runtime.player.seek(clip.start)
            timeline.select([clip.id])
            ready = await until(5) {
                self.timeline.playhead == clip.start && overlay.clip?.id == clip.id && overlay.rotateHandlePoint != nil
            }
        }
        check("The reopened clip has its rotation handle at the playhead", ready,
              "wanted \(String(describing: clip?.id)) at \(clip?.start.seconds ?? -1), got \(String(describing: overlay.clip?.id)) at \(timeline.playhead.seconds)")
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: overlay.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        if ready, let handle = overlay.rotateHandlePoint {
            overlay.mouseDown(with: event(.leftMouseDown, handle))
            overlay.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: handle.x + 30, y: handle.y + 15)))
        }
        let held = overlay.drag?.command != nil
        await Hands.press("cmd+w")
        let gone = await until { self.project == nil }
        check("Closing the film gives up a held rotation and its preview", held && gone && overlay.drag == nil && !previewShown,
              "held \(held), closed \(gone), drag left \(overlay.drag != nil), preview left \(previewShown)")
        overlay.mouseUp(with: event(.leftMouseUp, .zero))
        check("⌘W on the editor closes the project and keeps the window", gone && window?.isVisible == true, "project closed \(gone), window there \(window?.isVisible == true)")
        try? await runtime.jobs.cancel(job)
    }
}
