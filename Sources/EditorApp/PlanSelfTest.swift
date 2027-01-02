import AppKit
import EditorCore
import EditorKit

/// The self-test's part on the plan and comments.
extension MainWindowController {
    func testPlan(_ check: (String, Bool, String) -> Void) async throws {
        guard let clips = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips, let first = clips.first else { return check("a clip for the plan", false, "") }
        func plan() async -> [PlanCard] { await currentProject()?.plan ?? [] }
        func press(_ key: String) { ((commentsPanel.controls[key] ?? planPanel.controls[key]) as? NSButton)?.performClick(nil) }
        func type(_ key: String, _ value: String) {
            guard let c = commentsPanel.controls[key] ?? planPanel.controls[key] else { return }
            c.stringValue = value
            c.sendAction(c.action, to: c.target)
        }
        go(to: .plan, tab: "Board")
        try await testFirstShot(check)
        let presets = planPlace.start.presets
        if let template = runtime.editor.settings.current.planTemplates.first, !template.shots.isEmpty, !template.name.isEmpty {
            presets.selectItem(at: 1)
            presets.sendAction(presets.action, to: presets.target)
            let made = await until { self.project?.plan.map(\.what) == template.shots }
            if made { _ = try await call("history.undo", [:]) }
            let empty = await until { self.planPanel.plan.rows.isEmpty }
            check("a template adds its shots in one undo step", made && empty, template.name)
        }
        let list = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: list) }
        var notice = ""
        let emptyList = await planPanel.writeChecklist(to: list) { notice = $0 }
        check("An empty shot list asks for a card", !emptyList && notice.contains("Add a card"), notice)
        planPanel.addCard()
        var ok = await until { self.planPanel.plan.rows.count == 1 && self.planPanel.controls["card.what"] != nil }
        check("Add card opens an empty card", ok, "\(planPanel.controls.keys.sorted())")
        type("card.what", "The door")
        ok = await until { await plan().first?.what == "The door" }
        _ = await until { self.planPanel.plan.rows.first?.card.what == "The door" }
        let field = await steady { self.planPanel.controls["card.length"] as? ScrubNumberField }
        check("The shot length and film target scrub and can be cleared", field?.parseValue("") == 0
              && field?.formatted(0) == "" && field?.parseValue("1,5 s") == 1.5
              && field?.step == 0.5 && planPlace.bar.target.parseValue("") == 0, "")
        let target = planPlace.bar.target
        check("Both lengths accept seconds with a unit and keep their full typing limits",
              ["90 s", "90 S"].allSatisfy { target.parseValue($0) == 90 && field?.parseValue($0) == 90 }
              && target.limits.upperBound == Time.maxTimelineSeconds && field?.limits.upperBound == PlanCard.maxLength.seconds, "")
        func shiftDrag(_ f: ScrubNumberField) {
            window?.makeFirstResponder(nil)
            window?.contentView?.layoutSubtreeIfNeeded()
            let p = NSPoint(x: f.bounds.midX, y: f.bounds.midY)
            hand(.leftMouseDown, p, in: f, .shift)
            hand(.leftMouseDragged, NSPoint(x: p.x + 10, y: p.y), in: f, .shift)
            hand(.leftMouseUp, NSPoint(x: p.x + 10, y: p.y), in: f, .shift)
        }
        shiftDrag(target)
        let film = await until { (60...180).contains(self.project?.planTarget?.seconds ?? 0) }
        check("A ten-point Shift-drag from Any adds minutes to Target", film && !target.shy, target.stringValue)
        _ = try await call("plan.target", ["length": .number(0)])
        _ = await until { self.project?.planTarget == nil }
        if let shot = await steady({ self.planPanel.controls["card.length"] as? ScrubNumberField }) {
            shiftDrag(shot)
            let set = await until { (10...30).contains(self.project?.plan.first?.length?.seconds ?? 0) }
            check("A ten-point Shift-drag from Any adds seconds to Length", set && !shot.shy, shot.stringValue)
        } else { check("A shot length to drag", false, "") }
        if let shot = await steady({ self.planPanel.controls["card.length"] as? ScrubNumberField }) {
            await typeNumber("150", in: shot)
            self.press(126, "\u{f700}", [.numericPad, .function])
            let stepped = await until { self.project?.plan.first?.length == Time(seconds: 150.5) }
            check("Up steps a typed shot length past two minutes before Return", stepped, shot.stringValue)
            window?.makeFirstResponder(nil)
        } else { check("A shot length to step", false, "") }
        _ = await steady { self.planPanel.controls["card.length"] as? ScrubNumberField }
        type("card.length", "1.5")
        let length = await until { await plan().first?.length == Time(seconds: 1.5) }
        check("a card is filled in by hand", ok && length, "\(await plan())")
        _ = try await call("plan.add", ["what": .string("The hill"), "id": .string("card_hill"), "length": .number(3)])
        ok = await until { self.planStrip.plan.missing.count == 2 }
        check("cards without footage are missing in the window and for an agent", ok && !planStrip.isHidden, "\(planStrip.plan.summary)")
        guard let door = await plan().first else { return }

        let badName = await planPanel.writeChecklist(to: list.appendingPathExtension("pdf")) { notice = $0 }
        check("An unsupported checklist name suggests a file extension", !badName && notice.contains(".txt"), notice)
        var messages: [String] = []
        let saved = await planPanel.writeChecklist(to: list) { messages.append($0) }
        check("The shot list says when it is saving and saved", saved && messages == ["Saving the shot list…", "Shot list saved."], "\(messages)")
        let failed = await planPanel.writeChecklist(to: list.appendingPathComponent("list.txt")) { messages.append($0) }
        check("A failed save suggests a writable folder", !failed && messages.last?.contains("folder you can write to") == true, "\(messages)")

        try await testShotFootage(door.id, check)
        try await testBoard(door.id, check)
        planPanel.show(card: door.id)
        timeline.select([first.id])
        _ = await until { self.planPanel.controls["card.attach"] != nil }
        press("card.attach")
        ok = await until { self.planStrip.plan.rows.first?.state == .inCut }
        let missing = try await call("plan.get", [:])["missing"]?.arrayValue?.compactMap(\.stringValue)
        check("Attach selected clips fills the card", ok && missing == ["card_hill"], "\(missing ?? [])")

        // The second card dragged in front of the first.
        go(to: .edit)
        window?.contentView?.layoutSubtreeIfNeeded()
        timeline.zoomToFit()
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: planStrip.convert(NSPoint(x: x, y: 20), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        if planStrip.plan.rows.count == 2 {
            let a = planStrip.rect(of: planStrip.plan.rows[1]).midX, b = planStrip.rect(of: planStrip.plan.rows[0]).minX + 1
            planStrip.mouseDown(with: mouse(.leftMouseDown, a))
            for k in 1...3 { planStrip.mouseDragged(with: mouse(.leftMouseDragged, a + (b - a) * CGFloat(k) / 3)) }
            planStrip.mouseUp(with: mouse(.leftMouseUp, b))
        }
        ok = await until { await plan().map(\.id) == ["card_hill", door.id] }
        check("dragging a card above the timeline moves it in the plan", ok && planPanel.open == "card_hill", "\(await plan().map(\.what))")

        try await testCardLanding(check)

        // An agent's suggestion waits for a yes.
        try await EditContext.$current.withValue(EditContext(author: Author(kind: .agent, name: "helper", id: "selftest"))) {
            try await EditContext.recording {
                _ = try await self.call("plan.attach", ["card": .string("card_hill"), "clips": .array([.string(first.id.raw)]), "suggest": .string("same light")])
            }
        }
        let take = await plan().first?.takes.first?.id.raw ?? ""
        go(to: .plan)
        ok = await until { self.planPanel.controls["take.drop.\(take)"] != nil }
        press("take.drop.\(take)")
        let gone = await until { await plan().first?.takes.isEmpty == true }
        check("a suggestion of an agent is turned down in the panel", ok && gone, "\(await plan().first?.takes ?? [])")

        // A comment follows its moment.
        let at = first.start + Time(seconds: min(0.4, first.duration.seconds / 2)).snapped(to: .fps30)
        _ = try await call("player.seek", ["time": .number(at.seconds)])
        _ = await until { self.timeline.playhead == at }
        showComment(nil)
        type("comment.new", "Hold this longer")
        ok = await until { self.project?.comments.count == 1 }
        guard let note = project?.comments.first else { return check("a comment at the playhead", false, "") }
        check("a comment is pinned to the playhead", ok && note.pin?.clip == first.id && note.by == nil, "\(note)")
        _ = try await call("player.seek", ["time": .number(0)])
        editPlace.tab = "Media"
        if let p = timeline.commentPoint(note.id) {
            let e = NSEvent.mouseEvent(with: .leftMouseDown, location: timeline.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            timeline.mouseDown(with: e)
        }
        ok = await until { self.editPlace.library.tab == "Comments" && self.timeline.playhead == at }
        check("a click on its bubble goes there and opens it", ok, "\(timeline.playhead.seconds) \(at.seconds)")
        type("comment.reply.\(note.id)", "Done")
        ok = await until { self.project?.comments.first?.replies == [.init(text: "Done")] && self.commentsPanel.controls["comment.resolve.\(note.id)"] != nil }
        press("comment.resolve.\(note.id)")
        let resolved = await until { self.project?.comments.first?.resolved == true && self.timeline.commentPoint(note.id) == nil }
        check("a comment is answered and resolved", ok && resolved, "\(String(describing: project?.comments.first))")
        _ = try await call("plan.remove", ["ids": .array([.string("card_hill"), .string(door.id.raw)])])
        ok = await until { self.planStrip.isHidden }
        check("without a plan the timeline has its room back", ok, "")
        timeline.select([])
    }
}
