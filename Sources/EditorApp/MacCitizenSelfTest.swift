import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on menus, undo by name, ⌘Z and ⌘W, VoiceOver, renames
/// in place and window frames. Keys and clicks are in `KeysSelfTest.swift`.
extension MainWindowController {
    func testMacCitizen(_ check: (String, Bool, String) -> Void) async throws {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        check("Source and look names trim spaces and reject blank answers",
              Sheets.name(" \t\n") == nil && Sheets.name("") == nil && Sheets.name("  Night sky  ") == "Night sky", "")
        let menu = timelineBar.insertMenu()
        check("The T button offers Text and all five shapes", menu.items.map(\.title) == ["Text", "Rectangle", "Ellipse", "Line", "Arrow", "Triangle"]
              && menu.items.first?.keyEquivalent == "t" && timelineBar.insert.window === window, "")
        let states = ["Snapping": timelineSettings.snapping, "Loop": runtime.player.loop != nil, "Pointer": timeline.tool == .select,
                      "Blade": timeline.tool == .blade, "Library": here == .edit && editPlace.showsLibrary, "Inspector": here == .edit && editPlace.showsInspector]
        let marked = states.allSatisfy { name, on in
            guard let item = app.entries.first(where: { ($0.representedObject as? AppDelegate.Entry)?.title == name }),
                  let menu = item.menu, menu.delegate === app else { return false }
            item.state = on ? .off : .on
            app.menuNeedsUpdate(menu)
            return item.state == (on ? .on : .off)
        }
        check("Playback, Timeline and View check the current switches when opened", marked, "")
        // 1. Real key equivalents for ⌘/⌃/⌥ bindings; single keys are shown the same way.
        let splitItem = app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "ui.split" }
        check(
            "menu: real keyEquivalent on ⌘B split item with clean title",
            splitItem?.keyEquivalent == "b"
                && splitItem?.keyEquivalentModifierMask == .command
                && splitItem?.title == "Split at Playhead",
            "title=\(splitItem?.title ?? "nil"), key=\(splitItem?.keyEquivalent ?? "nil"), mods=\(String(describing: splitItem?.keyEquivalentModifierMask))"
        )
        let markerItem = app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "marker.add" }
        check(
            "menu: a single key is the item's own, in the key column",
            markerItem?.keyEquivalent == "m" && markerItem?.keyEquivalentModifierMask == [],
            "keyEq='\(markerItem?.keyEquivalent ?? "nil")'"
        )

        // Live keymap change immediately updates menu equivalents and tooltips.
        _ = try await call("keymap.set", [
            "key": .string("ctrl+k"),
            "tool": .string("ui.split"),
        ])
        _ = try await call("keymap.set", ["key": .string("cmd+b")])
        let updatedSplit = await until(2) {
            splitItem?.keyEquivalent == "k" && splitItem?.keyEquivalentModifierMask == .control
        }
        let splitTip = timelineBar.allSubviews.compactMap { $0 as? SoftButton }
            .first { $0.toolTip?.hasPrefix("Split at the playhead") == true }?.toolTip ?? ""
        check(
            "keymap change updates menus and tooltips live",
            updatedSplit && splitTip.contains("⌃K"),
            "keyEq=\(splitItem?.keyEquivalent ?? ""), tip=\(splitTip)"
        )
        // The person's own key goes before a menu item's.
        _ = try await call("keymap.set", ["key": .string("cmd+n"), "tool": .string("marker.add"), "args": .object(["time": .string("$playhead")])])
        let newItem = app.menuItem(for: #selector(AppDelegate.newProject(_:)))
        let gaveUp = await until(2) { newItem?.keyEquivalent == "" }
        check("a key bound by the person is taken from the menu item that had it", gaveUp, "New Project '\(newItem?.keyEquivalent ?? "nil")'")
        let refused = (try? await call("keymap.set", ["key": .string("cmd+q"), "tool": .string("marker.add")])) == nil
        check("⌘Q cannot be bound to anything else", refused, "")
        _ = try await call("keymap.reset", [:])
        _ = await until(2) {
            splitItem?.keyEquivalent == "b" && splitItem?.keyEquivalentModifierMask == .command && newItem?.keyEquivalent == "n"
        }

        try await testSettings(app, check)
        _ = await front(window)
        try await testKeysComeBack(check)
        try await testMessages(app, check)
        try await testMenus(app, check)
        try await testKeyRules(app, check)
        try await testHeldAndToggled(app, check)
        try await testTypedValues(app, check)
        try await testWordsForPeople(app, check)
        try await testDrafts(app, check)
        try await testLooks(app, check)

        // 2. Undo by name: person edit and agent run.
        _ = try await call("marker.add", ["time": .number(1.5), "name": .string("NamedUndo")])
        _ = await until { self.undoMenuTitle == "Undo add marker" }
        let personUndoValid = app.undoMenuItem.map { self.validateMenuItem($0) } ?? false
        check(
            "undo by name: person edit updates Edit menu and timeline tooltip",
            personUndoValid
                && app.undoMenuItem?.title == "Undo add marker"
                && timelineBar.undoButton.toolTip?.hasPrefix("Undo add marker") == true,
            "menu='\(app.undoMenuItem?.title ?? "")', tip='\(timelineBar.undoButton.toolTip ?? "")'"
        )

        let claude = EditContext(author: Author(kind: .agent, name: "Claude", id: "claude-selftest"))
        try await EditContext.$current.withValue(claude) {
            _ = try await call("edit.begin", ["title": .string("grade footage")])
            _ = try await call("marker.add", ["time": .number(2.5), "name": .string("AgentMark")])
        }
        _ = await until { self.undoMenuTitle == "Undo Claude: grade footage" }
        _ = app.undoMenuItem.map { self.validateMenuItem($0) }
        check(
            "undo by name: agent run names agent and title",
            app.undoMenuItem?.title == "Undo Claude: grade footage"
                && timelineBar.undoButton.toolTip?.hasPrefix("Undo Claude: grade footage") == true,
            "menu='\(app.undoMenuItem?.title ?? "")', tip='\(timelineBar.undoButton.toolTip ?? "")'"
        )

        // 3. ⌘Z in a text field undoes typing (never the project); outside undoes the edit.
        showTab("Words")
        guard await front(window) else { return check("the editor comes to the front", false, "") }
        let field = wordsPanel.search
        field.stringValue = "hello"
        field.selectText(nil)
        if let editor = field.currentEditor() as? NSTextView {
            editor.allowsUndo = true
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(NSRange(location: 5, length: 0))
            editor.insertText(" world", replacementRange: NSRange(location: 5, length: 0))
            editor.breakUndoCoalescing()
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        let revBeforeTextUndo = await runtime.editor.session?.revision ?? -1
        await Hands.press("cmd+z")
        try? await Task.sleep(nanoseconds: 150_000_000)
        let textAfterUndo = field.currentEditor()?.string ?? field.stringValue
        let revAfterTextUndo = await runtime.editor.session?.revision ?? -1
        check(
            "⌘Z in a text field undoes typing without touching the project",
            textAfterUndo == "hello" && revAfterTextUndo == revBeforeTextUndo,
            "text='\(textAfterUndo)', rev \(revBeforeTextUndo)->\(revAfterTextUndo)"
        )

        window?.makeFirstResponder(timeline)
        await Hands.press("cmd+z")
        let undoneProject = await until(2) { (await self.runtime.editor.session?.revision ?? -1) > revBeforeTextUndo && self.undoMenuTitle == "Undo add marker" }
        check(
            "⌘Z outside a text field undoes the project edit",
            undoneProject,
            "undone=\(undoneProject), nextUndo='\(undoMenuTitle)', active \(NSApp.isActive), key window \(window?.isKeyWindow == true), \(window?.firstResponder.map { "\(type(of: $0))" } ?? "nothing") has the keyboard, \(message?.0 ?? "no message")"
        )
        // Undo the marker we added so scratch state stays clean.
        await Hands.press("cmd+z")
        _ = await until(2) { self.project?.markers.contains(where: { $0.name == "NamedUndo" }) == false }

        // 4. ⌘W closes a secondary window while keeping the main window and project open.
        app.showShortcuts(nil)
        let scWin = app.shortcutsWindow?.window
        _ = await front(scWin)
        let scWasVisible = scWin?.isVisible == true
        let scAuxiliary = scWin?.collectionBehavior.contains(.fullScreenAuxiliary) == true
        let scIsolated = scWin?.isRestorable == false
        await Hands.press("cmd+w")
        let scClosed = await until(2) { scWin?.isVisible == false }
        _ = await front(window)
        check(
            "⌘W closes a secondary window without closing the project",
            scWasVisible && scClosed && self.window?.isVisible == true && self.project != nil,
            "wasVisible=\(scWasVisible), closed=\(scClosed), project=\(project != nil)"
        )
        check(
            "secondary window supports full-screen auxiliary and isolates saved state under BOMBILLA_HOME",
            scAuxiliary && scIsolated,
            "auxiliary=\(scAuxiliary), isRestorable=\(scWin?.isRestorable ?? true)"
        )

        // 5. Clicks, held keys and where the project's keys count.
        try await testKeys(check)

        // 6. VoiceOver exposure for timeline tracks/clips and media rows.
        let trackElements = (timeline.accessibilityChildren() as? [NSAccessibilityElement]) ?? []
        let firstTrackChildren = (trackElements.first?.accessibilityChildren() as? [NSAccessibilityElement]) ?? []
        let hasCheckboxes = firstTrackChildren.contains { $0.accessibilityRole() == .checkBox }
        let hasClipSummary = firstTrackChildren.contains {
            $0.accessibilityRole() == .button
                && ($0.accessibilityLabel()?.contains("starts at") == true)
                && ($0.accessibilityLabel()?.contains("length") == true)
        }
        check(
            "VoiceOver: timeline exposes tracks, lock/mute/hide checkboxes and clips",
            !trackElements.isEmpty && hasCheckboxes && hasClipSummary,
            "tracks=\(trackElements.count), checkboxes=\(hasCheckboxes), clips=\(hasClipSummary)"
        )

        let current = HistoryRow(.init(revision: revision, op: "apply", at: "", agent: nil, what: "Edit"), isNow: true) { _ in }
        check("VoiceOver offers no way back to the current revision", current.accessibilityHelp() == nil && !current.accessibilityPerformPress()
              && !current.isAccessibilitySelectorAllowed(#selector(HistoryRow.accessibilityPerformPress))
              && current.back.action == nil && !current.back.isEnabled, "")

        // VoiceOver keeps what it was given: pressed twice, the same Lock locks and unlocks.
        if let lock = firstTrackChildren.first(where: { $0.accessibilityLabel()?.hasPrefix("Lock ") == true }), let t = timeline.rows.first(where: { $0.track.id != timeline.ids.overlay && $0.track.id != timeline.ids.sound })?.track.id {
            func locked() -> Bool? { project?.tracks.first { $0.id == t }?.locked }
            _ = lock.accessibilityPerformPress()
            let on = await until { locked() == true && (lock.accessibilityValue() as? NSNumber)?.boolValue == true }
            _ = lock.accessibilityPerformPress()
            let off = await until { locked() == false }
            let again = (timeline.accessibilityChildren()?.first as? NSAccessibilityElement)?.accessibilityChildren()?.contains { ($0 as AnyObject) === lock } == true
            check("VoiceOver: one Lock element pressed twice locks and unlocks", on && off && again, "locked \(on), unlocked \(off), same element \(again)")
        }

        showTab("Media")
        try? await Task.sleep(nanoseconds: 150_000_000)
        let tile = mediaPanel.allSubviews.compactMap { $0 as? FootageTile }.first { $0.item.length > 0 }
        let mediaRowLabel = tile?.accessibilityLabel() ?? ""
        check(
            "VoiceOver: media rows expose name and length",
            tile != nil && mediaRowLabel.contains(tile!.item.name) && mediaRowLabel.contains("length"),
            "label='\(mediaRowLabel)'"
        )

        // 7. In-place track rename (Escape cancels, Return commits) and Comment popover.
        if let firstTrack = project?.tracks.first {
            let oldName = firstTrack.name
            timeline.beginInlineRename(of: firstTrack)
            let renameOpened = InlineRename.current != nil
            InlineRename.current?.setText("Cancelled Name")
            InlineRename.current?.cancel()
            try? await Task.sleep(nanoseconds: 100_000_000)
            let escapeKeptOld = project?.tracks.first?.name == oldName

            timeline.beginInlineRename(of: firstTrack)
            InlineRename.current?.setText("Camera A")
            InlineRename.current?.commit()
            let renamed = await until(2) { self.project?.tracks.first?.name == "Camera A" }
            if renamed {
                _ = try? await call("track.set", ["id": .string(firstTrack.id.raw), "name": .string(oldName)])
                _ = await until(2) { self.project?.tracks.first?.name == oldName }
            }
            check(
                "in-place track rename commits and Escape cancels",
                renameOpened && escapeKeptOld && renamed,
                "opened=\(renameOpened), escapeKeptOld=\(escapeKeptOld), renamed=\(renamed)"
            )
        }

        askForComment()
        let popoverShown = CommentPopover.isShown
        CommentPopover.closeActive()
        check("comment opens a popover at the playhead", popoverShown, "")

        // 8. Secondary window frame persistence writes into settings.directory/window-frames.json.
        app.showSettings(nil)
        if let sw = app.settingsWindow?.window {
            var f = sw.frame
            f.origin.x += 12
            sw.setFrame(f, display: false)
            sw.close()
        }
        let framesFile = runtime.editor.settings.directory.appendingPathComponent("window-frames.json")
        check(
            "secondary window frame saved inside BOMBILLA_HOME",
            FileManager.default.fileExists(atPath: framesFile.path),
            framesFile.path
        )
    }

    /// Checks menu item disabled states when no project is open.
    func testNoProjectMenus(_ check: (String, Bool, String) -> Void) async {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        _ = await until(2) { self.project == nil }
        _ = await front(window)
        let prior = message?.1
        press(16, "y", .command)
        press(6, "z", .command)
        app.showHistory(nil)
        try? await Task.sleep(for: .milliseconds(150))
        check("History stays closed on Welcome", !historyPopup.isShown, "")
        historyPopup.close()
        check("Undo on Welcome leaves the window quiet", !keyCounts("history.undo") && message?.1 == prior, message?.0 ?? "")
        let places = app.entries.filter { item in
            guard let e = item.representedObject as? AppDelegate.Entry else { return false }
            return e.tool == "ui.place" && e.args?["library"] == nil && e.args?["inspector"] == nil
        }
        let keys = places.filter { app.validateMenuItem($0) && $0.keyEquivalentModifierMask == .command }.map(\.keyEquivalent)
        check("only Color waits for a project among ⌘1 to ⌘5", keys == ["1", "2", "3", "5"], keys.joined(separator: ", "))
        let exportDisabled = app.menuItem(for: #selector(AppDelegate.exportFile(_:))).map { !app.validateMenuItem($0) } ?? false
        let closeProjectDisabled = app.menuItem(for: #selector(AppDelegate.closeProject(_:))).map { !app.validateMenuItem($0) } ?? false
        let splitDisabled = app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "ui.split" }
            .map { !app.validateMenuItem($0) } ?? false
        let undoDisabled = app.undoMenuItem.map { !self.validateMenuItem($0) } ?? false
        let newEnabled = app.menuItem(for: #selector(AppDelegate.newProject(_:))).map { app.validateMenuItem($0) } ?? false
        let openEnabled = app.menuItem(for: #selector(AppDelegate.openProject(_:))).map { app.validateMenuItem($0) } ?? false
        check(
            "menus disable project actions with no open project",
            exportDisabled && closeProjectDisabled && splitDisabled && undoDisabled && newEnabled && openEnabled,
            "export=\(!exportDisabled), closeProject=\(!closeProjectDisabled), split=\(!splitDisabled), undo=\(!undoDisabled), new=\(newEnabled), open=\(openEnabled)"
        )
    }

    #if DEBUG
    /// Debug-only helper to stage UI states (sheet, inline rename, focus ring)
    /// so `mac drive` can photograph them on the sample project.
    func debugStageTools() -> [Tool] {
        let w = AppBox(value: self)
        return [
            Tool("ui.stage", .manage, "Debug-only: stage a sheet, inline rename or focus ring for visual inspection.", [
                Parameter("what", .oneOf(["exportPreset", "otherMacs", "renameTrack", "focusSlider", "focusButton", "focusTile", "focusCard", "focusRail", "contrast", "keysPicked", "keysFocused", "keysSearch", "settingsSearch", "addKey", "shortcutsPicked", "shortcutsFocused", "shortcutsSearch", "mediaSearch", "narrowLibrary", "ticks", "ticksSmall", "ticksLarge", "ticksHeld", "clear"]), "State to show", required: true),
            ]) { _, args in
                let what = try args.requiredString("what")
                return await MainActor.run {
                    let mw = w.value
                    // Only the app in front shows where the keyboard is.
                    NSApp.activate(ignoringOtherApps: true)
                    mw.window?.makeKeyAndOrderFront(nil)
                    switch what {
                    case "exportPreset":
                        (NSApp.delegate as? AppDelegate)?.saveExportPreset(nil)
                    case "otherMacs":
                        (NSApp.delegate as? AppDelegate)?.otherMacs(nil)
                    case "renameTrack":
                        if let t = mw.project?.tracks.first { mw.timeline.beginInlineRename(of: t) }
                    case "focusSlider":
                        mw.showTab("Color")
                        let views: [NSView] = [mw.inspector] + mw.inspector.allSubviews
                            .compactMap { $0 as? NSTabView }
                            .flatMap { $0.tabViewItems.compactMap(\.view) }
                        if let s = views.flatMap({ [$0] + $0.allSubviews }).compactMap({ $0 as? CommitSlider }).first(where: { $0.identifier?.rawValue == "exposure" }) {
                            mw.window?.makeFirstResponder(s)
                            s.needsDisplay = true
                        }
                    case "focusTile":
                        let grid = mw.mediaPanel.full?.grid ?? mw.mediaPanel.browser.grid
                        if let first = grid.items.first { grid.picked = [first.id] }
                        mw.window?.makeFirstResponder(grid)
                    case "focusCard":
                        mw.window?.makeFirstResponder(mw.planPlace.board)
                    case "focusRail":
                        mw.window?.makeFirstResponder(mw.rail)
                    case "focusButton":
                        mw.window?.makeFirstResponder(mw.exportButton)
                        mw.exportButton.needsDisplay = true
                    case "contrast":
                        Accessibility.staged.toggle()
                        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
                    case "keysPicked", "keysFocused", "keysSearch", "settingsSearch", "addKey", "shortcutsPicked", "shortcutsFocused", "shortcutsSearch":
                        mw.stageList(what)
                    case "mediaSearch":
                        mw.showTab("Media")
                        mw.window?.makeFirstResponder(mw.mediaPanel.browser.search)
                    case "narrowLibrary":
                        mw.stageNarrowLibrary()
                        mw.go(to: .edit, tab: "Comments")
                    case "ticks", "ticksSmall", "ticksLarge", "ticksHeld":
                        mw.stageTicks(size: what == "ticksSmall" ? 96 : what == "ticksLarge" ? 320 : 200, held: what == "ticksHeld")
                    case "clear":
                        InlineRename.current?.cancel()
                        CommentPopover.closeActive()
                        if let sheet = mw.window?.attachedSheet { mw.window?.endSheet(sheet, returnCode: .cancel) }
                        mw.window?.makeFirstResponder(mw.timeline)
                    default: break
                    }
                    return .object(["staged": .string(what)])
                }
            },
        ]
    }
    #endif
}
