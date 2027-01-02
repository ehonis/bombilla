import AppKit
import EditorCore
import EditorKit

/// The self-test's part on the menu bar: words, keys, the panels of a place, ⌘F, ⌘S and the picture's own menu.
extension MainWindowController {
    func testMenus(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        _ = await front(window)
        go(to: .edit, tab: "Clip")
        func item(_ tool: String, _ args: JSONValue? = nil) -> NSMenuItem? {
            app.entries.first { ($0.representedObject as? AppDelegate.Entry).map { $0.tool == tool && (args == nil || $0.args == args) } == true }
        }
        func typed(_ s: String) -> Bool { (window?.firstResponder as? NSTextView)?.string == s }

        // Words.
        let small = ["a", "and", "at", "from", "in", "of", "on", "or", "the", "to", "with"]
        let odd = app.menuItems.filter { !$0.isSeparatorItem && !$0.isHidden && $0 !== app.undoMenuItem && $0 !== app.redoMenuItem }.map(\.title).filter { title in
            title.split(separator: " ").enumerated().contains { i, w in w.first?.isLowercase == true && (i == 0 || !small.contains(String(w))) }
        }
        check("every menu item is in title case", odd.isEmpty, odd.joined(separator: ", "))
        let reveal = app.menuItems.map(\.title).filter { $0.contains("Finder") }
        check("the menus say Show in Finder", reveal == ["Show Project in Finder"], reveal.joined(separator: ", "))

        // Single keys.
        let marker = item("marker.add")
        check("a single key stands in the menu's key column", marker?.keyEquivalent == "m" && marker?.keyEquivalentModifierMask == [] && marker?.attributedTitle == nil, "\(marker?.keyEquivalent ?? "nil")")
        go(to: .edit, tab: "Media")
        let r0 = await revisionNow()
        window?.makeFirstResponder(mediaPanel.browser.search)
        for key in ["m", "space", "g"] { await Hands.press(key) }
        let landing = timelineSettings.landing
        check("a single key typed in a search field is text and runs no menu item", typed("m g") && !runtime.player.isPlaying && revision == r0, (window?.firstResponder as? NSTextView)?.string ?? "no text")
        await Hands.press("escape")

        // Make Room and Overwrite.
        let room = item("ui.landing", .object(["mode": .string("makeRoom")])), over = item("ui.landing", .object(["mode": .string("overwrite")]))
        func asked() -> String {
            if let menu = room?.menu { app.menuNeedsUpdate(menu) }
            return [room, over].map { "\($0?.title ?? "none")\($0?.state == .on ? " ✓" : "")\($0?.keyEquivalent == "g" ? " G" : "")" }.joined(separator: ", ")
        }
        _ = try await call("ui.landing", ["mode": .string("makeRoom")])
        let one = asked()
        if let over { app.runEntry(over) }
        _ = await until { self.timelineSettings.landing == .overwrite }
        let two = asked()
        check("Make Room and Overwrite are two items, the one in use checked and G on the other", one == "Make Room ✓, Overwrite G" && two == "Make Room G, Overwrite ✓", "\(one); \(two)")
        _ = try await call("ui.landing", ["mode": .string(landing.rawValue)])

        // Cards.
        func cards() -> [Bool] { ["ui.addCard", "ui.moveCard"].map { item($0)?.isHidden == false } }
        let inEdit = cards()
        var elsewhere: [Bool] = []
        for place in [PlaceName.footage, .share] { go(to: place); elsewhere += cards() }
        go(to: .plan)
        let inPlan = cards()
        go(to: .edit)
        check("the card items are in Plan and not in Edit, Footage or Share", inEdit == [false, false] && !elsewhere.contains(true) && inPlan == [true, true], "\(inEdit), \(elsewhere), \(inPlan)")

        // Panels.
        func panels() -> String { app.panelItems.filter { !$0.isHidden }.map { "\($0.keyEquivalent) \($0.title)" }.joined(separator: ", ") }
        var said: [String] = []
        for place in PlaceName.allCases { go(to: place); said.append(panels()) }
        check("the panels are numbered as they stand on screen in each place",
              said == ["1 Board, 2 On the Day, 3 Agent Notes", "", "1 Media, 2 Words, 3 Comments, 4 Clip, 5 Effects", "1 Grade, 2 Accent", "1 Export, 2 Post, 3 Queue, 4 Sent, 5 Accounts"], said.joined(separator: " | "))
        go(to: .edit, tab: "Media")
        await Hands.press("alt+cmd+4")
        let clip = editPlace.tab
        await Hands.press("alt+cmd+2")
        let words = editPlace.tab
        go(to: .color, tab: "Grade")
        await Hands.press("alt+cmd+2")
        check("⌥⌘ and a number open that panel", clip == "Clip" && words == "Words" && here == .color && colorPlace.tab == "Accent", "\(clip), \(words), \(colorPlace.tab)")
        go(to: .edit, tab: "Clip")
        let tips = editPlace.view.allSubviews.compactMap { $0 as? SoftTabs }.flatMap { t in (0..<t.segmentCount).compactMap(t.tip) }
        check("the tabs say their keys", tips.contains("Media (⌥⌘1)") && tips.contains("Clip (⌥⌘4)") && tips.count == 5, tips.joined(separator: ", "))

        try await testSearchKeys(app, check)
        try await testPictureMenu(app, check)
        try await testRecentFilms(app, check)
    }

