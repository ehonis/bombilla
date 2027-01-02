import AppKit
import EditorCore
import EditorKit

/// The self-test's part on small things: what shows who has the keyboard, edges
/// after Increase Contrast is switched, names in menus and the code window.
extension MainWindowController {
    func testFinish(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        try await testShortcutSearch(app, check)
        testEdges(app, check)
        await testMenuNames(check)
        await testRings(check)
        try await testCodeColors(check)
        _ = await front(window)
    }

    /// Return and Esc in the search of Keyboard Shortcuts.
    private func testShortcutSearch(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) async throws {
        app.showShortcuts(nil)
        guard let s = app.shortcutsWindow, await front(s.window) else { return check("Keyboard Shortcuts in front", false, "") }
        defer { s.filter.stringValue = ""; s.applyFilter(); s.window?.close() }
        func look(for words: String) {
            s.window?.makeFirstResponder(s.filter)
            s.filter.stringValue = words
            s.applyFilter()
        }
        look(for: "marker")
        let few = s.shown.count
        await Hands.press("return")
        let went = s.window?.firstResponder === s.table && s.table.selectedRow == 0 && s.shown.count == few
        look(for: "marker")
        await Hands.press("escape")
        let back = s.window?.firstResponder === s.table && s.filter.stringValue.isEmpty && s.shown.count > few
        check("in Keyboard Shortcuts Return goes on to what was found, and Esc back to the whole list", few > 0 && went && back, "\(few) found, Return \(went), Esc \(back), \(s.shown.count) shown")
    }

    /// macOS says that Increase Contrast was switched. The edge is put out first, as it is when the setting was another one.
    private func testEdges(_ app: AppDelegate, _ check: (String, Bool, String) -> Void) {
        app.showSettings(keys: false)
        defer { app.settingsWindow?.window?.close() }
        let fields = NSApp.windows.compactMap(\.contentView).flatMap(\.allSubviews).filter { $0 is SoftField || $0 is SoftSearchField }
        for f in fields { f.layer?.borderWidth = 7 }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
        let old = fields.filter { $0.layer?.borderWidth == 7 }
        for f in fields { (f as? SoftField)?.restyle(); (f as? SoftSearchField)?.restyle() }
        check("text and search fields draw their edge anew when Increase Contrast is switched", old.isEmpty && fields.contains { $0 is SoftField } && fields.contains { $0 is SoftSearchField }, "\(old.count) of \(fields.count) kept it")
    }

