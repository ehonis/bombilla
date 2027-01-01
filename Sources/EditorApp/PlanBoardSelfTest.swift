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

    func testBoard(_ first: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        try await testPictureRetry(check)
        let board = planPlace.board
        window?.contentView?.layoutSubtreeIfNeeded()
        board.fit()
        func key(_ code: UInt16, _ s: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window?.windowNumber ?? 0, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!
        }
        let before = await currentProject(), revision = await runtime.editor.session?.revision ?? 0
        let cards = board.accessibilityChildren() as? [PlanElement] ?? []
        let hill = cards.last
        check("each shot can be read and selected with VoiceOver",
              cards.count == 2 && hill?.accessibilityRole() == .button && hill?.accessibilityLabel()?.contains("The hill") == true
                && hill?.accessibilityFrame().isEmpty == false && hill?.accessibilityPerformPress() == true
                && hill?.isAccessibilitySelected() == true && board.selected == "card_hill", "\(cards.count) shots")
        guard let to = board.liftSecondCard() else { return check("two cards on the board", false, "") }
        let parted = board.drag?.gap == 0 && board.position(0, CACurrentMediaTime() + Glide.seconds) == board.frames[1]
        board.keyDown(with: key(53, "\u{1b}"))
        board.mouseUp(with: board.event(.leftMouseUp, at: to))
        let untouched = await currentProject() == before
        check("the board parts for a card and Escape puts it back", parted && untouched && board.drag == nil, "\(board.frames)")
        _ = board.liftSecondCard()
        board.mouseUp(with: board.event(.leftMouseUp, at: to))
        let moved = await until { self.project?.plan.map(\.id) == ["card_hill", first] }
        let reordered = board.accessibilityChildren() as? [PlanElement]
        check("VoiceOver follows a shot when it moves", reordered?.first === hill && hill?.accessibilityLabel()?.hasPrefix("Shot 1,") == true, hill?.accessibilityLabel() ?? "")
        let steps = (await runtime.editor.session?.revision ?? 0) - revision
        _ = try await call("history.undo", [:])
        let undone = await until { self.project == before }
        check("one undo puts the card back in story order", moved && steps == 1 && undone, "\(steps) steps")

        board.keyDown(with: key(123, "\u{f702}", [.option, .command]))
        let byKey = await until { self.project?.plan.map(\.id) == ["card_hill", first] }
        if byKey { _ = try await call("history.undo", [:]) }
        let restored = await until { self.project == before }
        check("the keyboard moves the same shot without changing the cut", byKey && restored, "\(board.picked as Any)")

        let target = planPlace.bar.target
        window?.makeFirstResponder(target)
        if let editor = target.currentEditor() {
            editor.selectAll(nil)
            editor.keyDown(with: key(21, "4"))
            editor.keyDown(with: key(36, "\r"))
        }
        let set = await until { self.project?.planTarget == Time(seconds: 4) }
        check("Return sets the film target", set, target.stringValue)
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
        _ = try await call("project.close", [:])
        _ = await until { self.project == nil }
        _ = try await call("project.open", ["path": .string(url.path)])
        let back = await until { self.project?.plan.first?.shotOnDay == true && self.planPanel.plan.rows.count == 2 }
        let reopened = await currentProject()
        check("a filming tick survives a reopen without attaching footage or editing the cut",
              ticked && back && reopened?.plan.first?.takes.isEmpty == true && reopened?.tracks == before?.tracks, "\(ticked) \(back)")
        go(to: .plan, tab: "Board")
        _ = try await call("plan.target", ["length": .number(0)])
    }
}
