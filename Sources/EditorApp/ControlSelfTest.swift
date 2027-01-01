import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on the inspector's controls, worked as a person does:
/// text goes through the real field editor, keys and the mouse through the window,
/// drags in small steps. Whatever is set is one undo step, and only one.
/// A control that is missing fails its check.
extension MainWindowController {
    /// Puts a key in the app's queue, so it passes the window's key monitor.
    func post(key code: UInt16) {
        let text: [UInt16: String] = [36: "\r", 48: "\t", 51: "\u{7f}", 53: "\u{1b}", 123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}"]
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                           context: nil, characters: text[code] ?? "", charactersIgnoringModifiers: text[code] ?? "", isARepeat: false, keyCode: code) else { continue }
            NSApp.postEvent(e, atStart: false)
        }
    }

    func mouse(_ type: NSEvent.EventType, _ p: NSPoint, in v: NSView, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: v.convert(p, to: nil), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    /// Where the mouse is in the window: a control can be gone from it before the button is let go.
    private static var mouseAt = NSPoint.zero

    /// Another app can come to the front while this runs. A window behind it keeps a press
    /// for coming forward, and what is typed next would be taken for shortcuts.
    func comeForward() {
        guard let window, !window.isKeyWindow || !NSApp.isActive else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let end = Date().addingTimeInterval(2)
        while !window.isKeyWindow || !NSApp.isActive, Date() < end {
            if let e = NSApp.nextEvent(matching: [.appKitDefined, .systemDefined], until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
        }
    }

    /// Gives the window an event of the mouse, as the system does. Who gets it, and what a
    /// press does to the keyboard first, is the window's to say, and part of what is checked.
    func hand(_ type: NSEvent.EventType, _ p: NSPoint, in v: NSView, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if type == .leftMouseDown { comeForward() }
        if type == .leftMouseDown, v.enclosingScrollView != nil {
            v.scrollToVisible(v.bounds)
            window?.contentView?.layoutSubtreeIfNeeded()
        }
        if v.window != nil { Self.mouseAt = v.convert(p, to: nil) }
        let at = Self.mouseAt, number = window?.windowNumber ?? 0
        @Sendable func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: number, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        // Text that gets a press waits for the release before it returns. Where it
        // should not have got one, the check fails instead of waiting for good.
        let rescue = Timer(timeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { NSApp.postEvent(event(.leftMouseUp), atStart: false) } }
        if type == .leftMouseDown { RunLoop.main.add(rescue, forMode: .common) }
        window?.sendEvent(event(type))
        rescue.invalidate()
    }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    func steps() async -> Int { Int(await runtime.editor.session?.revision ?? 0) }

    /// A control of a panel once the panel is no longer being built again: every
    /// change does that, and two changes close together do it twice.
    func steady<V: NSView>(_ find: () -> V?) async -> V? {
        var v: V?
        _ = await until {
            v = find()
            await pause(0.3)
            return v != nil && v === find()
        }
        return v
    }

    /// Clicks into a number, types and presses a key; returns the undo steps it made.
    func enter(_ text: String, into key: String, end code: UInt16) async -> Int? {
        // The field comes last: while this waits, the panel can put another in its place.
        let before = await steps()
        window?.contentView?.layoutSubtreeIfNeeded()
        guard let f = clipPanel.controls[key] as? ScrubNumberField else { return nil }
        let p = NSPoint(x: f.bounds.midX, y: f.bounds.midY)
        if f.isEditingText {
            // The text itself then waits for the mouse-up, and only looks for it in the queue.
            NSApp.postEvent(mouse(.leftMouseUp, p, in: f), atStart: false)
            hand(.leftMouseDown, p, in: f)
        } else {
            hand(.leftMouseDown, p, in: f)
            hand(.leftMouseUp, p, in: f)
        }
        guard let editor = window?.firstResponder as? NSTextView, editor.delegate === f else { return nil }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        post(key: code)
        _ = await until { await self.steps() != before }
        await pause(0.4)
        return await steps() - before
    }

    /// Drags a number sideways, a point at a time; returns the undo steps it made.
    private func scrub(_ key: String, by dx: Int) async -> Int? {
        let before = await steps()
        guard let f = clipPanel.controls[key] as? ScrubNumberField else { return nil }
        // In a number being typed in a drag selects text, and waits for a mouse-up.
        if f.isEditingText { window?.makeFirstResponder(nil) }
        let p = NSPoint(x: f.bounds.midX, y: f.bounds.midY)
        hand(.leftMouseDown, p, in: f)
        for i in 1...dx {
            hand(.leftMouseDragged, NSPoint(x: p.x + CGFloat(i), y: p.y), in: f)
            if i % 5 == 0 { await pause(0.02) }
        }
        hand(.leftMouseUp, NSPoint(x: p.x + CGFloat(dx), y: p.y), in: f)
        _ = await until { await self.steps() != before }
        await pause(0.4)
        return await steps() - before
    }

    func testControls(_ check: (String, Bool, String) -> Void) async throws {
        guard let main = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first else { return check("a clip for the controls", false, "") }
        let ids: JSONValue = .array([.string(main.id.raw)])
        let t = main.start + Time(seconds: min(0.5, main.duration.seconds / 2)).snapped(to: .fps30)
        _ = try await call("player.seek", ["time": .number(t.seconds)])
        _ = await until { self.timeline.playhead == t }
        comeForward()
        if let plain = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first(where: { $0.keyframes.isEmpty }) {
            try await testFineDrags(plain.id, check)
            try await testKeyframeNavigation(plain, check)
            timeline.select([main.id])
        } else { check("An unanimated clip for fine drags", false, "") }
        try await testNumbers(main, ids, check)
        try await testControlKeys(main, ids, check)
        try await testCrop(main, ids, check)
        try await testLivePreview(main, ids, check)
        try await testEffectControls(main, ids, check)
        try await testOutOfView(main, ids, check)
        try await testEscapeOnTimeline(main, ids, check)
        try await testPicturePlaces(main, ids, check)
        try await testGestures(main, ids, check)
        _ = try await call("clip.setMask", ["ids": ids, "remove": .bool(true)])
        playerView.overlay.exitSpecialMode()
        timeline.select([])
    }

    // MARK: numbers

    private func testNumbers(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        showTab("Clip")
        func made(_ args: [String: JSONValue]) async throws -> (layer: EntityID, clip: EntityID) {
            let r = try await call("layer.create", args.merging(["start": .number(main.start.seconds), "duration": .number(1)]) { $1 })
            return (EntityID(r["layer"]?["id"]?.stringValue ?? ""), EntityID(r["layer"]?["clips"]?.arrayValue?.first?["id"]?.stringValue ?? ""))
        }
        let title = try await made(["engine": .string("text")])
        let page = try await made(["engine": .string("html"), "files": .object(["index.html": .string("<!DOCTYPE html><p>hit</p>")]),
                                   "params": .array([.object(["name": .string("hit"), "kind": .string("time"), "value": .number(0.2)])])])
        func param(_ layer: EntityID, _ name: String) async -> ParamValue? { await currentProject()?.media.first { $0.id == layer }?.layer?[name] }
        func open(_ id: EntityID, _ key: String) async {
            _ = await until { self.clip(self.project, id) != nil }
            timeline.select([id])
            _ = await until { self.lastPanelTarget == [id] && self.clipPanel.controls[key] is ScrubNumberField }
            await pause(0.3)
        }
        await open(title.clip, "param.size")
        let idle = (clipPanel.controls["param.size"] as? ScrubNumberField)?.isEditingText
        check("a number is not typed in before it is clicked", idle == false, "\(String(describing: idle))")
        var n = [await enter("144", into: "param.size", end: 36)]
        let editor = window?.firstResponder as? NSTextView
        check("Return keeps the keyboard in the number, all of it selected", editor?.delegate === clipPanel.controls["param.size"] && editor?.selectedRange().length == editor?.string.utf16.count && editor != nil,
              "\(editor?.string ?? "nobody is typing"), \(String(describing: editor?.selectedRange()))")
        n.append(await enter("150", into: "param.size", end: 48))
        let now = window?.firstResponder, field = clipPanel.controls["param.size"] as? ScrubNumberField
        let there = ((now as? NSTextView)?.delegate as? NSView) ?? (now as? NSView)
        check("Tab takes the keyboard on to the next control", field?.isEditingText == false && there !== field && there?.isDescendant(of: clipPanel) == true,
              "at \(there.map { "\($0.className) \($0.identifier?.rawValue ?? "")" } ?? "nothing"), typing in size \(String(describing: field?.isEditingText)), next \(String(describing: field?.nextValidKeyView))")
        var kept = await param(title.layer, "size")
        check("a typed title size is one step, with Return and with Tab", n == [1, 1] && kept == .number(150), "\(n), \(String(describing: kept))")
        let size = await scrub("param.size", by: 20)
        check("a scrub over a number is one step", size == 1, "\(String(describing: size))")
        await open(page.clip, "param.hit")
        n = [await enter("0.4", into: "param.hit", end: 36), await enter("0.5", into: "param.hit", end: 48)]
        kept = await param(page.layer, "hit")
        check("so is a layer's time", n == [1, 1] && kept?.double == 0.5, "\(n), \(String(describing: kept))")

        _ = try await call("clip.setMask", ["ids": ids, "shape": .string("rectangle"), "width": .number(0.5), "height": .number(0.6)])
        _ = await until { self.clip(self.project, main.id)?.mask != nil }
        timeline.select([main.id])
        _ = await until { self.clipPanel.controls["mask.x"] != nil }
        for key in ["mask.x", "mask.y", "mask.width", "mask.height"] {
            let n = [await enter("41%", into: key, end: 36), await enter("42", into: key, end: 48)]
            let m = clip(await currentProject(), main.id)?.mask
            let v = ["mask.x": m?.x, "mask.y": m?.y, "mask.width": m?.width, "mask.height": m?.height][key] ?? nil
            check("\(key): a typed number is one step, and percent", n == [1, 1] && abs((v ?? 0) - 0.42) < 1e-9, "\(n), \(String(describing: v))")
        }
        let wide = await scrub("mask.width", by: 20)
        check("a scrub over the mask's width is one step", wide == 1, "\(String(describing: wide))")
        // An agent changes something while a number is half typed.
        if let f = clipPanel.controls["mask.x"] as? ScrubNumberField {
            window?.makeFirstResponder(f)
            (window?.firstResponder as? NSTextView)?.insertText("7", replacementRange: NSRange(location: 0, length: f.stringValue.utf16.count))
            let was = await steps()
            _ = try await call("clip.setTransform", ["ids": ids, "y": .number(0.45)])
            await pause(0.6)
            let typing = window?.firstResponder as? NSTextView, more = await steps() - was - 1
            check("an agent's edit neither sets nor drops a half-typed number", more == 0 && typing?.string == "7" && typing?.delegate === clipPanel.controls["mask.x"], "\(more) more steps, \(typing?.string ?? "nobody is typing")")
            post(key: 53)
            await pause(0.3)
            _ = try await call("clip.setTransform", ["ids": ids, "y": .number(0.5)])
        } else { check("an agent's edit while typing", false, "no field") }
        let before = await steps()
        await pause(2)
        let after = await steps()
        check("nothing goes on being set after a number was", after == before, "\(after - before) more")
        _ = try await call("clip.remove", ["ids": .array([.string(title.clip.raw), .string(page.clip.raw)])])
    }

    // MARK: keys

    private func testControlKeys(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        // Delete is the picked curve point's while there is one.
        timeline.select([main.id])
        showTab("Color")
        _ = await until { self.lastPanelTarget == [main.id] }
        inspector.showTab("Curves")
        let curve = inspector.curveEditor
        curve.layoutSubtreeIfNeeded()
        func points() -> Int { inspector.shownLook?.curves["all"]?.count ?? 0 }
        let start = curve.place([0.5, 0.5])
        window?.makeFirstResponder(curve)
        hand(.leftMouseDown, start, in: curve)
        for y in [0.54, 0.58, 0.62] { hand(.leftMouseDragged, curve.place([0.5, y]), in: curve) }
        hand(.leftMouseUp, curve.place([0.5, 0.62]), in: curve)
        let drawn = await until { points() == 3 }
        let clips = await currentProject()?.tracks.flatMap(\.clips).count
        post(key: 51)
        let gone = await until { points() != 3 }
        await pause(0.4)
        let left = await currentProject()?.tracks.flatMap(\.clips).count
        check("Delete takes the picked curve point and leaves the clip", drawn && gone && left == clips, "drawn \(drawn), gone \(gone), clips \(clips ?? -1) then \(left ?? -1)")

        // Arrows change the focused control, not the playhead.
        showTab("Effects")
        for id in ["scale", "rotation", "position"] {
            _ = await until { self.effectsPanel.controls[id] != nil }
            let at = timeline.playhead, before = await steps()
            guard let v = effectsPanel.controls[id] else { check("arrows on \(id)", false, "no such control"); continue }
            window?.makeFirstResponder(v)
            post(key: 124)
            let set = await until { await self.steps() == before + 1 }
            await pause(0.3)
            check("the right arrow changes the focused \(id) and leaves the playhead", set && timeline.playhead == at, "\(await steps() - before) steps, playhead \(timeline.playhead.seconds - at.seconds) s")
        }
        _ = try await call("clip.setTransform", ["ids": ids, "scale": .number(1), "rotation": .number(0), "x": .number(0.5), "y": .number(0.5)])
        _ = await until { self.clip(self.project, main.id)?.transform.scale == 1 }
        inspector.showTab("Adjust")
    }

    // MARK: crop on the picture

    private func testCrop(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        showTab("Clip")
        let view = playerView.overlay
        func box() -> [NSPoint]? { view.outlines.first { $0.part == .clip }.map(\.corners).flatMap { $0.count == 4 ? $0 : nil } }
        for fit in ["fit", "fill"] {
            _ = try await call("clip.setTransform", ["ids": ids, "fit": .string(fit), "cropLeft": .number(0), "cropRight": .number(0), "cropTop": .number(0), "cropBottom": .number(0)])
            timeline.select([main.id])
            _ = await until { self.clip(self.project, main.id)?.transform.fit.rawValue == fit && self.timeline.selection == [main.id] }
            view.mode = .crop
            let shown = await until { box() != nil && self.previewShown }
            guard view.isCropping, shown, let c = box() else { check("crop on the picture in \(fit)", false, "mode \(view.mode), the whole clip shows \(shown)"); continue }
            let before = await steps(), y = (c[0].y + c[3].y) / 2
            hand(.leftMouseDown, NSPoint(x: c[0].x, y: y), in: view)
            var off: CGFloat = 0
            // The first two points are a click's.
            for d in stride(from: CGFloat(4), through: 40, by: 2) {
                hand(.leftMouseDragged, NSPoint(x: c[0].x + d, y: y), in: view)
                if Int(d) % 10 == 0 { await pause(0.05) }
                guard let k = box() else { off = 999; break }
                off = max(off, abs(k[0].x - c[0].x - d), abs(k[1].x - c[1].x), abs(k[0].y - c[0].y), abs(k[2].y - c[2].y))
            }
            check("crop in \(fit): the edge follows the pointer and the others stand still", off <= 1, "off by \(off) pt")
            // Escape gives the drag up; the mode and the selection stay.
            window?.makeFirstResponder(view)
            post(key: 53)
            let put = await until { box().map { abs($0[0].x - c[0].x) < 1 } == true }
            hand(.leftMouseUp, NSPoint(x: c[0].x + 40, y: y), in: view)
            await pause(0.4)
            var n = await steps() - before
            check("Escape in the drag sets nothing and keeps the clip selected", put && n == 0 && view.isCropping && timeline.selection == [main.id], "\(n) steps, box back \(put)")
            hand(.leftMouseDown, NSPoint(x: c[0].x, y: y), in: view)
            for d in stride(from: CGFloat(4), through: 40, by: 4) { hand(.leftMouseDragged, NSPoint(x: c[0].x + d, y: y), in: view) }
            hand(.leftMouseUp, NSPoint(x: c[0].x + 40, y: y), in: view)
            _ = await until { (self.clip(await self.currentProject(), main.id)?.transform.cropLeft ?? 0) > 0 }
            await pause(0.3)
            n = await steps() - before
            let tr = clip(await currentProject(), main.id)?.transform
            check("a drag of the left edge crops the left, in one step", n == 1 && (tr?.cropLeft ?? 0) > 0.02 && tr?.cropRight == 0 && tr?.cropTop == 0, "\(n) steps, \(String(describing: tr))")
            window?.makeFirstResponder(view)
            post(key: fit == "fit" ? 53 : 36)
            let out = await until { !view.isCropping && !self.previewShown }
            check("\(fit == "fit" ? "Escape" : "Return") leaves crop mode and shows the real picture", out && timeline.selection == [main.id], "\(view.mode), preview \(previewShown)")
        }
        // The second time shows it too, and a change made meanwhile.
        view.mode = .crop
        let again = await until { self.previewShown }
        let count = previewCount
        _ = try await call("clip.setTransform", ["ids": ids, "fit": .string("fit"), "cropLeft": .number(0)])
        _ = try await call("look.create", ["id": .string("look_crop"), "name": .string("crop")])
        _ = try await call("look.assign", ["look": .string("look_crop"), "clips": ids])
        let redrawn = await until { self.previewCount > count }
        check("crop mode shows the whole clip every time, with the look it has now", again && redrawn, "shown \(again), drawn again \(redrawn)")
        view.exitSpecialMode()
        _ = try await call("look.remove", ["id": .string("look_crop")])
    }
}
