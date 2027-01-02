import AppKit
import EditorCore
import EditorKit

/// The self-test's part on lists and search fields without the system's blue, one
/// name for one thing, and what stands on a comment in the narrowest library.
extension MainWindowController {
    func testLooks(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        try await testQuietLists(app, check)
        testOneName(app, check)
        try await testCommentHeads(check)
        try await testPictureButtons(check)
        testFineLetGo(check)
        try await testFinish(app, check)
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
            /// A row as it is drawn: how much of it is the system's blue and our amber, and the gray there is most
            /// of, which is what its words and badges stand on. Which gray that is depends on the screen's colors, and
            /// a row that is not chosen has the list's own: only the two beside each other say which one is chosen.
            func row(_ i: Int) -> (blue: Int, amber: Int, ground: Double) {
                w?.contentView?.layoutSubtreeIfNeeded()
                guard let v = table.rowView(atRow: i, makeIfNecessary: true), let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return (-1, -1, -1) }
                v.cacheDisplay(in: v.bounds, to: rep)
                var n = (blue: 0, amber: 0), grays: [Int: Int] = [:]
                for y in 0..<rep.pixelsHigh { for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { continue }
                    let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
                    if b > r + 0.3, b > 0.5 { n.blue += 1 } else if r > b + 0.3, r > 0.6 { n.amber += 1 } else if abs(r - g) < 0.05, abs(g - b) < 0.05 { grays[Int((g * 255).rounded()), default: 0] += 1 }
                } }
                return (n.blue, n.amber, grays.max { $0.value < $1.value }.map { Double($0.key) / 255 } ?? -1)
            }
            w?.makeFirstResponder(table)
            _ = await until { table.rowView(atRow: 1, makeIfNecessary: true)?.isEmphasized == true }
            let here = row(1), hereNot = row(2)
            w?.makeFirstResponder(field)
            _ = await until { table.rowView(atRow: 1, makeIfNecessary: true)?.isEmphasized == false }
            let away = row(1), awayNot = row(2), amber = field.layer?.borderColor == Theme.you.cgColor && field.layer?.borderWidth == FocusRing.width
            check("the chosen row in \(name) is a quiet one, with the amber ring only while the list has the keyboard",
                  here.blue == 0 && away.blue == 0 && hereNot.ground >= 0 && awayNot.ground >= 0 && here.ground > hereNot.ground + 0.03 && away.ground > awayNot.ground + 0.03 && here.amber > away.amber + 200,
                  "with the keyboard \(here) beside \(hereNot), without \(away) beside \(awayNot)")
            check("  and its search field has the amber ring then", amber, "\(field.layer?.borderWidth ?? 0)")
            try await ringOnlyInFront(field, in: w, name, check)
            w?.makeFirstResponder(table)
            _ = await until { (field as? SoftSearchField)?.isEditingText == false }
            check("  and gives it back", field.layer?.borderColor != Theme.you.cgColor && field.currentEditor() == nil, "")
        }
        check("both lists of keys are laid out alike", shortcuts.table.headerView == nil && shortcuts.table.rowHeight == s.keysTable.rowHeight && shortcuts.change.title == "Change key…", "\(shortcuts.table.rowHeight)")
        let groups = ["ui.fullPicture", "ui.loop", "ui.followPlayhead", "ui.follow", "ui.deleteRange", "ui.comment", "ui.select"].map(ShortcutsWindow.group)
        check("what plays is under Playback and what cuts under Timeline", groups == ["Playback", "Playback", "Playback", "Timeline", "Timeline", "Timeline", "Selection"], groups.joined(separator: ", "))
        // Any other field keeps to the same rule: here the value of a setting.
        app.showSettings(keys: false)
        if await front(s.window), let box = s.list.rows.lazy.compactMap({ $0.control as? SoftField }).first(where: { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }) {
            try await ringOnlyInFront(box, in: s.window, "a value in Settings", check)
        } else { check("a value to type in Settings", false, "") }
        _ = await front(window)
    }

    /// A field keeps its place while another window is in front, but not its ring: that says where the keys go.
    private func ringOnlyInFront(_ field: NSTextField, in w: NSWindow?, _ name: String, _ check: (String, Bool, String) -> Void) async throws {
        func lit() -> Bool { field.layer?.borderColor == Theme.you.cgColor && field.layer?.borderWidth == FocusRing.width && field.layer?.backgroundColor == Theme.ground.cgColor }
        w?.makeFirstResponder(field)
        let there = await until { lit() }, left = await front(window)
        let gone = await until(1) { !lit() && field.layer?.borderColor != Theme.you.cgColor }, kept = field.currentEditor() != nil
        let returned = await front(w), again = await until(1) { lit() }
        check("  the ring of a field goes while another window is in front, and is back with its own (\(name))", there && left && gone && kept && returned && again,
              "lit \(there), left \(left), gone \(gone), still typing \(kept), returned \(returned), lit again \(again)")
    }

    // MARK: names

    private func testOneName(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) {
        let names = [SettingName("timeline.follow").label, app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "ui.follow" }?.title ?? "", timelineBar.along.image?.accessibilityDescription ?? ""]
        let other = SettingName("timeline.followPlayhead").label
        check("titles that move with their shot have one name in Settings, the menu and the timeline's bar",
              Set(names.map { $0.lowercased() }).count == 1 && names[0].count > 10 && !names[0].lowercased().hasPrefix("follow") && other == "Follow playhead", (names + [other]).joined(separator: " | "))
    }

    // MARK: comments

    private func testCommentHeads(_ check: (String, Bool, String) -> Void) async throws {
        guard let size = window?.frame, let before = await currentProject(), let main = before.tracks.first(where: { $0.kind == .main && !$0.locked }), let last = main.clips.last else { return check("a film for the comments", false, "") }
        let asked = editPlace.columns.asked, bot = "Claude in the long editing session of Tuesday"
        defer { editPlace.columns.asked = asked; window?.setFrame(size, display: true); editPlace.resized() }
        /// A comment is signed by who makes it.
        func says(_ id: String, _ by: String, _ from: Double, _ to: Double) async throws {
            try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: by, id: "looks-selftest"))) {
                _ = try await self.call("comment.add", ["id": .string(id), "text": .string("Is this the right moment?"), "time": .number(from)].merging(from == to ? [:] : ["to": .number(to)]) { $1 })
            }
        }
        let cut = (last.start.seconds + 0.1, last.end.seconds - 0.1)
        for (id, by, from, to) in [("looks_agent", bot, 0.5, 1.2), ("looks_range", "Claude Code", 0.5, 1.2), ("looks_short", "Claude Code", 0.2, 0.2), ("looks_cut", bot, cut.0, cut.1), ("looks_cut_named", "Claude Code", cut.0, cut.1)] {
            try await says(id, by, from, to)
        }
        stageNarrowLibrary()
        go(to: .edit, tab: "Comments")
        _ = await until { self.commentsPanel.controls["comment.go.looks_cut"] != nil }
        commentsPanel.refresh()
        // Scroll bars that always show, as with a mouse, leave the least room.
        let scroll = commentsPanel.controls["comment.go.looks_cut"]?.enclosingScrollView, style = scroll?.scrollerStyle
        scroll?.scrollerStyle = .legacy
        defer { if let style { scroll?.scrollerStyle = style } }
        window?.contentView?.layoutSubtreeIfNeeded()
        for (id, says) in [("looks_agent", "–"), ("looks_range", "–"), ("looks_short", "00:"), ("looks_cut", "Cut from the film"), ("looks_cut_named", "Cut from the film")] {
            if id == "looks_cut" {
                // Every clip goes, or another one that shows the same moment would keep the comment.
                _ = try await call("clip.remove", ["ids": .array(before.tracks.flatMap(\.clips).filter { $0.asset == last.asset }.map { .string($0.id.raw) })])
                _ = await until { (self.commentsPanel.controls["comment.go.looks_cut"] as? NSButton)?.title == says }
                window?.contentView?.layoutSubtreeIfNeeded()
            }
            let c = commentsPanel.controls
            guard let when = c["comment.go.\(id)"] as? NSButton, let resolve = c["comment.resolve.\(id)"], let remove = c["comment.remove.\(id)"], let card = card(of: when) else { check("the comment \(id)", false, ""); continue }
            let who = when.superview?.subviews.compactMap { $0 as? NSTextField }.first
            let parts: [NSView] = [when, resolve, remove] + (who.map { [$0] } ?? []), boxes = parts.map { $0.convert($0.bounds, to: card) }
            var wrong: [String] = []
            for (i, b) in boxes.enumerated() {
                if !card.bounds.insetBy(dx: 1, dy: 1).contains(b) { wrong.append("\(i) out of the card: \(b) in \(card.bounds)") }
                for j in boxes.indices where j > i && boxes[j].insetBy(dx: 0.5, dy: 0.5).intersects(b) { wrong.append("\(i) over \(j)") }
            }
            for v in [when, resolve, remove] where v.frame.width < v.intrinsicContentSize.width - 1 { wrong.append("“\((v as? NSButton)?.title ?? "")” is cut") }
            let room = who?.frame.width ?? 0, whole = who?.cell?.cellSize.width ?? 0
            if room < min(whole - 0.5, 120) { wrong.append("no room for the name: \(room) of \(whole)") }
            // Only a name that needs it has a line of its own.
            let own = who.map { $0.frame.minY >= when.frame.maxY } ?? false
            if id == "looks_short", own { wrong.append("a short one takes two lines") }
            if let answer = c["comment.reply.\(id)"], remove.convert(remove.bounds, to: nil).minY < answer.convert(answer.bounds, to: nil).maxY { wrong.append("its buttons stand under the reply") }
            check("in the narrowest library nothing on a comment overlaps or is cut off: \(when.title), \(who?.stringValue ?? "")", wrong.isEmpty && when.title.contains(says) && editPlace.library.frame.width <= 241, "\(wrong), library \(editPlace.library.frame.width), bar \(scroll?.verticalScroller?.frame.width ?? 0)")
        }
        for _ in 0..<10 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project == before }
        go(to: .edit, tab: "Clip")
    }

    private func card(of v: NSView) -> NSView? {
        var at: NSView? = v
        while let now = at, !(now is CardBox) { at = now.superview }
        return at
    }

    /// The window at 1000 points, with the library as narrow as it goes.
    func stageNarrowLibrary() {
        resize(width: 1000, height: 700)
        editPlace.columns.asked.left = 240
        editPlace.resized()
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    // MARK: the clip the panel shows

    private func testPictureButtons(_ check: (String, Bool, String) -> Void) async throws {
        guard let clip = project?.tracks.first(where: { $0.kind == .main && !$0.locked })?.clips.first else { return check("a clip for the picture's buttons", false, "") }
        let ids: JSONValue = .array([.string(clip.id.raw)])
        _ = try await call("clip.setMask", ["ids": ids, "shape": .string("ellipse")])
        for (name, key, on) in [("Crop on picture", "crop.onPicture", { self.playerView.overlay.isCropping }), ("Edit mask on picture", "mask.onPicture", { self.playerView.overlay.isEditingMask })] {
            timeline.select([])
            go(to: .edit, tab: "Clip")
            _ = try await call("player.seek", ["time": .number(clip.start.seconds + 0.1)])
            let ready = await until { self.lastPanelTarget == [clip.id] && (self.clipPanel.controls[key] as? NSButton)?.isEnabled == true }
            let button = clipPanel.controls[key] as? NSButton, tip = button?.toolTip ?? "no button"
            button?.performClick(nil)
            let works = await until { on() && self.timeline.selection == [clip.id] }
            check("“\(name)” works for the clip the panel shows, with nothing selected", ready && works, "ready \(ready), works \(works), \(tip)")
            playerView.overlay.exitSpecialMode()
        }
        _ = try await call("clip.setMask", ["ids": ids, "remove": .bool(true)])
        timeline.select([])
    }

    // MARK: Option let go first

    /// The hand moves 2 points while it lets go of Option, and then lets go of the mouse.
    private func testFineLetGo(_ check: (String, Bool, String) -> Void) {
        guard let content = window?.contentView else { return }
        let dial = RotaryDial(angle: 20), number = ScrubNumberField(frame: .zero)
        (number.range, number.step, number.fineStep) = (0...1000, 1, 0.1)
        number.value = 20
        for (name, v, value) in [("the dial", dial as NSControl, { dial.angle }), ("a number", number, { number.value })] {
            v.frame = NSRect(x: 40, y: 40, width: 80, height: 30)
            content.addSubview(v)
            defer { v.removeFromSuperview() }
            func send(_ type: NSEvent.EventType, _ dx: CGFloat, _ flags: NSEvent.ModifierFlags) {
                let p = v.convert(NSPoint(x: v.bounds.midX + 12 + dx, y: v.bounds.midY), to: nil)
                guard let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: p.y + (v === dial ? dx : 0)), modifierFlags: flags, timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                switch type { case .leftMouseDown: v.mouseDown(with: e); case .leftMouseUp: v.mouseUp(with: e); default: v.mouseDragged(with: e) }
            }
            send(.leftMouseDown, 0, .option)
            for i in 1...9 { send(.leftMouseDragged, CGFloat(i), .option) }
            let fine = value()
            send(.leftMouseDragged, 11, [])
            let kept = value()
            for i in 12...30 { send(.leftMouseDragged, CGFloat(i), []) }
            let coarse = value()
            send(.leftMouseUp, 30, [])
            check("⌥ let go just before the mouse leaves \(name) at its fine value, and a longer way goes on", fine != 20 && kept == fine && abs(coarse - fine) > 2, "\(fine), then \(kept), then \(coarse)")
        }
    }

    // MARK: layers

    /// A layer looks in Footage as it does on the timeline from the first moment: also a sound, one
    /// that was rendered out of view, and one that was changed meanwhile.
    func testLayersAtOnce(_ text: EntityID, _ wipe: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit, tab: "Words")
        let before = await currentProject()
        let tap = """
        import sys, wave, struct, math
        w = wave.open(sys.argv[1], "wb")
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
        w.writeframes(b"".join(struct.pack("<h", int(20000 * math.sin(i / 20))) for i in range(24000)))
        w.close()
        """
        let made = try await call("layer.create", ["engine": .string("script"), "name": .string("Tap"), "output": .string("audio"), "files": .object(["tap.py": .string(tap)]),
                                                   "command": .array(["python3", "tap.py", "{out}"].map { .string($0) }), "duration": .number(0.5), "start": .number(0)])
        let sound = EntityID(made["layer"]?["id"]?.stringValue ?? "")
        /// The color in the middle of the wipe's picture: as it was changed to.
        func isNew() -> Bool {
            let c = (mediaPanel.layers.looks[wipe]?.picture).flatMap { NSBitmapImageRep(cgImage: $0) }.flatMap { $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 2)?.usingColorSpace(.sRGB) }
            return c.map { $0.redComponent > 0.8 && $0.greenComponent > 0.3 && $0.greenComponent < 0.7 && $0.blueComponent < 0.3 } == true
        }
        _ = try await call("layer.setParams", ["id": .string(wipe.raw), "values": .object(["tint": .string("#FF8000")])])
        let drawn = await until(30) { self.timeline.layerStates[sound] == .ready && self.timeline.layerStates[wipe] == .ready && self.mediaPanel.layers.looks[sound] != nil && isNew() }
        check("layers are looked at once they are rendered, in view or not", drawn, "\(timeline.layerStates), looks \(mediaPanel.layers.looks.keys)")

        go(to: .footage)
        let card = footagePlace.card, grid = card.browser.grid
        card.showProject()
        card.browser.showAll()
        grid.picked = [sound]
        grid.revealPicked()
        window?.contentView?.layoutSubtreeIfNeeded()
        // No waiting from here: this is what the first picture of Footage shows.
        func tile(_ id: EntityID) -> FootageTile? { grid.tiles.values.first { $0.item.id == id } }
        var symbols: [String] = []
        for id in [text, wipe, sound] {
            if tile(id) == nil { grid.picked = [id]; grid.revealPicked(); window?.contentView?.layoutSubtreeIfNeeded() }
            if let t = tile(id) { if t.image == nil && t.samples == nil { symbols.append(t.item.name) } } else { symbols.append("no tile of \(id)") }
        }
        check("Footage shows every layer from its first moment, sounds too", symbols.isEmpty, symbols.joined(separator: ", "))
        check("a layer that was changed is shown as it is now", isNew() && mediaPanel.layers.due.isEmpty && tile(wipe)?.image === mediaPanel.layers.looks[wipe]?.picture, "due \(mediaPanel.layers.due)")

        // Nothing stays of a layer that is gone, nor of another film.
        let clips = (project?.tracks.flatMap(\.clips) ?? []).filter { $0.asset == sound }.map { JSONValue.string($0.id.raw) }
        _ = try await call("clip.remove", ["ids": .array(clips)])
        _ = try await call("media.remove", ["ids": .array([.string(sound.raw)])])
        let gone = await until { self.mediaPanel.layers.looks[sound] == nil && self.project?.media.contains { $0.id == sound } == false }
        check("the look of a layer goes with it", gone && mediaPanel.layers.looks[wipe] != nil, "\(mediaPanel.layers.looks.keys)")
        let film = project
        mediaPanel.update(project: nil)
        let empty = mediaPanel.layers.looks.isEmpty
        mediaPanel.update(project: film)
        let back = await until(10) { self.mediaPanel.layers.looks[wipe]?.picture != nil && self.mediaPanel.layers.looks[text]?.picture != nil }
        check("no look stays of a film that was closed, and one that opens has them before anyone asks", empty && back, "empty \(empty), back \(mediaPanel.layers.looks.keys)")
        for _ in 0..<8 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project == before }
        _ = await until(20) { self.timeline.layerStates[wipe] == .ready }
        try await testLooksFollow(check)
        go(to: .edit)
    }

    /// What a layer looked like goes as soon as it looks different, and no look is asked for twice.
    private func testLooksFollow(_ check: (String, Bool, String) -> Void) async throws {
        go(to: .edit, tab: "Words")
        let before = await currentProject(), layers = mediaPanel.layers
        func make(_ name: String, _ start: Double, _ more: [String: JSONValue]) async throws -> EntityID {
            let r = try await call("layer.create", ["name": .string(name), "width": .number(108), "height": .number(192), "start": .number(start)].merging(more) { $1 })
            return EntityID(r["layer"]?["id"]?.stringValue ?? "")
        }
        /// The middle of its look: how red and how green.
        func color(_ id: EntityID) -> (r: Double, g: Double) {
            let c = (layers.looks[id]?.picture).flatMap { NSBitmapImageRep(cgImage: $0) }.flatMap { $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 2)?.usingColorSpace(.sRGB) }
            return c.map { (Double($0.redComponent), Double($0.greenComponent)) } ?? (-1, -1)
        }
        func isRed(_ id: EntityID) -> Bool { color(id).r > 0.7 && color(id).g < 0.3 }
        func isGreen(_ id: EntityID) -> Bool { color(id).g > 0.5 && color(id).r < 0.3 }
        func ready(_ id: EntityID) -> Bool { timeline.layerStates[id] == .ready && !layers.due.contains(id) }

        // (a) Red while its marker is early, green when it is late. Nothing of the layer itself changes.
        let page = "<!DOCTYPE html><div style='position:absolute;inset:0;background:hsl(calc(var(--hit) * 200) 100% 40%)'></div>"
        let hue = try await make("Hue", 0, ["engine": .string("html"), "files": .object(["index.html": .string(page)]), "duration": .number(1),
                                            "params": .array([.object(["name": .string("hit"), "kind": .string("time"), "value": .number(0)])])])
        _ = try await call("marker.add", ["time": .number(0), "name": .string("turn")])
        let marker = await currentProject()?.markers.first { $0.name == "turn" }?.id ?? ""
        _ = try await call("layer.linkParam", ["id": .string(hue.raw), "param": .string("hit"), "marker": .string(marker.raw)])
        let red = await until(20) { ready(hue) && isRed(hue) }
        _ = try await call("marker.set", ["id": .string(marker.raw), "time": .number(0.6)])
        let green = await until(20) { ready(hue) && isGreen(hue) }
        _ = try await call("history.undo", [:])
        let back = await until(5) { ready(hue) && isRed(hue) }
        check("a layer that follows a marker is looked at again when the marker goes back", red && green && back, "red \(red), green \(green), red again \(back): \(color(hue))")

        // A render the window never heard of: its states come and go while it is busy.
        let still = #"import sys, json, zlib, struct; c = bytes.fromhex(json.load(open(sys.argv[2]))["tint"][1:]); d = lambda t, b: struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b)); open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + d(b"IHDR", struct.pack(">IIBBBBB", 108, 192, 8, 2, 0, 0, 0)) + d(b"IDAT", zlib.compress((b"\0" + c * 108) * 192)) + d(b"IEND", b""))"#
        let card = try await make("Card", 0, ["engine": .string("script"), "output": .string("still"), "files": .object(["card.py": .string(still)]), "command": .array(["python3", "card.py", "{out}", "{params}"].map { .string($0) }),
                                              "params": .array([.object(["name": .string("tint"), "kind": .string("text"), "value": .string("#FF0000")])])])
        let first = await until(20) { ready(card) && isRed(card) }
        _ = try await call("layer.setParams", ["id": .string(card.raw), "values": .object(["tint": .string("#00FF00")])])
        _ = await until { layers.due.contains(card) }
        usleep(1_500_000)
        let heard = await until(10) { ready(card) && isGreen(card) }
        check("a short render that a busy window did not hear of ends with the new look", first && heard, "\(first), \(color(card)), due \(layers.due)")

        // (b) Undone while its look is being read: the look of before is not kept. Both renders are there already.
        var held = false, go = false
        layers.beforeReading = {
            guard !held else { return }
            held = true
            while !go { try? await Task.sleep(for: .milliseconds(5)) }
        }
        layers.look(card)
        let reading = await until { held }
        _ = try await call("history.undo", [:])
        let undone = await until { self.project?.media.first { $0.id == card }?.layer?["tint"] == .text("#FF0000") }
        go = true
        let now = await until(5) { ready(card) && isRed(card) }
        layers.beforeReading = nil
        check("a layer changed while it is looked at is looked at again", heard && reading && undone && now, "reading \(reading), undone \(undone), \(color(card)), due \(layers.due)")

        // One that fails, beside one that renders in several pieces.
        _ = try await call("layer.setParams", ["id": .string(card.raw), "values": .object(["tint": .string("broken")])])
        let failed = await until(20) { if case .failed = self.timeline.layerStates[card] { layers.looks[card] == nil } else { false } }
        let start = layers.begun
        let long = try await make("Long", 0, ["engine": .string("html"), "files": .object(["index.html": .string(page)]), "duration": .number(14),
                                              "params": .array([.object(["name": .string("hit"), "kind": .string("number"), "value": .number(0)])])])
        var steps: Set<String> = []
        let done = await until(60) {
            if let s = self.timeline.layerStates[long] { steps.insert("\(s)") }
            return ready(long) && layers.looks[long] != nil
        }
        _ = await until { layers.due.isEmpty }
        let looks = (layers.begun[card, default: 0] - start[card, default: 0], layers.begun[long, default: 0])
        check("a render in several pieces asks for few looks, and for none of a layer that failed", failed && done && steps.count > 3 && looks.0 == 0 && looks.1 <= 4 && layers.due.isEmpty,
              "failed \(failed), \(steps.count) states, looks at the failed one \(looks.0), at the long one \(looks.1), due \(layers.due)")
        _ = try await call("layer.setParams", ["id": .string(card.raw), "values": .object(["tint": .string("#FF0000")])])
        let works = await until(20) { ready(card) && isRed(card) }
        check("a layer that failed is looked at again once it works", works, "\(color(card))")
        for _ in 0..<20 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project == before }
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
        app.showSettings(keys: what != "settingsSearch")
        guard let s = app.settingsWindow else { return }
        s.window?.makeKeyAndOrderFront(nil)
        if what == "settingsSearch" { s.window?.makeFirstResponder(s.filter); return }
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
