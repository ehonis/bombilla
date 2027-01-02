import AppKit
import EditorCore
import EditorKit

extension PlanBoard {
    func event(_ kind: NSEvent.EventType, at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: kind, location: convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                          windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    /// Leaves the card in the hand for a picture, Escape or mouse-up.
    func liftSecondCard() -> NSPoint? {
        guard frames.count > 1 else { return nil }
        let a = frames[1], b = frames[0]
        let from = NSPoint(x: a.midX, y: a.minY + 70)
        let to = NSPoint(x: b.midX + b.width * 0.3, y: b.minY + 128)
        mouseDown(with: event(.leftMouseDown, at: from))
        mouseDragged(with: event(.leftMouseDragged, at: to))
        return to
    }
}

extension MainWindowController {
    private func testPictureRetry(_ check: (String, Bool, String) -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        var card = PlanCard(id: "card_offline", what: "A reference")
        card.reference = url.path
        let cache = PlanPictures(retryDelay: .milliseconds(200))
        var draws = 0
        cache.changed = { draws += 1 }
        _ = cache.picture(card, owner: self)
        let missed = await until { draws > 0 }
        try NSImage(systemSymbolName: "star", accessibilityDescription: nil)?.tiffRepresentation?.write(to: url)
        let recovered = await until { draws > 1 && cache.picture(card, owner: self) != nil }
        check("a missing picture returns at the same path without reopening", missed && recovered, "\(draws) redraws")
    }

    private func boardKey(_ code: UInt16, _ s: String, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window?.windowNumber ?? 0, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: repeatKey, keyCode: code)!
    }

    private func testDrops(_ check: (String, Bool, String) -> Void) async throws {
        let b = planPlace.board, rect = b.frames[0], last = b.frames[1], before = project
        let down = NSPoint(x: rect.midX, y: rect.midY)
        for (name, point) in [("below", NSPoint(x: rect.midX, y: last.maxY + 24)),
                              ("right of", NSPoint(x: b.visibleRect.maxX - 6, y: rect.midY)),
                              ("outside", NSPoint(x: b.visibleRect.maxX + 6, y: rect.midY))] {
            b.mouseDown(with: b.event(.leftMouseDown, at: down))
            b.mouseDragged(with: b.event(.leftMouseDragged, at: NSPoint(x: last.midX, y: last.midY)))
            b.mouseDragged(with: b.event(.leftMouseDragged, at: point))
            let gap = b.drag?.gap, rev = revision
            b.mouseUp(with: b.event(.leftMouseUp, at: point))
            await b.edit?.value
            let moved = revision == rev + 1 && b.rows.first?.card.id == "card_hill"
            let ok = name == "outside" ? gap == nil && revision == rev : gap == 1 && moved
            if moved { _ = try await call("history.undo", [:]) }
            let restored = await until { self.project == before }
            check("drop \(name) the last row follows the gap", ok && restored, "\(point) in \(b.visibleRect), gap \(String(describing: gap))")
        }
    }

    private func testBoardKeys(_ check: (String, Bool, String) -> Void) async {
        let b = planPlace.board, session = await runtime.editor.session
        let extras = (3...60).map { EntityID("shot_\($0)") }
        await perform(extras.map { AddCard(what: $0.raw, id: $0) }, in: session)
        guard b.rows.count == 60 else { return check("60 cards", false, "") }
        window?.makeFirstResponder(b)
        planPanel.show(card: "shot_45")
        let y = b.visibleRect.minY
        b.keyDown(with: boardKey(51, "\u{7f}"))
        await b.edit?.value
        b.keyDown(with: boardKey(51, "\u{7f}", repeatKey: true))
        await b.edit?.value
        let next = b.selected == "shot_46" && b.rows.count == 59 && y > 0 && b.visibleRect.minY == y
        b.keyDown(with: boardKey(51, "\u{7f}"))
        await b.edit?.value
        let twice = b.selected == "shot_47" && b.rows.count == 58 && b.rows[44].card.id == "shot_47"
        planPanel.show(card: "shot_60")
        b.keyDown(with: boardKey(117, "\u{f728}"))
        await b.edit?.value
        check("Delete stays in place, ignores repeat and steps back at the end", next && twice && b.selected == "shot_59", "\(next), \(twice), \(String(describing: b.selected))")
        let right = boardKey(124, "\u{f703}", [.option, .command])
        let rev = revision
        b.keyDown(with: right)
        await b.edit?.value
        var wins = 0
        for _ in 0..<10 {
            let id = b.rows[2].card.id
            planPanel.show(card: id)
            for _ in 0..<5 { b.keyDown(with: right) }
            await b.edit?.value
            if b.rows[7].card.id == id { wins += 1 }
        }
        check("ten runs of five quick moves, no step past the end", wins == 10 && revision == rev + 50, "\(wins) runs, \(revision - rev) steps")
        let remaining = b.rows.map(\.card.id).filter { extras.contains($0) }
        await perform([RemoveCards(ids: remaining)], in: session)
    }