    private func testSearchKeys(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        func focused() -> NSSearchField? { (window?.firstResponder as? NSTextView)?.delegate as? NSSearchField }
        func who() -> String { window?.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nothing" }
        let library = editPlace.showsLibrary
        go(to: .edit, tab: "Comments")
        if editPlace.showsLibrary { toggleLibrary(nil) }
        _ = await until { !self.editPlace.showsLibrary }
        window?.makeFirstResponder(timeline)
        await Hands.press("cmd+f")
        check("⌘F in Edit opens Media and goes to its search", focused() === mediaPanel.browser.search && editPlace.showsLibrary && editPlace.library.tab == "Media", who())
        for key in ["z", "q"] { await Hands.press(key) }
        let none = mediaPanel.browser.search.stringValue == "zq" && mediaPanel.browser.grid.items.isEmpty
        await Hands.press("escape")
        check("Escape ends the search, lists everything and gives the list the keyboard",
              none && mediaPanel.browser.search.stringValue.isEmpty && !mediaPanel.browser.grid.items.isEmpty && window?.firstResponder === mediaPanel.browser.grid, "found nothing \(none), \(who())")
        // As a keyboard sends it, and with the letter left small, as some programs do.
        func event(small: Bool) -> NSEvent? {
            if small {
                return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                        context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)
            }
            let c = CGEvent(keyboardEventSource: nil, virtualKey: 3, keyDown: true)
            c?.flags = [.maskCommand, .maskShift]
            return c.flatMap(NSEvent.init(cgEvent:))
        }
        for small in [false, true] {
            _ = await front(window)
            window?.makeFirstResponder(timeline)
            event(small: small).map(NSApp.sendEvent)
            let full = await until(3) { self.fullPicture?.isVisible == true }
            await Hands.press("escape")
            let closed = await until(3) { self.fullPicture == nil }
            check("⇧⌘F is still the full-screen picture" + (small ? ", also with a small f" : ""), full && closed, "opened \(full), closed \(closed), \(who())")
        }
        go(to: .footage)
        await Hands.press("cmd+f")
        check("⌘F in Footage goes to its search", focused() === footagePlace.card.browser.search, who())
        await Hands.press("escape")
        go(to: .color)
        let find = app.menuItem(for: #selector(find(_:)))
        check("Find is off where there is nothing to search", find.map { !app.enabled($0) } == true, "")
        app.showSettings(keys: true)
        if let settings = app.settingsWindow, await front(settings.window) {
            settings.window?.makeFirstResponder(settings.keysTable)
            await Hands.press("cmd+f")
            let there = (settings.window?.firstResponder as? NSTextView)?.delegate === settings.keyFilter
            await Hands.press("z")
            await Hands.press("escape")
            check("⌘F works in Settings, and Escape goes back to its list", there && settings.keyFilter.stringValue.isEmpty && settings.window?.firstResponder === settings.keysTable, "\(there)")
            settings.close()
        } else { check("Settings for ⌘F", false, "") }
        _ = await front(window)

        // ⌘S, in the middle of a value.
        go(to: .edit, tab: "Effects")
        if let clip = project?.tracks.first?.clips.first {
            timeline.select([clip.id])
            _ = try await call("player.seek", ["time": .number(clip.start.seconds + 0.1)])
            _ = await until { self.lastPanelTarget == [clip.id] }
            let field = effectsPanel.allSubviews.compactMap { $0 as? ScrubNumberField }.first { $0.accessibilityLabel() == "Scale value" }
            if let field {
                window?.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
                for key in ["8", "0"] { await Hands.press(key) }
                show("-")
                await Hands.press("cmd+s")
                let set = await until { self.project?.tracks.first?.clips.first?.transform.scale == 0.8 && self.message?.0 != "-" }
                check("⌘S sets the number being typed and says it is saved", set && message?.0 == "Saved automatically" && window?.firstResponder === timeline, "set \(set), \(message?.0 ?? ""), \(who())")
                await Hands.press("cmd+z")
                _ = await until { self.project?.tracks.first?.clips.first?.transform.scale == clip.transform.scale }
            } else { check("the Scale field", false, "") }
        }
        if editPlace.showsLibrary != library { toggleLibrary(nil) }
        let card = EntityID("save_card")
        await perform([AddCard(what: "Lake", id: card)], in: openSession)
        go(to: .plan)
        planPanel.show(card: card, reveal: false)
        func what() -> String { project?.plan.first { $0.id == card }?.what ?? "" }
        _ = await until { what() == "Lake" }
        let text = planPanel.allSubviews.first { ($0 as? NSTextView)?.string == "Lake" || ($0 as? NSTextField)?.stringValue == "Lake" && ($0 as? NSTextField)?.isEditable == true }
        if let text {
            window?.makeFirstResponder(text)
            (window?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 4, length: 0))
            await Hands.press("z")
            await Hands.press("cmd+s")
            let set = await until { what() == "Lakez" }
            await Hands.press("q")
            check("⌘S sets a card's text, and typing goes on where it was", set && (window?.firstResponder as? NSTextView)?.string == "Lakezq", "\(what()), \((window?.firstResponder as? NSTextView)?.string ?? who())")
            window?.makeFirstResponder(nil)
        } else { check("a card's text for ⌘S", false, "") }
        _ = try await call("plan.remove", ["ids": .array([.string(card.raw)])])
        go(to: .edit)
    }

