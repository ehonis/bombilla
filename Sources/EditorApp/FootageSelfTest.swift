import AppKit
import EditorCore
import EditorKit

/// The self-test's part on footage: a card is read, its clip imported with a
/// preview, the card goes away and comes back. `movie` is used up.
extension MainWindowController {
    func testFootage(_ movie: URL, _ check: (String, Bool, String) -> Void) async throws {
        let fm = FileManager.default, top = fm.temporaryDirectory.appendingPathComponent("bombilla-uitest-card-\(UUID().uuidString)")
        let card = top.appendingPathComponent("CARD"), away = top.appendingPathComponent("AWAY")
        defer { try? fm.trashItem(at: top, resultingItemURL: nil) }
        try fm.createDirectory(at: card.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        try fm.moveItem(at: movie, to: card.appendingPathComponent("DCIM/CLIP_0001.MP4"))
        try Data("not a movie".utf8).write(to: card.appendingPathComponent("DCIM/CLIP_0002.MP4"))
        go(to: .footage)
        defer { go(to: .edit) }
        let w = footagePlace.card
        w.open(.init(title: "Card", path: card.path, symbol: "folder"))
        var ok = await until(10) { w.rows.count == 2 }
        check("Footage lists what is on a card and says what cannot be read", ok && w.rows.filter { $0.problem != nil }.count == 1 && w.ticked.count == 1, "\(w.rows)")
        w.importButton.performClick(nil)
        ok = await until(90) { w.rows.first { $0.problem == nil }?.inProject == true }
        let id = await currentProject()?.media.first { $0.path.hasSuffix("CLIP_0001.MP4") }?.id
        guard let id, let track = await currentProject()?.tracks.first(where: { $0.kind == .main })?.id else { return check("Import puts it in the media list", false, "\(ok)") }
        ok = await until { self.mediaPanel.selected.map(\.id) == [id] }
        check("Import puts it in the media list and selects it", ok, "\(mediaPanel.selected.map(\.name))")

        try await testBrowser(id, track: track, check)
        let end = await currentProject()?.duration.seconds ?? 0
        _ = try await call("clip.add", ["asset": .string(id.raw), "track": .string(track.raw), "start": .number(end), "sourceStart": .number(0), "sourceDuration": .number(1)])
        try fm.moveItem(at: card, to: away)
        await runtime.player.reopen()
        ok = await until { self.mediaPanel.places[id] == .preview }
        check("with the card out, the film plays from the preview", ok && runtime.player.lastError == nil && runtime.player.built != nil, "\(runtime.player.lastError ?? "") \(String(describing: mediaPanel.places[id]))")
        await findFootage(in: away)
        ok = await until { self.mediaPanel.places[id] == .here }
        let path = await currentProject()?.media.first { $0.id == id }?.path ?? ""
        check("Find Missing Files points the clip at its original", ok && path.contains("/AWAY/"), path)
        _ = try await call("history.undo", [:])
    }
}

extension MainWindowController {
    private func footageMouse(_ view: NSView, _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        let point = view.convert(NSPoint(x: x, y: y), to: nil)
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func skim(_ tile: FootageTile, _ fraction: Double) {
        let r = tile.picture
        tile.mouseMoved(with: footageMouse(tile, .mouseMoved, r.minX + fraction * r.width, r.midY))
    }

    private func lift(_ tile: FootageTile) -> FakeDrag {
        let drag = FakeDrag([], in: window)
        let grid = tile.grid
        grid?.testBoard = drag.board
        tile.mouseDown(with: footageMouse(tile, .leftMouseDown, tile.picture.midX, tile.picture.midY))
        tile.mouseDragged(with: footageMouse(tile, .leftMouseDragged, tile.picture.midX, tile.picture.maxY + 20))
        grid?.testBoard = nil
        return drag
    }

    private func testGroupDrag(_ grid: FootageGrid, _ check: (String, Bool, String) -> Void) {
        let name = grid.compact ? "Edit" : "Footage"
        window?.contentView?.layoutSubtreeIfNeeded()
        guard let a = grid.tiles[0], let b = grid.tiles[1], let project else {
            return check("Two files visible in \(name)", false, "\(grid.tiles.count)")
        }
        func click(_ tile: FootageTile, _ flags: NSEvent.ModifierFlags = []) {
            let r = tile.picture
            tile.mouseDown(with: footageMouse(tile, .leftMouseDown, r.midX, r.midY, flags: flags))
            tile.mouseUp(with: footageMouse(tile, .leftMouseUp, r.midX, r.midY, flags: flags))
        }
        click(a)
        click(b, grid.compact ? .shift : .command)
        click(a)
        check("A plain click selects just one file in \(name)", grid.picked == [a.item.id], "\(grid.picked)")
        click(b, grid.compact ? .shift : .command)
        let drag = lift(a)
        let ids = MediaPoolPanel.libraryFiles(drag.board, in: project)?.map(\.id) ?? []
        check("Dragging a selected file in \(name) carries the group", Set(ids) == [a.item.id, b.item.id], "\(ids)")
    }

    private func testBrowser(_ id: EntityID, track: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let card = footagePlace.card, b = card.browser
        card.showProject()
        window?.contentView?.layoutSubtreeIfNeeded()
        b.search.selectText(nil)
        press(8, "c", [])
        press(37, "l", [])
        press(34, "i", [])
        press(35, "p", [])
        let found = await until { b.grid.items.count == 1 && b.grid.items.first?.id == id }
        check("Typing a file name narrows Footage", found, b.search.stringValue)
        window?.makeFirstResponder(b.grid)
        let f = b.filters, x = f.bounds.width * 0.4
        f.mouseDown(with: footageMouse(f, .leftMouseDown, x, 12))
        f.mouseUp(with: footageMouse(f, .leftMouseUp, x, 12))
        check("Clicking Sound hides the video", b.filter == .sound && b.grid.items.isEmpty, b.filter.rawValue)
        b.filters.selectedSegment = 0
        b.search.stringValue = "CLIP_0001"
        b.changed()
        window?.contentView?.layoutSubtreeIfNeeded()
        _ = await until { b.grid.tiles[0]?.image != nil }
        guard let tile = b.grid.tiles[0], tile.item.id == id else { b.showAll(); return check("The imported file has a tile", false, "") }
        let first = tile.image
        skim(tile, 0.25)
        let moved = await until { tile.image != nil && tile.image !== first }
        check("Skimming reads a different frame", moved && tile.fraction != nil, "\(tile.picture)")
        press(34, "i", [])
        _ = await until { tile.item.asset.marks != nil }
        skim(tile, 0.75)
        press(31, "o", [])
        let marked = await until { (tile.item.asset.marks?.end.seconds ?? .infinity) < tile.item.length }
        check("I and O mark the hovered file", marked && (tile.item.asset.marks?.start.seconds ?? 0) > 0, "\(String(describing: tile.item.asset.marks))")
        guard let range = tile.item.asset.marks else { b.showAll(); return }
        tile.mouseExited(with: footageMouse(tile, .mouseMoved, -1, -1))
        check("Leaving the picture stops the skim", b.grid.hovered == nil && tile.fraction == nil, "")
        let d = lift(tile)
        check("Dragging from Footage reveals Edit", here == .edit, here.rawValue)
        b.showAll()
        window?.contentView?.layoutSubtreeIfNeeded()
        let before = project
        guard let at = timeline.point(at: .zero, track: track), let rate = project?.settings.frameRate else { return check("Timeline ready for marked file", false, "") }
        d.draggingLocation = timeline.convert(at, to: nil)
        _ = timeline.draggingEntered(d)
        let clip = timeline.drop?.items.first?.clip
        let preview = timeline.plan?.project.tracks.flatMap(\.clips).first { $0.id == clip }
        let took = timeline.performDragOperation(d)
        let landed = await until { self.project?.tracks.flatMap(\.clips).contains { $0.id == clip } == true }
        let actual = project?.tracks.flatMap(\.clips).first { $0.id == clip }
        check("A dragged range previews and lands at its marked length", took && landed && preview == actual && actual?.sourceStart == range.start && actual?.duration == range.duration.snapped(to: rate), "\(String(describing: actual?.duration.seconds))")
        if landed { _ = try await call("history.undo", [:]); _ = await until { self.project == before } }
        _ = try await call("media.mark", ["id": .string(id.raw)])
        testGroupDrag(mediaPanel.browser.grid, check)
        go(to: .footage)
        testGroupDrag(b.grid, check)
        mediaPanel.select([id])
    }

    func footageTestTools() -> [Tool] {
        #if DEBUG
        let w = AppBox(value: self)
        return [Tool("ui.footageTest", .manage, "Exercise the footage grid and leave the pointer over a frame for a screenshot.", [
            Parameter("project", .boolean, "Show this project"),
            Parameter("filter", .string, "Filter title"),
            Parameter("search", .string, "Search text"),
            Parameter("hover", .number, "Fraction across the first tile"),
            Parameter("hold", .boolean, "Hold the first file over the main track, or cancel"),
            Parameter("measure", .boolean, "Measure opening, scrolling and skimming"),
        ]) { _, args in
            let project = try args.bool("project"), filter = try args.string("filter"), search = try args.string("search")
            let hover = try args.double("hover"), measure = try args.bool("measure"), hold = try args.bool("hold")
            return await MainActor.run {
                let me = w.value, card = me.footagePlace.card
                let start = CACurrentMediaTime()
                if project == true { me.go(to: .footage); card.showProject() }
                let b = me.here == .edit ? me.mediaPanel.browser : card.browser
                if let filter, let i = FootageItem.Filter.allCases.firstIndex(where: { $0.rawValue == filter }) { b.filters.selectedSegment = i }
                if let search { b.search.stringValue = search }
                if search != nil || filter != nil { b.changed() }
                me.window?.contentView?.layoutSubtreeIfNeeded()
                b.displayIfNeeded()
                var result: [String: JSONValue] = ["files": .number(Double(b.grid.items.count)), "visible": .number(Double(b.grid.tiles.count)),
                                                   "openMs": .number(1000 * (CACurrentMediaTime() - start))]
                if measure == true {
                    @MainActor func time(_ f: (Int) -> Void) -> JSONValue {
                        let ms = (0..<100).map { i in
                            let t = CACurrentMediaTime()
                            f(i)
                            b.displayIfNeeded()
                            return 1000 * (CACurrentMediaTime() - t)
                        }.sorted()
                        return .object(["medianMs": .number(ms[49]), "p95Ms": .number(ms[94]), "worstMs": .number(ms[99])])
                    }
                    result["scroll"] = time { i in b.grid.scroll(NSPoint(x: 0, y: CGFloat(i) * max(0, b.grid.frame.height - b.scroll.contentSize.height) / 100)) }
                    b.grid.scroll(.zero)
                    if let tile = b.grid.tiles.values.first(where: { $0.item.canMark && !$0.item.sound && $0.item.local != nil }) {
                        result["video"] = .string(tile.item.name)
                        result["skim"] = time { i in
                            me.skim(tile, Double(i) / 100)
                            tile.displayIfNeeded()
                        }
                        b.grid.leave(tile)
                    }
                }
                if let hover, let tile = b.grid.tiles[0] { me.skim(tile, min(0.99, max(0, hover))) }
                if let hold {
                    me.timeline.cancelDrop()
                    if hold, let tile = b.grid.tiles[0], let track = me.project?.tracks.first(where: { $0.kind == .main }) {
                        let drag = me.lift(tile)
                        me.window?.contentView?.layoutSubtreeIfNeeded()
                        if let point = me.timeline.point(at: track.end, track: track.id) {
                            drag.draggingLocation = me.timeline.convert(point, to: nil)
                            _ = me.timeline.draggingEntered(drag)
                            result["preview"] = .string(me.timeline.plan?.label ?? "")
                        }
                    }
                }
                return .object(result)
            }
        }]
        #else
        return []
        #endif
    }
}