    private func testMenuNames(_ check: (String, Bool, String) -> Void) async {
        guard let file = project?.media.first(where: { $0.layer == nil && $0.info.duration.seconds > 2 }), let window else { return check("a file for its menu", false, "") }
        let before = project, old = (here, place.tab), card = EntityID("finish_card")
        await perform([AddCard(what: "a shot", id: card), MarkMedia(id: file.id, from: .zero, to: Time(seconds: 1))], in: openSession)
        go(to: .plan, tab: "Board")
        let board = planPlace.board
        _ = await until { board.rows.contains { $0.card.id == card } && self.project?.media.first { $0.id == file.id }?.marks != nil }
        window.contentView?.layoutSubtreeIfNeeded()
        board.fit()
        var menus: [(String, NSMenu?)] = []
        if let i = board.rows.firstIndex(where: { $0.card.id == card }) {
            board.scrollToVisible(board.frames[i])
            menus.append(("a shot", board.menu(for: mouse(.rightMouseDown, NSPoint(x: board.frames[i].midX, y: board.frames[i].midY), in: board))))
        }
        go(to: .edit, tab: "Media")
        mediaPanel.select([file.id])
        menus.append(("a file", mediaPanel.menuForSelection()))
        let gallery = LookGallery(frame: NSRect(x: 0, y: 0, width: 300, height: 130))
        window.contentView?.addSubview(gallery)
        gallery.set(own: ["Mine"], builtIn: []) { _ in nil }
        gallery.layoutSubtreeIfNeeded()
        let tile = gallery.tile(1), press = mouse(.rightMouseDown, NSPoint(x: tile.midX, y: tile.midY), in: gallery)
        menus.append(("a look", gallery.allSubviews.lazy.compactMap { $0.menu(for: press) }.first))
        gallery.removeFromSuperview()
        let small: Set = ["at", "to", "the", "with", "in", "on", "of", "a", "and", "for"]
        for (name, menu) in menus {
            let titles = menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
            let wrong = titles.filter { $0.split(separator: " ").contains { $0.first?.isLowercase == true && !small.contains(String($0)) } }
            check("the menu of \(name) is in title case, as the menu bar is", titles.count > 2 && wrong.isEmpty, "\(wrong) of \(titles)")
        }
        check("every menu was looked at", menus.count == 3, "\(menus.map(\.0))")
        for _ in 0..<3 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project == before }
        go(to: old.0, tab: old.1.isEmpty ? nil : old.1)
    }

    // MARK: rings

    /// Amber within 3 points of the edge of a part of a view, as it is on the screen now: nothing is drawn for this.
    private func amberEdge(_ v: NSView, _ part: NSRect) -> Int {
        guard let w = v.window, let image = windowServerPicture(w) else { return -1 }
        let scale = CGFloat(image.width) / w.frame.width, r = v.convert(part, to: nil)
        let crop = CGRect(x: r.minX * scale, y: (w.frame.height - r.maxY) * scale, width: r.width * scale, height: r.height * scale).integral
        guard let cut = image.cropping(to: crop) else { return -1 }
        let rep = NSBitmapImageRep(cgImage: cut), edge = Int(3 * scale)
        var n = 0
        for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where min(x, y, rep.pixelsWide - 1 - x, rep.pixelsHigh - 1 - y) < edge {
            if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > c.blueComponent + 0.25, c.redComponent > 0.6 { n += 1 }
        } }
        return n
    }

    /// What we draw has its ring only while its window has the keyboard. Nothing else is touched in between.
    private func testRings(_ check: (String, Bool, String) -> Void) async {
        let before = project, old = (here, place.tab), card = EntityID("finish_ring")
        await perform([AddCard(what: "Ring", id: card)], in: openSession)
        func ring(_ name: String, _ w: NSWindow?, _ v: NSView, keys: NSView, _ part: NSRect? = nil) async {
            guard await front(w) else { return check("\(name) in front", false, "") }
            w?.contentView?.layoutSubtreeIfNeeded()
            w?.makeFirstResponder(keys)
            var counts: [Int] = []
            func count() -> Int { amberEdge(v, part ?? v.bounds) }
            let here = await until { count() > 100 }
            counts.append(count())
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
            let away = await until { !NSApp.isActive && w?.isKeyWindow == false }
            // A card that is selected keeps a thin amber edge.
            let gone = await until(1) { (0..<counts[0] * 2 / 3).contains(count()) }
            counts.append(count())
            let back = await front(w), again = await until(1) { count() > 100 }
            counts.append(count())
            check("the ring of \(name) goes while another app is in front, and comes back", here && away && gone && back && again, "amber \(counts), another app in front \(away)")
        }
        go(to: .footage)
        footagePlace.card.showProject()
        let grid = footagePlace.card.browser.grid
        if let id = grid.items.first?.id {
            _ = await until { self.project?.plan.contains { $0.id == card } == true }
            mediaPanel.select([id])
            grid.revealPicked()
            if let tile = grid.tiles.values.first(where: { $0.item.id == id }) { await ring("a file in Footage", window, tile, keys: grid) }
        } else { check("a file for the ring", false, "") }
        if let item = rail.allSubviews.compactMap({ $0 as? RailItem }).first(where: { $0.place == .footage }) {
            await ring("the rail", window, item, keys: rail, NSRect(x: item.bounds.midX - 25, y: 1, width: 50, height: 50))
        }
        go(to: .plan, tab: "Board")
        let board = planPlace.board
        _ = await until { board.rows.contains { $0.card.id == card } }
        board.fit()
        planPanel.show(card: card, reveal: false)
        if let i = board.rows.firstIndex(where: { $0.card.id == card }) {
            board.scrollToVisible(board.frames[i])
            await ring("a plan card", window, board, keys: board, board.frames[i])
        } else { check("a card for the ring", false, "") }
        go(to: .edit, tab: "Clip")
        await ring("a slider", window, timelineBar.zoom, keys: timelineBar.zoom)
        // A sheet, whose window nobody told about rings.
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        let button = SoftButton(title: "A button", target: nil, action: nil)
        button.allowsTab = true
        button.frame = NSRect(x: 60, y: 40, width: 120, height: 26)
        sheet.contentView?.addSubview(button)
        window?.beginSheet(sheet, completionHandler: nil)
        await ring("a button in a sheet", sheet, button, keys: button)
        window?.endSheet(sheet)
        _ = await until { self.window?.attachedSheet == nil }
        for _ in 0..<2 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project == before }
        go(to: old.0, tab: old.1.isEmpty ? nil : old.1)
    }

    // MARK: code

    private func testCodeColors(_ check: (String, Bool, String) -> Void) async throws {
        let before = await currentProject()
        let made = try await call("layer.create", ["engine": .string("html"), "name": .string("Colors"), "files": .object(["index.html": .string("<p>Hello</p>")]), "duration": .number(0.5), "start": .number(0)])
        let id = EntityID(made["layer"]?["id"]?.stringValue ?? "")
        _ = await until { self.project?.media.contains { $0.id == id } == true }
        editCode(id)
        if let w = codeWindows[id], let win = w.window, await front(win) {
            win.contentView?.layoutSubtreeIfNeeded()
            _ = await until(1) { false }
            /// The color near the foot of a view, where neither has words.
            func foot(_ v: NSView?) -> [Double] {
                guard let v, let image = windowServerPicture(win) else { return [] }
                let scale = CGFloat(image.width) / win.frame.width, r = v.convert(v.bounds, to: nil)
                let c = NSBitmapImageRep(cgImage: image).colorAt(x: Int(r.midX * scale), y: Int((win.frame.height - r.minY - 20) * scale))?.usingColorSpace(.sRGB)
                return c.map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)] } ?? []
            }
            let list = foot(w.list.enclosingScrollView), text = foot(w.text.enclosingScrollView)
            let same = list.count == 3 && text.count == 3 && zip(list, text).allSatisfy { abs($0 - $1) < 0.01 } && list.max()! - list.min()! < 0.01
            check("the code window's list and text stand on the same neutral ground", same && w.text.textColor == Theme.text && w.text.insertionPointColor == Theme.you, "list \(list), text \(text)")
            let row = w.list.view(atColumn: 0, row: 1, makeIfNecessary: true), label = row as? NSTextField ?? row?.firstSubview(of: NSTextField.self)
            let off = label.map { l in abs(l.convert(l.bounds, to: w.list).midY - w.list.rect(ofRow: 1).midY) - max(0, l.bounds.height - l.intrinsicContentSize.height) / 2 } ?? 99
            let whole = label.map { $0.bounds.height < $0.intrinsicContentSize.height + 2 } ?? false
            check("the names in the code window stand in the middle of their rows", abs(off) < 1.5 && whole, "\(off)")
            win.close()
        } else { check("the code window opens", false, "") }
        for _ in 0..<2 where await currentProject() != before { _ = try? await call("history.undo", [:]) }
        _ = await until { self.project == before }
    }
}