    private func testPictureMenu(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit, tab: "Clip")
        guard let clip = project?.tracks.first(where: { $0.kind == .main && !$0.locked })?.clips.first else { return check("a clip for the picture's menu", false, "") }
        timeline.select([clip.id])
        _ = try await call("player.seek", ["time": .number(clip.start.seconds + 0.1)])
        _ = await until { self.lastPanelTarget == [clip.id] && self.playerView.overlay.clip?.id == clip.id }
        /// The menu a right-click at a point of the picture would open.
        func menu(_ at: NSPoint) -> NSMenu? {
            let p = playerView.convert(at, to: nil)
            guard let hit = window?.contentView?.superview?.hitTest(p), let e = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return nil }
            return hit.menu(for: e)
        }
        let middle = NSPoint(x: playerView.bounds.midX, y: playerView.bounds.midY)
        let titles = menu(middle)?.items.map(\.title) ?? []
        check("a right-click on the picture offers what can be done with it",
              titles == ["Save Frame…", "Comment Here…", "Full-Screen Picture", "", "Crop on Picture", "Reset Position"] && menu(NSPoint(x: 4, y: 4))?.items.map(\.title) == titles, titles.joined(separator: ", "))
        func run(_ title: String) -> Bool {
            guard let i = menu(middle)?.item(withTitle: title), let action = i.action, app.enabled(i) else { return false }
            return NSApp.sendAction(action, to: i.target, from: i)
        }
        let crops = run("Crop on Picture") && playerView.overlay.isCropping, marked = menu(middle)?.item(withTitle: "Crop on Picture")?.state == .on
        let done = run("Crop on Picture") && !playerView.overlay.isCropping
        check("Crop on Picture starts and ends the crop", crops && marked && done, "\(crops), \(marked), \(done)")
        let still = !run("Reset Position")
        _ = try await call("clip.setTransform", ["ids": .array([.string(clip.id.raw)]), "x": .number(0.7), "scale": .number(0.5)])
        _ = await until { self.project?.tracks.flatMap(\.clips).first { $0.id == clip.id }?.transform.x == 0.7 }
        _ = await until { self.playerView.overlay.clip?.transform.x == 0.7 }
        let ran = run("Reset Position")
        let back = await until { self.project?.tracks.flatMap(\.clips).first { $0.id == clip.id }.map { $0.transform.x == 0.5 && $0.transform.scale == 1 } == true }
        check("Reset Position puts the clip back in the middle, and is off when it is there", still && ran && back, "off \(still), ran \(ran), back \(back)")
        for _ in 0..<2 { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project?.tracks.flatMap(\.clips).first { $0.id == clip.id }?.transform == clip.transform }

        let row = timeline.rows.first { $0.track.clips.contains { $0.id == clip.id } }
        let at = NSPoint(x: timeline.xPosition(clip.start) + 20, y: row.map { $0.y + $0.height / 2 } ?? 0)
        let clipMenu = timeline.menu(for: mouse(.rightMouseDown, at)), shows = clipMenu?.item(withTitle: "Show in Finder")?.representedObject as? URL
        check("a clip's menu shows its original in Finder", shows != nil && shows?.path == mediaPanel.originals[clip.asset], shows == nil ? "original \(mediaPanel.originals[clip.asset] != nil), " + (clipMenu?.items.map(\.title).joined(separator: ", ") ?? "no menu") : "")
    }

    private func testRecentFilms(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        let store = runtime.editor.settings, kept = store.current.recentProjects, films = app.films
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-recent-\(UUID().uuidString)")
        defer {
            app.films = films
            try? store.update { $0.recentProjects = kept }
            try? FileManager.default.removeItem(at: folder)
        }
        let urls = ["Lake", "Harbor"].map { folder.appendingPathComponent($0 + ".bombilla") }
        for u in urls { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        try store.update { $0.recentProjects = urls.map(\.path) + kept }
        var noted: [URL] = [], cleared = 0
        app.films = RecentFilms(note: { noted.append($0) }, clear: { cleared += 1 }, noted: { noted })
        app.fillDock()
        app.noteOpened(urls[0])
        app.noteOpened(folder.appendingPathComponent("Scratch.bombilla"))
        check("the Dock's list gets the recent films, the last one first, and no scratch project",
              noted.last == urls[0] && noted.suffix(3).prefix(2).map(\.lastPathComponent) == ["Harbor.bombilla", "Lake.bombilla"] && !noted.contains { $0.lastPathComponent.hasPrefix("Scratch") }, noted.map(\.lastPathComponent).joined(separator: ", "))
        guard let menu = app.recentMenu else { return check("Open Recent", false, "") }
        app.menuNeedsUpdate(menu)
        let listed = menu.items.map(\.title)
        menu.performActionForItem(at: menu.items.count - 1)
        app.menuNeedsUpdate(menu)
        let here = window?.representedURL?.path
        check("Open Recent lists other films and can be cleared", Array(listed.prefix(2)) == ["Lake", "Harbor"] && listed.last == "Clear Menu" && menu.items.map(\.title) == ["No Recent Projects"]
              && cleared == 1 && store.current.recentProjects.allSatisfy { $0 == here }, "\(listed.count) items, then \(menu.items.map(\.title))")

        let presets = UserSettings.defaults().projectPresets, shapes = NewFilm.shapes(presets)
        check("New film offers its shapes in plain words", shapes.itemTitles == ["Lesson · wide 1920 × 1080 · 30 fps", "Reel · vertical 1440 × 2560 · 60 fps · HDR", "YouTube · wide 3840 × 2160 · 60 fps"] && shapes.chosen == "reel",
              shapes.itemTitles.joined(separator: " | "))
    }

    /// With two versions in the project: the window that compares them comes back where it was.
    func testCompareFrame(_ check: (String, Bool, String) -> Void) async {
        await compareVersions()
        guard let w = compareWindow?.window else { return check("the window that compares versions", false, message?.0 ?? "") }
        let place = NSRect(x: w.frame.minX + 30, y: w.frame.minY + 20, width: 520, height: 430)
        w.setFrame(place, display: true)
        w.close()
        await compareVersions()
        let now = compareWindow?.window?.frame ?? .zero
        check("Compare Versions keeps its window's place and size", now == place, "\(place) → \(now)")
        compareWindow?.close()
    }

    /// With no project open: a film dragged onto Welcome opens.
    func testFilmDrop(_ url: URL, _ check: (String, Bool, String) -> Void) async {
        guard await until(3, { self.project == nil && !self.welcome.isHidden }) else { return check("Welcome for a dropped film", false, "") }
        let drag = FakeDrag([url], in: window)
        let takes = draggingEntered(drag) == .copy, lit = welcome.receiving, did = performDragOperation(drag)
        let opened = await until(5) { self.project != nil && self.window?.representedURL?.standardizedFileURL.path == url.standardizedFileURL.path }
        check("a project dropped on Welcome opens", takes && lit && did && opened, "takes \(takes), lit \(lit), opened \(opened)")
        guard opened, await front(window) else { return }
        go(to: .edit)
        window?.makeFirstResponder(timeline)
        _ = try? await call("project.close", [:])
        let welcomed = await until(3) { self.project == nil && !self.welcome.isHidden }
        check("Welcome after Close Project does not put the keyboard in the rail", welcomed && window?.firstResponder === window, window?.firstResponder.map { "\(type(of: $0))" } ?? "nothing")
    }
}