    private func testNotesTab(_ check: (String, Bool, String) -> Void) async {
        var opened = 0
        for from in [PlaceName.edit, .plan] {
            for way in 0..<3 {
                go(to: .plan, tab: "Board")
                if from == .edit { go(to: .edit) }
                switch way {
                case 0: (NSApp.delegate as? AppDelegate)?.showNotes(nil)
                case 1: _ = NSApp.mainMenu?.performKeyEquivalent(with: boardKey(45, "n", [.command, .option]))
                default: _ = try? await call("ui.window", ["window": .string("notes")])
                }
                if here == .plan && planPlace.tab == "Agent notes" { opened += 1 }
            }
        }
        let board = planPlace.board
        window?.makeFirstResponder(board)
        board.keyDown(with: boardKey(36, "\r"))
        check("menu, shortcut and tool show Agent notes, Return shows Card", opened == 6 && planPlace.tab == "Board", "\(opened) of 6")
        go(to: .plan, tab: "Board")
        window?.makeFirstResponder(board)
    }

    private func testTakeMarks(_ card: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let asset = project?.media.first(where: { $0.info.duration.seconds >= 34 && $0.info.video != nil }) else {
            return check("source for a take", false, "")
        }
        let session = await runtime.editor.session
        await perform([AttachToCard(card: card, media: asset.id, from: Time(seconds: 3), to: Time(seconds: 6))], in: session)
        planPanel.show(card: card)
        window?.contentView?.layoutSubtreeIfNeeded()
        guard let strip = planPanel.content.arrangedSubviews.compactMap({ $0 as? PlanTake }).first,
              let id = project?.plan.first?.takes.first?.id else { return check("a strip to mark", false, "") }
        func mouse(_ type: NSEvent.EventType, _ seconds: Double, plus: CGFloat = 0) -> NSEvent {
            let point = NSPoint(x: strip.bounds.width * seconds / asset.info.duration.seconds + plus, y: 20)
            return NSEvent.mouseEvent(with: type, location: strip.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func range(_ a: Double, _ b: Double) -> Bool {
            let t = project?.plan.first?.takes.first
            return t?.from == Time(seconds: a) && t?.to == Time(seconds: b)
        }
        func drag(_ a: Double, _ b: Double, plus: CGFloat = 0) {
            strip.mouseDown(with: mouse(.leftMouseDown, a))
            strip.mouseDragged(with: mouse(.leftMouseDragged, b, plus: plus))
            strip.mouseUp(with: mouse(.leftMouseUp, b, plus: plus))
        }
        let rev = revision, mark = strip.mark
        var sent = false
        strip.mark = { a, b in sent = true; mark?(a, b) }
        drag(9, 9, plus: 2)
        strip.mark = mark
        let after = await session?.revision
        check("a two-point slide makes no edit", !sent && after == rev && range(3, 6), "\(rev) to \(String(describing: after))")
        strip.mouseDown(with: mouse(.leftMouseDown, 5))
        strip.mouseUp(with: mouse(.leftMouseUp, 5))
        window?.sendEvent(boardKey(34, "i"))
        let marked = await until { range(5, 6) }
        let focused = window?.firstResponder === strip
        strip.mouseMoved(with: mouse(.mouseMoved, 5.2))
        window?.sendEvent(boardKey(31, "o"))
        let both = await until { range(5, 5.2) }
        check("I then O keeps the same strip in focus", marked && focused && both && window?.firstResponder === strip, "\(marked) \(focused) \(both)")
        if !both { await perform([AttachToCard(card: card, take: id, from: Time(seconds: 5), to: Time(seconds: 5.2))], in: session) }
        drag(5.2, 8)
        let out = await until { range(5, 8) }
        await perform([AttachToCard(card: card, take: id, from: Time(seconds: 5), to: Time(seconds: 5.2))], in: session)
        drag(5, 2)
        let start = await until { range(2, 5.2) }
        check("both ends of a short take can be dragged separately", out && start, "in \(start), out \(out)")
        await perform([DetachFromCard(card: card, takes: [id])], in: session)
    }

    private func testStillDrop(_ card: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.white.setFill(); r.fill(); return true }
        guard let data = img.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else { return check("a still picture", false, "") }
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        let b = planPlace.board, drag = FakeDrag([url], in: window)
        let r = b.frames[0]
        drag.draggingLocation = b.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        func drop(_ label: String) -> Bool {
            b.draggingEntered(drag) == .copy && b.dropLabel == label && b.performDragOperation(drag)
        }
        _ = try await call("media.import", ["paths": .array([.string(url.path)])])
        _ = await until { self.project?.media.contains { $0.path == url.path } == true }
        guard let still = project?.media.first(where: { $0.path == url.path }) else { return check("a library picture", false, url.path) }
        let outside = drop("Set reference")
        let ref = await until { self.project?.plan.first?.reference == url.path }
        let loaded = await until { b.rows.first.map { b.images.picture($0.card, owner: self)?.reference == true } == true }
        let corner = NSRect(x: r.maxX - 27, y: r.minY + 8, width: 20, height: 18)
        var dark = 0
        if let image = b.bitmapImageRepForCachingDisplay(in: corner) {
            b.cacheDisplay(in: corner, to: image)
            for x in 0..<image.pixelsWide {
                for y in 0..<image.pixelsHigh where (image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.6 { dark += 1 }
            }
        }
        check("The reference icon has a dark backing on white", loaded && dark > 50, "\(dark) dark pixels")
        let narrow = NSRect(x: 0, y: 0, width: 124, height: 320)
        let right = PlanBoard.titleRight(narrow, pad: 7, mustHave: true)
        check("A narrow title leaves room before the star", narrow.maxX - 17 - right >= 12, "")
        drag.board.clearContents()
        drag.board.writeObjects([MediaPoolPanel.writer(still)])
        check("the board accepts the library drag type", b.registeredDraggedTypes.contains(MediaPoolPanel.fileType), "\(b.registeredDraggedTypes)")
        let inside = drop("Attach footage")
        let take = await until { self.project?.plan.first?.takes.map(\.asset) == [still.id] }
        check("a picture from outside is a reference, a library still is footage", outside && ref && inside && take, b.dropLabel)
        if let id = project?.plan.first?.takes.first?.id {
            _ = try await call("plan.detach", ["card": .string(card.raw), "takes": .array([.string(id.raw)])])
        }
        _ = try await call("plan.update", ["id": .string(card.raw), "reference": .string("")])
    }

    func testBoard(_ first: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        try await testPictureRetry(check)
        let board = planPlace.board
        window?.contentView?.layoutSubtreeIfNeeded()
        board.fit()
        let before = await currentProject(), revision = await runtime.editor.session?.revision ?? 0
        let cards = board.accessibilityChildren() as? [PlanElement] ?? []
        let hill = cards.last
        check("each shot can be read and selected with VoiceOver",
              cards.count == 2 && hill?.accessibilityRole() == .button && hill?.accessibilityLabel()?.contains("The hill") == true
                && hill?.accessibilityFrame().isEmpty == false && hill?.accessibilityPerformPress() == true
                && hill?.isAccessibilitySelected() == true && board.selected == "card_hill", "\(cards.count) shots")
        guard let to = board.liftSecondCard() else { return check("two cards on the board", false, "") }
        let parted = board.drag?.gap == 0 && board.position(0, CACurrentMediaTime() + Glide.seconds) == board.frames[1]
        board.keyDown(with: boardKey(53, "\u{1b}"))
        let escaped = board.drag == nil
        if !escaped { board.cancel() }
        board.mouseUp(with: board.event(.leftMouseUp, at: to))
        let untouched = await currentProject() == before
        check("the board parts for a card and Escape puts it back", parted && escaped && untouched, "\(board.frames)")
        _ = board.liftSecondCard()
        board.mouseUp(with: board.event(.leftMouseUp, at: to))
        let moved = await until { self.project?.plan.map(\.id) == ["card_hill", first] }
        let reordered = board.accessibilityChildren() as? [PlanElement]
        check("VoiceOver follows a shot when it moves", reordered?.first === hill && hill?.accessibilityLabel()?.hasPrefix("Shot 1,") == true, hill?.accessibilityLabel() ?? "")
        let steps = (await runtime.editor.session?.revision ?? 0) - revision
        _ = try await call("history.undo", [:])
        let undone = await until { self.project == before }
        check("one undo puts the card back in story order", moved && steps == 1 && undone, "\(steps) steps")

        board.keyDown(with: boardKey(123, "\u{f702}", [.option, .command]))
        let byKey = await until { self.project?.plan.map(\.id) == ["card_hill", first] }
        if byKey { _ = try await call("history.undo", [:]) }
        let restored = await until { self.project == before }
        check("the keyboard moves the same shot without changing the cut", byKey && restored, "\(board.picked as Any)")

        try await testDrops(check)
        await testBoardKeys(check)
        await testNotesTab(check)
        try await testTakeMarks(first, check)
        try await testStillDrop(first, check)
        let target = planPlace.bar.target
        window?.makeFirstResponder(target)
        if let editor = target.currentEditor() {
            editor.selectAll(nil)
            editor.keyDown(with: boardKey(21, "4"))
            editor.keyDown(with: boardKey(36, "\r"))
        }
        let set = await until { self.project?.planTarget == Time(seconds: 4) }
        check("Return sets the film target", set, target.stringValue)
        for (typed, seconds, shown) in [("1:30", 90.0, "1:30"), ("1,5", 1.5, "1.5"), ("90", 90, "1:30"), ("abc", 90, "1:30")] {
            window?.makeFirstResponder(target)
            if let editor = target.currentEditor() {
                editor.selectAll(nil)
                editor.insertText(typed)
                editor.keyDown(with: boardKey(36, "\r"))
            }
            let ok = await until { self.project?.planTarget == Time(seconds: seconds) && target.stringValue == shown }
            check("film target reads \(typed)", ok, target.stringValue)
        }
        window?.makeFirstResponder(target)
        if let editor = target.currentEditor() {
            editor.selectAll(nil)
            editor.insertText("12:00")
            editor.keyDown(with: boardKey(126, "\u{F700}", [.numericPad, .function]))
        }
        let typedStep = await until { self.project?.planTarget == Time(seconds: 721) }
        check("Up steps a typed target past ten minutes before Return", typedStep, target.stringValue)
        window?.makeFirstResponder(nil)
        _ = try await call("plan.target", ["length": .number(720)])
        _ = await until { target.stringValue == "12:00" }
        window?.makeFirstResponder(target)
        target.currentEditor()?.keyDown(with: boardKey(126, "\u{F700}", [.numericPad, .function]))
        let stepped = await until { self.project?.planTarget == Time(seconds: 721) && target.stringValue == "12:01" }
        check("Up on a twelve-minute target adds one second", stepped, target.stringValue)
        go(to: .plan, tab: "On the day")
        window?.contentView?.layoutSubtreeIfNeeded()
        guard let rect = board.frames.first, let url = await runtime.editor.session?.url else { return check("a filming list", false, "") }
        let boxes = (board.accessibilityChildren() as? [PlanElement] ?? []).filter { $0.accessibilityRole() == .checkBox }
        let box = boxes.first
        let pressed = box?.accessibilityPerformPress() == true
        let checked = await until { (box?.accessibilityValue() as? NSNumber)?.boolValue == true }
        if checked { _ = box?.accessibilityPerformPress() }
        let cleared = await until { self.project?.plan.first?.shotOnDay == false }
        check("VoiceOver can check and uncheck each filming row", boxes.count == 2 && pressed && checked && cleared, "\(boxes.count) checkboxes")
        let point = NSPoint(x: rect.minX + 27, y: rect.midY)
        board.mouseDown(with: board.event(.leftMouseDown, at: point))
        board.mouseUp(with: board.event(.leftMouseUp, at: point))
        let ticked = await until { self.project?.plan.first?.shotOnDay == true }
        testShootList(check)
        footagePlace.link.find(first)
        _ = try await call("project.close", [:])
        _ = await until { self.project == nil }
        _ = try await call("project.open", ["path": .string(url.path)])
        let back = await until { self.project?.plan.first?.shotOnDay == true && self.planPanel.plan.rows.count == 2 }
        let reopened = await currentProject()
        check("a shot search cannot cross project sessions", footagePlace.link.shot == nil, "")
        check("a filming tick survives a reopen without attaching footage or editing the cut",
              ticked && back && reopened?.plan.first?.takes.isEmpty == true && reopened?.tracks == before?.tracks, "\(ticked) \(back)")
        go(to: .plan, tab: "Board")
        _ = try await call("plan.target", ["length": .number(0)])
    }
}
