import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    /// A fresh timeline and grid have no cached pictures or sound to fall back on.
    func testCardReaders(_ p: Project, in folder: URL, _ check: (String, Bool, String) -> Void) async throws {
        guard var movie = p.media.first, movie.info.audio != nil else { return }
        let link = folder.appendingPathComponent("card.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: movie.path))
        defer { try? FileManager.default.removeItem(at: link) }
        movie.path = link.path
        var sound = movie, film = p
        sound.id = "sound"
        sound.info.video = nil
        film.media = [movie]
        let cut = TimelineView(frame: .zero), browser = FootageBrowser()
        browser.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        window?.contentView?.addSubview(browser)
        defer { browser.removeFromSuperview() }
        browser.layoutSubtreeIfNeeded()
        let grid = browser.grid
        Disks.leaving(link.path)
        cut.setProject(film)
        grid.display([movie, sound].map { FootageItem(asset: $0, local: link.path) }, reset: true)
        let skipped = await until { !cut.loading.contains(movie.id) }
        let blank = cut.waveforms[movie.id] == nil && grid.tiles[0]?.image == nil && grid.tiles[1]?.samples == nil
        Disks.stayed(link.path)
        AppDelegate.refreshReaders(cut, grid)
        let restored = await until(10) { cut.waveforms[movie.id] != nil && grid.tiles[0]?.image != nil && grid.tiles[1]?.samples != nil }
        check("after a refused eject the timeline and footage tiles fill in without an edit", skipped && blank && restored, "skipped \(skipped), blank \(blank), restored \(restored)")

        // Before the missing file's read comes back, the same asset is
        // marked and its disk is back.
        let retry = TimelineView(frame: .zero)
        var offline = film
        offline.media[0].path = link.path + ".gone"
        offline.media[0].fingerprint += "-offline"
        retry.setProject(offline)
        film.media[0].marks = TimeRange(start: .zero, duration: Time(seconds: 1))
        retry.setProject(film)
        retry.lookAgain()
        let returned = await until(10) { retry.waveforms[movie.id] != nil }
        check("A disk change retries a waveform even when marks changed during the read", returned, "")

        // A recording moved with the project. Its stored absolute path is stale.
        let library = MediaPoolPanel()
        library.owner = self
        film.media[0].path = folder.appendingPathExtension("old.bombilla").appendingPathComponent("card.mov").path
        library.update(project: film)
        library.select([movie.id])
        let found = await until { library.originals[movie.id] == link.path }
        let writer = MediaPoolPanel.writer(film.media[0], original: library.originals[movie.id])
        check("A moved recording reveals and drags from its current package", found && library.finderURLs.first?.path == link.path
              && writer.string(forType: .fileURL) == link.absoluteString, "")
    }

    /// The self-test's part on footage: a card is read, its clip imported with a
    /// preview, the card goes away and comes back. `movie` is used up.
    func testFootage(_ movie: URL, _ check: (String, Bool, String) -> Void) async throws {
        let fm = FileManager.default, top = fm.temporaryDirectory.appendingPathComponent("bombilla-uitest-card-\(UUID().uuidString)")
        let card = top.appendingPathComponent("CARD"), away = top.appendingPathComponent("AWAY")
        defer { try? fm.trashItem(at: top, resultingItemURL: nil) }
        try fm.createDirectory(at: card.appendingPathComponent("DCIM"), withIntermediateDirectories: true)
        try fm.moveItem(at: movie, to: card.appendingPathComponent("DCIM/CLIP_0001.MP4"))
        try fm.copyItem(at: card.appendingPathComponent("DCIM/CLIP_0001.MP4"), to: card.appendingPathComponent("DCIM/CLIP_0003.MP4"))
        try Data("not a movie".utf8).write(to: card.appendingPathComponent("DCIM/CLIP_0002.MP4"))
        go(to: .footage)
        defer { go(to: .edit) }
        let w = footagePlace.card
        try await testImportFiles(card.appendingPathComponent("DCIM/CLIP_0003.MP4"), check)
        await testFileProblems(card.appendingPathComponent("DCIM/CLIP_0002.MP4"), check)
        let tracks = project?.tracks
        let target = EntityID.random("card")
        await perform([AddCard(what: "On the card", id: target)], in: openSession)
        footagePlace.link.find(target)
        w.open(.init(title: "Card", path: card.path, symbol: "folder"))
        var ok = await until(10) { w.rows.count == 3 }
        check("Footage lists what is on a card and says what cannot be read", ok && w.rows.filter { $0.problem != nil }.count == 1, "\(w.rows)")
        check("With a shot in hand nothing is checked, and the button says for which shot to check files", w.ticked.isEmpty && !w.importButton.isEnabled
              && w.importButton.title.hasPrefix("Import and attach to shot") && w.importButton.toolTip?.hasPrefix("Check the files for shot") == true, "\(w.importButton.title), \(w.importButton.toolTip ?? "")")
        w.tickAll()
        await testCheckedFiles(check)
        let revisionBeforeReturn = revision
        press(36, "\r", [])
        try await Task.sleep(for: .milliseconds(150))
        check("Return on a camera card neither attaches nor cuts", footagePlace.link.add.isHiddenOrHasHiddenAncestor && footagePlace.link.shot == target && revision == revisionBeforeReturn && here == .footage, here.rawValue)
        await testCardViewer(check)
        try await testImportForShot("CLIP_0003.MP4", target, check)
        _ = try await call("history.undo", [:])
        _ = await until { self.footagePlace.link.shot == nil }

        Disks.leaving(card.path)
        w.open(.init(title: "Card", path: card.path, symbol: "folder"))
        check("Opening an ejecting folder waits without starting a reader", w.ejecting && w.listing == nil, "")
        Disks.stayed(card.path)
        w.reload()
        ok = await until(10) { w.rows.count == 3 }
        w.browser.search.stringValue = "0001"
        w.browser.changed()
        w.tickNone()
        let hidden = w.ticked.count == 1 && !w.importButton.isEnabled
        w.tickAll()
        check("Only shown files change their ticks or count towards Import", hidden && w.ticked.count == 2 && w.importButton.title.hasPrefix("Import 1 "), w.importButton.title)
        w.importButton.performClick(nil)
        ok = await until(90) { w.rows.first { $0.name == "CLIP_0001.MP4" }?.inProject == true }
        check("Filtering a card keeps hidden files out of the project", w.rows.filter(\.inProject).count == 1 && w.ticked.count == 1, "\(w.ticked)")
        let id = await currentProject()?.media.first { $0.path.hasSuffix("CLIP_0001.MP4") }?.id
        guard let id, let track = await currentProject()?.tracks.first(where: { $0.kind == .main })?.id else { return check("Import puts it in the media list", false, "\(ok)") }
        ok = await until { self.mediaPanel.selected.map(\.id) == [id] }
        check("Import puts it in the media list and selects it", ok, "Wanted \(id), picked \(mediaPanel.browser.grid.picked), shown \(mediaPanel.browser.grid.items.map(\.name))")

        w.showAdded.performClick(nil)
        check("Show in This project reveals the card import without changing the cut", w.projectShown && w.browser.grid.picked == [id] && project?.tracks == tracks, w.note.stringValue)
        try await testMarkedFile(check)
        try await testBrowser(id, track: track, check)
        try fm.moveItem(at: card, to: away)
        mediaPanel.lookAgain()
        _ = await until { self.mediaPanel.places[id] == .preview }
        try await testCutExport(id, check)
        try fm.moveItem(at: away, to: card)
        let end = await currentProject()?.duration.seconds ?? 0
        _ = try await call("clip.add", ["asset": .string(id.raw), "track": .string(track.raw), "start": .number(end), "sourceStart": .number(0), "sourceDuration": .number(1)])
        try fm.moveItem(at: card, to: away)
        await runtime.player.reopen()
        ok = await until { self.mediaPanel.places[id] == .preview }
        check("with the card out, the film plays from the preview", ok && runtime.player.lastError == nil && runtime.player.built != nil, "\(runtime.player.lastError ?? "") \(String(describing: mediaPanel.places[id]))")
        mediaPanel.select([id])
        if let file = mediaPanel.selected.first {
            let item = MediaPoolPanel.writer(file, original: mediaPanel.originals[id])
            check("Preview-only footage drags by id without a broken Finder link", item.string(forType: .fileURL) == nil
                  && [timeline, playerView, planStrip].allSatisfy { $0.registeredDraggedTypes.contains(MediaPoolPanel.fileType) }
                  && item.string(forType: MediaPoolPanel.fileType) == id.raw && mediaPanel.finderURLs.isEmpty
                  && mediaPanel.menuForSelection().item(withTitle: "Show in Finder") == nil, "")
        }
        if let session = openSession { await findFootage(in: away, for: session) }
        ok = await until { self.mediaPanel.places[id] == .here }
        let path = await currentProject()?.media.first { $0.id == id }?.path ?? ""
        if let file = mediaPanel.selected.first {
            let item = MediaPoolPanel.writer(file, original: mediaPanel.originals[id])
            check("Finder and a drag share the resolved original", mediaPanel.finderURLs.first?.path == path
                  && item.string(forType: .fileURL) == URL(fileURLWithPath: path).absoluteString, "")
        }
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

    private func skim(_ tile: FootageTile, _ fraction: Double, _ flags: NSEvent.ModifierFlags = []) {
        let r = tile.picture
        tile.mouseMoved(with: footageMouse(tile, .mouseMoved, r.minX + fraction * r.width, r.midY, flags: flags))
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
        let slip = FakeDrag([], in: window), place = here
        grid.testBoard = slip.board
        for dx in 0...3 {
            let r = a.picture, x = r.midX + CGFloat(dx)
            a.mouseDown(with: footageMouse(a, .leftMouseDown, r.midX, r.midY))
            a.mouseDragged(with: footageMouse(a, .leftMouseDragged, x, r.midY))
            a.mouseUp(with: footageMouse(a, .leftMouseUp, x, r.midY))
        }
        grid.testBoard = nil
        check("A slip of up to three points in \(name) only selects", grid.picked == [a.item.id] && here == place && slip.board.pasteboardItems?.first == nil, here.rawValue)
        if here != place { go(to: place); return }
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
        b.search.selectText(nil)
        let query = b.search.stringValue
        let first = tile.image
        skim(tile, 0.25)
        let moved = await until { tile.image != nil && tile.image !== first }
        check("Skimming reads a different frame", moved && tile.fraction != nil, "\(tile.picture)")
        let beforeTyping = revision
        press(34, "i", [])
        press(31, "o", [])
        let typed = await until { b.search.stringValue == "io" }
        check("I and O over footage stay letters in search", typed && revision == beforeTyping && window?.firstResponder is NSText, b.search.stringValue)
        b.search.stringValue = query
        b.changed()
        window?.contentView?.layoutSubtreeIfNeeded()
        guard let tile = b.grid.tiles[0] else { return check("the searched file returns", false, query) }
        press(36, "\r", [])
        let focused = await until { self.window?.firstResponder === b.grid && b.grid.picked == [id] }
        check("Return from search picks the first result", focused, b.search.stringValue)
        skim(tile, 0.25)
        press(34, "i", [])
        _ = await until { tile.item.asset.marks != nil }
        skim(tile, 0.75)
        press(31, "o", [])
        let marked = await until { (tile.item.asset.marks?.end.seconds ?? .infinity) < tile.item.length }
        check("I and O mark the hovered file", marked && (tile.item.asset.marks?.start.seconds ?? 0) > 0, "\(String(describing: tile.item.asset.marks))")
        check("Marking a search result keeps the query and grid focus", marked && b.search.stringValue == query && window?.firstResponder === b.grid, b.search.stringValue)
        window?.makeFirstResponder(b.grid)
        skim(tile, 2 / tile.item.length, .option)
        press(34, "i", .option)
        let heardIn = await until { tile.item.asset.marks?.start == Time(seconds: 2) }
        skim(tile, 5 / tile.item.length, .option)
        press(31, "o", .option)
        let heardOut = await until { tile.item.asset.marks?.end == Time(seconds: 5) }
        check("Option-I and Option-O mark while listening", heardIn && heardOut && b.grid.listening, "\(String(describing: tile.item.asset.marks))")
        guard let range = tile.item.asset.marks else { b.showAll(); return }
        let reading = b.grid.scrub.active
        tile.mouseExited(with: footageMouse(tile, .mouseMoved, -1, -1))
        check("Leaving the picture stops the skim", reading && !b.grid.scrub.active && !b.grid.listening && b.grid.hovered == nil && tile.fraction == nil, "")
        guard let other = mediaPanel.rows.first(where: { $0.id != id }) else { return check("Two files to filter", false, "") }
        mediaPanel.select([id, other.id])
        let carried = lift(tile)
        let ids = project.flatMap { MediaPoolPanel.libraryFiles(carried.board, in: $0) }?.map(\.id)
        check("A filtered drag leaves hidden files behind", ids == [id], "\(String(describing: ids))")
        b.grid.finishDrag([])
        check("Cancelling a drag returns to the same footage", here == .footage && b.grid.picked.contains(id) && b.search.stringValue == query, here.rawValue)
        if here != .footage { go(to: .footage) }
        window?.makeFirstResponder(b.grid)
        let prior = project
        press(36, "\r", [])
        _ = await until { self.here == .edit && self.project != prior }
        let added = project?.tracks.flatMap(\.clips).filter { prior?.containsID($0.id) == false } ?? []
        check("Return adds only the filtered selection", added.map(\.asset) == [id], "\(added.map(\.asset))")
        if project != prior { _ = try await call("history.undo", [:]); _ = await until { self.project == prior } }
        go(to: .footage)
        guard let tile = b.grid.tiles[0] else { return check("Footage shows the result", false, "") }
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
        try await testPictureDrop(d, tile.item.asset, range, check)
        _ = try await call("media.mark", ["id": .string(id.raw)])
        _ = await until { self.mediaPanel.browser.grid.items.first { $0.id == id }?.asset.marks == nil }
        let library = mediaPanel.browser
        library.search.stringValue = "CLIP_0001"
        library.changed()
        window?.contentView?.layoutSubtreeIfNeeded()
        _ = try await call("player.seek", ["time": .number(0.25)])
        _ = await until { self.timeline.playhead > .zero }
        window?.makeFirstResponder(timeline)
        if let t = library.grid.tiles[0] { skim(t, 0.3) }
        let old = project
        press(36, "\r", [])
        let jumped = await until { self.timeline.playhead == .zero || self.project != old }
        check("Return over a library file still follows timeline focus", library.grid.hovered != nil && jumped && project == old && timeline.playhead == .zero, "\(timeline.playhead.seconds)")
        if project != old { _ = try await call("history.undo", [:]); _ = await until { self.project == old } }
        if let selected = project?.tracks.flatMap(\.clips).first, let app = NSApp.delegate as? AppDelegate {
            let oldSelection = timeline.selection, marks = timeline.markedRange, prior = revision
            timeline.select([selected.id])
            timeline.markedRange = (start: .zero, end: Time(seconds: 0.5))
            _ = await front(window)
            window?.makeFirstResponder(library.grid)
            mediaPanel.select([])
            await Hands.press("cmd+a")
            let cut = app.menuItem(for: #selector(NSText.cut(_:)))
            let delete = app.menuItem(for: #selector(NSText.delete(_:)))
            check("Select All in Media takes only filtered files and disables Cut",
                  library.grid.picked == [id] && timeline.selection == [selected.id] && cut.map(app.enabled) == false, "")
            for route in ["Delete", "Forward Delete", "Edit menu"] {
                // The sheet can be gone before its parent takes the keyboard again.
                let active = await front(window)
                let focused = window?.makeFirstResponder(library.grid) == true
                let enabled = delete.map(app.enabled) == true
                var sent = false
                if route == "Edit menu", let delete, let action = delete.action, enabled {
                    sent = NSApp.sendAction(action, to: delete.target, from: delete)
                } else if route == "Forward Delete" { await Hands.press("forwarddelete", repeats: 3) }
                else if route == "Delete" { await Hands.press("delete", repeats: 3) }
                let asked = await until { self.window?.attachedSheet != nil }
                if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
                _ = await until { self.window?.attachedSheet == nil }
                check("Cancel \(route) in Media leaves the film and marks alone", asked && revision == prior && timeline.selection == [selected.id]
                      && timeline.markedRange?.end == Time(seconds: 0.5),
                      "active \(active), grid \(focused), enabled \(enabled), sent \(sent), asked \(asked), revision \(prior) → \(revision), selection \(timeline.selection), marks \(String(describing: timeline.markedRange))")
            }
            mediaPanel.select([])
            check("Delete is unavailable without picked footage", delete.map(app.enabled) == false, "")
            timeline.select(Array(oldSelection))
            timeline.markedRange = marks
            mediaPanel.select([id])
        }
        try await testFootageKeys(id, check)
        library.showAll()
        if let file = library.grid.items.first(where: { $0.used }), let app = NSApp.delegate as? AppDelegate {
            mediaPanel.select([file.id])
            _ = await front(window)
            window?.makeFirstResponder(library.grid)
            let disabled = app.menuItem(for: #selector(NSText.delete(_:))).map(app.enabled) == false
            for key in ["delete", "forwarddelete"] {
                let before = message?.1
                await Hands.press(key, repeats: 3)
                check("Held \(key) explains why a used file stays", disabled && message?.1 != before
                      && message?.0 == "Every file is in use. Nothing to remove." && window?.attachedSheet == nil, message?.0 ?? "")
            }
        }
        testGroupDrag(mediaPanel.browser.grid, check)
        go(to: .footage)
        testGroupDrag(b.grid, check)
        go(to: .footage)
        for order in [FootageItem.Order.name, .reverseName] {
            b.sort.selectItem(withTitle: order.rawValue)
            b.changed()
            let first = Array(b.grid.items.prefix(3))
            mediaPanel.select(first.map(\.id))
            guard let tile = b.grid.tiles[0], let project else { return check("Sorted tiles", false, "") }
            let drag = lift(tile)
            let ids = MediaPoolPanel.libraryFiles(drag.board, in: project)?.map(\.id) ?? []
            check("Files travel in \(order.rawValue) order", ids.count == 3 && ids == first.map(\.id), "\(ids)")
            b.grid.finishDrag([])
        }
        b.sort.selectItem(at: 0)
        b.changed()
        mediaPanel.select([id])
    }

    private func testFootageKeys(_ id: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let library = mediaPanel.browser.grid
        guard let tile = library.tiles[0], tile.item.id == id, let before = project else { return check("A file to mark in Edit", false, "") }
        func steps() async -> Int { await runtime.editor.session?.revision ?? 0 }
        func undo(_ count: Int) async throws {
            for _ in 0..<count { _ = try await call("history.undo", [:]) }
            _ = await until { self.project == before }
        }
        func repeats(_ code: UInt16, _ key: String, _ flags: NSEvent.ModifierFlags = [], count: Int = 5) async throws {
            for _ in 0..<count {
                press(code, key, flags, again: true)
                try await Task.sleep(for: .milliseconds(40))
            }
            press(code, key, flags, up: true)
        }

        let start = await steps()
        let r = tile.picture
        let down = footageMouse(tile, .leftMouseDown, r.midX, r.midY)
        skim(tile, 0.5)
        _ = pressed("", down)
        tile.mouseDown(with: down)
        tile.mouseUp(with: footageMouse(tile, .leftMouseUp, r.midX, r.midY))
        press(34, "i", [])
        let clickedIn = await until { (tile.item.asset.marks?.start ?? .zero) > .zero }
        check("A click leaves I with the skim line", clickedIn, "")
        press(31, "o", [])
        let clickedOut = await until { (tile.item.asset.marks?.end.seconds ?? .infinity) < tile.item.length }
        check("A click leaves O with the skim line", clickedOut, "")
        try await undo(await steps() - start)
        library.leave(tile)
        if let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: down.locationInWindow, modifierFlags: [],
                                              timestamp: down.timestamp, windowNumber: down.windowNumber, context: nil,
                                              eventNumber: 0, trackingNumber: 0, userData: nil) {
            tile.mouseEntered(with: enter)
        }
        check("Scrolling a file under a still pointer leaves I and O alone", !library.take("i") && !library.take("o"), "")
        let range = timeline.markedRange
        timeline.markedRange = nil
        window?.makeFirstResponder(timeline)
        let initial = await steps()
        press(34, "i", [])
        let inFilm = await until { self.timeline.markedRange != nil }
        skim(tile, 0.3)
        try await repeats(34, "i")
        check("I held on the timeline stays there when the pointer crosses a file", inFilm && library.hovered === tile && project == before, "\(String(describing: tile.item.asset.marks))")
        if project != before { try await undo(await steps() - initial) }
        timeline.markedRange = range

        for flags in [NSEvent.ModifierFlags(), .option] {
            for (code, key) in [(UInt16(34), "i"), (UInt16(31), "o")] {
                let name = (flags.isEmpty ? "" : "Option-") + key.uppercased()
                let r = await steps()
                skim(tile, 0.4, flags)
                press(code, key, flags)
                let marked = await until { tile.item.asset.marks != nil }
                let first = tile.item.asset.marks
                check("marking in Edit with \(name) leaves the keyboard on the timeline", window?.firstResponder === timeline, "")
                skim(tile, 0.6, flags)
                if flags.contains(.option) {
                    timeline.markedRange = nil
                    press(code, key, [], again: true)
                    try await Task.sleep(for: .milliseconds(100))
                    check("Releasing Option during \(name) leaves the timeline unmarked", timeline.markedRange == nil, "")
                    timeline.markedRange = range
                }
                try await repeats(code, key, flags)
                let n = await steps() - r
                check("\(name) held keeps the frame where it was pressed", marked && n == 1 && tile.item.asset.marks == first, "\(n) steps")
                skim(tile, 0.4, flags)
                press(code, key, flags)
                try await Task.sleep(for: .milliseconds(100))
                let taps = await steps() - r
                if taps > 0 { _ = try await call("history.undo", [:]) }
                let back = await until { self.project == before && tile.item.asset.marks == nil }
                check("\(name) tapped again on the same frame still takes one undo", taps == 1 && back, "\(taps) steps")
                if !back, taps > 1 { try await undo(taps - 1) }
            }
        }
        library.leave(tile)

        let total = before.tracks.flatMap(\.clips).count
        for grid in [library, footagePlace.card.browser.grid] {
            let name = grid.compact ? "Edit" : "Footage"
            _ = try await call("player.seek", ["time": .number(before.duration.seconds)])
            _ = await until { self.timeline.playhead == before.duration }
            if !grid.compact { go(to: .footage) }
            mediaPanel.select([id])
            window?.makeFirstResponder(grid)
            let r = await steps()
            press(36, "\r", [])
            // One repeat before the switch to Edit, the rest afterwards.
            press(36, "\r", [], again: true)
            let added = await until { self.here == .edit && self.project != before }
            let at = timeline.playhead
            try await repeats(36, "\r", count: 4)
            let n = await steps() - r
            let clips = project?.tracks.flatMap(\.clips) ?? []
            let new = clips.first { $0.asset == id && !before.containsID($0.id) }
            let one = clips.count == total + 1 && new != nil
            check("Return held in \(name) adds once and takes the playhead to its end", added && n == 1 && one && at == new?.end && timeline.playhead == at,
                  "\(n) steps, \(at.seconds) to \(timeline.playhead.seconds)")
            window?.makeFirstResponder(library)
            press(36, "\r", [])
            let again = await until { self.project?.tracks.flatMap(\.clips).count == total + 2 }
            let count = await steps() - r
            check("Return pressed again after \(name) adds again", again && count == 2, "\(count) steps")
            try await undo(count)
        }

        go(to: .footage)
        let browser = footagePlace.card.browser, grid = browser.grid
        defer { browser.showAll(); go(to: .edit); timeline.markedRange = range }
        // Only the visible rows have tiles. Bring this file to the first row
        // even on a small screen, then wait for its picture to have a size.
        browser.search.stringValue = tile.item.name
        browser.changed()
        func visibleFile() -> FootageTile? {
            grid.tiles.values.first { $0.item.id == id && $0.window != nil && !$0.bounds.isEmpty && !$0.picture.isEmpty }
        }
        _ = await front(window)
        let ready = await until {
            self.window?.contentView?.layoutSubtreeIfNeeded()
            return visibleFile() != nil
        }
        guard ready, let file = visibleFile() else { return check("A file to mark before Return", false, "\(grid.items.count) files, \(grid.tiles.count) tiles") }
        mediaPanel.select([id])
        window?.makeFirstResponder(grid)
        timeline.markedRange = nil
        let prior = await steps()
        skim(file, 0.4)
        press(34, "i", [])
        let marked = await until { file.item.asset.marks != nil }
        press(36, "\r", [])
        let added = await until { self.here == .edit && self.project?.tracks.flatMap(\.clips).count == total + 1 }
        try await repeats(34, "i")
        check("I held across Return from Footage leaves the timeline unmarked", marked && added && timeline.markedRange == nil,
              "marked \(marked), added \(added)")
        try await undo(await steps() - prior)
    }

    private func testPictureDrop(_ drag: FakeDrag, _ asset: MediaAsset, _ range: TimeRange, _ check: (String, Bool, String) -> Void) async throws {
        guard let before = project else { return }
        for marked in [true, false] {
            let d = marked ? drag : FakeDrag([URL(fileURLWithPath: asset.path)], in: window)
            let took = playerView.performDragOperation(d)
            _ = await until { self.project != before }
            let clip = project?.tracks.flatMap(\.clips).first { $0.asset == asset.id && !before.containsID($0.id) }
            let want = marked ? range : TimeRange(start: .zero, duration: asset.info.duration)
            check(marked ? "The picture takes the marked range" : "The picture takes the whole Finder file",
                  took && clip?.sourceStart == want.start && clip?.duration == want.duration.snapped(to: before.settings.frameRate), "\(String(describing: clip?.duration))")
            if project != before { _ = try await call("history.undo", [:]); _ = await until { self.project == before } }
        }
        _ = try await call("plan.add", ["what": .string("Range"), "id": .string("range_card")])
        _ = await until { self.planPanel.plan.rows.contains { $0.card.id == "range_card" } }
        showPlan(card: "range_card")
        if let files = planPanel.controls["card.file"] as? NSPopUpButton {
            files.selectItem(withTitle: asset.name)
            files.sendAction(files.action, to: files.target)
        }
        let attached = await until { self.project?.plan.first { $0.id == "range_card" }?.takes.first?.asset == asset.id }
        let take = project?.plan.first { $0.id == "range_card" }?.takes.first
        check("Attach a file keeps its marks", attached && take?.from == range.start && take?.to == range.end, "\(String(describing: take))")
        _ = try await call("plan.remove", ["ids": .array([.string("range_card")])])
        go(to: .edit, tab: "Media")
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
