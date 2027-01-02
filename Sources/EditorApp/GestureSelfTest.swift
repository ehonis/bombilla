import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on how a gesture ends. Every press, drag and release is an
/// event of the window, because who gets it is decided there: a number that is
/// pressed, a control that has left the window and a pane over the picture were
/// all right when they were called one by one.
extension MainWindowController {
    /// Presses `v` in its middle, a slider at its knob, and moves by `dx` without
    /// letting go. Returns where the mouse is.
    @discardableResult
    private func take(_ v: NSView, by dx: CGFloat) async -> NSPoint {
        if let curve = v as? CurveEditor {
            hand(.leftMouseDown, curve.place([0.5, 0.5]), in: curve)
            for y in [0.6, 0.7, 0.8] { hand(.leftMouseDragged, curve.place([0.5, y]), in: curve) }
            return curve.place([0.5, 0.8])
        }
        // A dial near its edge: from the middle there is no angle.
        let from = (v as? TrackSlider).map(knob) ?? NSPoint(x: v.bounds.midX, y: v is RotaryDial ? v.bounds.minY + 5 : v.bounds.midY)
        hand(.leftMouseDown, from, in: v)
        for k in 1...7 {
            hand(.leftMouseDragged, NSPoint(x: from.x + dx * CGFloat(k) / 7, y: from.y), in: v)
            await pause(0.02)
        }
        return NSPoint(x: from.x + dx, y: from.y)
    }

    private var root: NSView { window?.contentView ?? NSView() }
    private var heldNow: (any DragControl)? { PanelFocus.held(in: root) }

    /// A number that can be seen, by its own name or its slider's with ".value".
    private func seenNumber(_ key: String) -> ScrubNumberField? {
        root.allSubviews.lazy.compactMap { $0 as? ScrubNumberField }.first { $0.key == key && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func typing(in f: ScrubNumberField?) -> NSTextView? {
        (window?.firstResponder as? NSTextView).flatMap { f != nil && $0.delegate === f ? $0 : nil }
    }

    /// The key that shows the film without its looks, down or up.
    private func postCompare(_ type: NSEvent.EventType) {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                         context: nil, characters: "\\", charactersIgnoringModifiers: "\\", isARepeat: false, keyCode: 42).map { NSApp.postEvent($0, atStart: false) }
    }

    private func takeBack() async throws {
        let before = await currentProject()
        _ = try await call("history.undo", [:])
        _ = await until { self.project != before }
        await pause(0.3)
    }

    func testGestures(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        let look = EntityID("look_hand")
        _ = try await call("look.create", ["id": .string(look.raw), "name": .string("hand"), "exposure": .number(30)])
        _ = try await call("look.assign", ["look": .string(look.raw), "clips": ids])
        timeline.select([main.id])
        _ = await until { self.clip(self.project, main.id)?.look == look && self.lastPanelTarget == [main.id] }
        try await testDraggedNumbers(main, ids, check)
        try await testGivenUp(main, ids, check)
        try await testLeftBehind(main, ids, check)
        try await testCompareInDrag(look, check)
        try await testAgentInDrag(main, ids, look, check)
        try await testNarrowInspector(main, ids, check)
        try await testBesideBlade(main, ids, check)
        _ = try await call("look.remove", ["id": .string(look.raw)])
        showTab("Clip")
    }

    // MARK: numbers

    private func testDraggedNumbers(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        for (tab, key) in [("Clip", "cropLeft"), ("Effects", "position.x"), ("Effects", "scale.value"), ("Color", "exposure.value")] {
            showTab(tab)
            if tab == "Color" { inspector.showTab("Adjust") }
            window?.makeFirstResponder(nil)
            guard let f = await steady({ self.seenNumber(key) }) else { check("\(key): a number to drag", false, "no such number"); continue }
            var before = await steps()
            let was = f.value, pictures = previewCount
            let at = await take(f, by: 21)
            let typed = window?.firstResponder is NSText, moved = f.value != was, shown = previewCount > pictures
            hand(.leftMouseUp, at, in: f)
            _ = await until { await self.steps() != before }
            await pause(0.4)
            var n = await steps() - before
            check("\(key): a press on the number and a drag show on the picture and are one step", !typed && moved && shown && n == 1 && !(window?.firstResponder is NSText),
                  "typed in \(typed), moved \(moved), shown \(shown), \(n) steps")
            if n > 0 { try await takeBack() }

            guard let g = await steady({ self.seenNumber(key) }) else { check("\(key): a number to click", false, "gone"); continue }
            before = await steps()
            let p = NSPoint(x: g.bounds.midX, y: g.bounds.midY)
            hand(.leftMouseDown, p, in: g)
            let early = g.isEditingText
            hand(.leftMouseUp, p, in: g)
            let editor = typing(in: g), all = editor?.selectedRange().length == editor?.string.utf16.count
            post(key: 48)
            _ = await until { !g.isEditingText }
            await pause(0.2)
            n = await steps() - before
            let next = (window?.firstResponder as? NSTextView)?.delegate as? ScrubNumberField
            check("\(key): a click types over it, and Tab goes on", !early && editor != nil && all && n == 0 && !g.isEditingText && (key != "cropLeft" || next?.key == "cropRight"),
                  "typed in before the release \(early), after it \(editor != nil), all selected \(all), \(n) steps, then at \(next?.key ?? "no number")")
            window?.makeFirstResponder(nil)
        }

        // What is half typed in one number is set when another is taken, and that one still drags.
        showTab("Clip")
        for drags in [true, false] {
            window?.makeFirstResponder(nil)
            guard let left = await steady({ self.seenNumber("cropLeft") }), let top = seenNumber("cropTop") else { check("two numbers", false, "gone"); continue }
            let before = await steps(), p = NSPoint(x: left.bounds.midX, y: left.bounds.midY)
            hand(.leftMouseDown, p, in: left)
            hand(.leftMouseUp, p, in: left)
            typing(in: left)?.insertText("12", replacementRange: NSRange(location: 0, length: typing(in: left)?.string.utf16.count ?? 0))
            let at = await take(top, by: drags ? 21 : 0)
            hand(.leftMouseUp, at, in: top)
            _ = await until { await self.steps() == before + (drags ? 2 : 1) }
            await pause(0.6)
            let n = await steps() - before, tr = clip(await currentProject(), main.id)?.transform, into = typing(in: seenNumber("cropTop")) != nil
            check("a number half typed is set when another is \(drags ? "dragged" : "clicked")", abs((tr?.cropLeft ?? 0) - 0.12) < 1e-9 && ((tr?.cropTop ?? 0) > 0) == drags && n == (drags ? 2 : 1) && into == !drags,
                  "\(n) steps, left \(tr?.cropLeft ?? -1), top \(tr?.cropTop ?? -1), typing in the other \(into)")
            window?.makeFirstResponder(nil)
            _ = try await call("clip.setTransform", ["ids": ids, "cropLeft": .number(0), "cropTop": .number(0)])
            _ = await until { self.clip(self.project, main.id)?.transform.cropLeft == 0 }
        }
    }

    // MARK: Escape

    private func testGivenUp(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        guard let other = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first(where: { $0.id != main.id }) else { return check("two clips", false, "") }
        func both() async -> [Clip?] { let p = await currentProject(); return [clip(p, main.id), clip(p, other.id)] }
        /// Takes a control, gives it up with Escape and lets go; what went wrong, or nil.
        func escape(_ key: String, _ find: () -> NSView?, meanwhile: () async throws -> Int = { 0 }) async throws -> String? {
            guard let v = await steady(find) else { return "\(key): no control" }
            let was = await both(), before = await steps()
            let at = await take(v, by: 18)
            let held = heldNow != nil, others = try await meanwhile()
            post(key: 53)
            let free = await until { self.heldNow == nil }
            await pause(0.4)
            let early = await steps() - before - others
            hand(.leftMouseUp, at, in: v)
            await pause(0.4)
            let n = await steps() - before - others, same = others > 0 ? true : await both() == was, over = await until { !self.previewShown }
            return held && free && early == 0 && n == 0 && same && over ? nil : "\(key): held \(held), given up \(free), \(early) then \(n) steps, as before \(same), preview over \(over)"
        }
        let pair: JSONValue = .array([.string(main.id.raw), .string(other.id.raw)])
        _ = try await call("clip.setTransform", ["ids": .array([.string(other.id.raw)]), "scale": .number(2), "x": .number(0.3), "rotation": .number(45)])
        _ = await until { self.clip(self.project, other.id)?.transform.scale == 2 }
        timeline.select([main.id, other.id])
        showTab("Effects")
        _ = await until { Set(self.lastPanelTarget) == [main.id, other.id] }
        var wrong: [String] = []
        for key in ["scale", "rotation", "position", "scale.value", "position.x"] {
            if let w = try await escape(key, { self.effectsPanel.controls[key] ?? self.seenNumber(key) }) { wrong.append(w) }
        }
        let dash = await until { self.seenNumber("scale.value")?.isMixed == true }
        check("Escape in a drag over clips that differ leaves each as it was, also after the release", wrong.isEmpty && dash, "\(wrong.joined(separator: "; ")) dash \(dash)")

        timeline.select([main.id])
        _ = try await call("clip.setTransform", ["ids": pair, "scale": .number(1), "x": .number(0.5), "rotation": .number(0)])
        _ = try await call("clip.setKeyframes", ["clip": .string(main.id.raw), "property": .string("scale"),
                                                 "keyframes": .array([.object(["time": .number(0), "value": .number(1)]), .object(["time": .number(main.duration.seconds), "value": .number(1.75)])])])
        _ = await until { self.clip(self.project, main.id)?.keyframes.isEmpty == false && self.lastPanelTarget == [main.id] }
        let animated = try await escape("an animated scale", { self.effectsPanel.controls["scale"] })
        check("and sets no keyframe on a clip that is animated", animated == nil, animated ?? "")
        _ = try await call("clip.removeKeyframes", ["clip": .string(main.id.raw)])

        let r = try await call("effect.add", ["clips": ids, "effect": .string("blur.gaussian")])
        let fx = r["added"]?.arrayValue?.first?["effect"]?.stringValue ?? ""
        func stored() async -> EffectInstance? { clip(await currentProject(), main.id)?.effects.first { $0.id.raw == fx } }
        var agents: EffectInstance?
        let w = try await escape("radius", { self.slider("\(fx)|radius", in: self.effectsPanel) }, meanwhile: {
            _ = try await call("effect.set", ["clip": .string(main.id.raw), "effect": .string(fx), "params": .object(["radius": .number(42)])])
            agents = await stored()
            return 1
        })
        let kept = await stored(), shows = await until { self.number("\(fx)|radius", in: self.effectsPanel)?.value == 42 }
        check("what an agent sets in a drag stays when the drag is given up, and shows", w == nil && agents != nil && kept == agents && shows, "\(w ?? "") kept \(kept == agents), shown \(shows)")
        _ = try await call("effect.remove", ["clip": .string(main.id.raw), "effect": .string(fx)])
    }

    // MARK: out of sight

    private func testLeftBehind(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        let r = try await call("effect.add", ["clips": ids, "effect": .string("blur.gaussian")])
        let fx = r["added"]?.arrayValue?.first?["effect"]?.stringValue ?? ""
        let other = project?.tracks.first { $0.kind == .main }?.clips.first { $0.id != main.id }
        func table() -> LookUniforms? { runtime.player.built?.live.current(EntityID("look_hand")) }
        func open(_ what: String) {
            timeline.select([main.id])
            showTab(what == "scale" || what == "radius" ? "Effects" : "Color")
            if here == .color { inspector.showTab(what == "curve" ? "Curves" : "Adjust") }
            window?.contentView?.layoutSubtreeIfNeeded()
        }
        func find(_ what: String) -> NSView? {
            switch what {
            case "scale": effectsPanel.controls["scale"]
            case "radius": slider("\(fx)|radius", in: effectsPanel)
            case "exposure": slider("exposure", in: inspector)
            default: inspector.curveEditor
            }
        }
        for what in ["scale", "radius", "exposure", "curve"] {
            var wrong: [String] = []
            for way in [what == "scale" || what == "radius" ? "color" : "edit", "plan", "share", "and back", "another clip", "another tab"] {
                open(what)
                guard let v = await steady({ find(what) }) else { wrong.append("\(way): no control"); continue }
                _ = await until { !self.previewShown }
                let before = await steps(), stored = table()
                let at = await take(v, by: 20)
                let held = heldNow != nil
                switch way {
                case "another clip": timeline.select(other.map { [$0.id] } ?? [])
                case "another tab": if here == .color { inspector.showTab("Film") } else { editPlace.tab = "Clip" }
                case "and back": go(to: .plan); open(what)
                default: go(to: PlaceName(rawValue: way) ?? .plan)
                }
                window?.contentView?.layoutSubtreeIfNeeded()
                let free = (v as? any DragControl)?.isHeld == false && heldNow == nil
                await pause(0.3)
                let early = await steps() - before
                hand(.leftMouseUp, at, in: v)
                await pause(0.3)
                let n = await steps() - before, over = await until { !self.previewShown && table() == stored }
                if !held || !free || early != 0 || n != 0 || !over { wrong.append("\(way): held \(held), given up \(free), \(early) then \(n) steps, preview over \(over)") }
            }
            check("\(what) held while the window goes elsewhere is given up, and the release sets nothing", wrong.isEmpty, wrong.joined(separator: "; "))
        }
        open("scale")
        _ = try await call("effect.remove", ["clip": .string(main.id.raw), "effect": .string(fx)])
    }

    // MARK: without the looks

    private func testCompareInDrag(_ look: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        showTab("Color")
        inspector.showTab("Adjust")
        window?.makeFirstResponder(nil)
        func table() -> LookUniforms? { runtime.player.built?.live.current(look) }
        guard let s = await steady({ self.slider("exposure", in: self.inspector) }) else { return check("a look to compare", false, "") }
        _ = await until { !self.previewShown && table() != nil }
        let stored = table(), before = await steps()
        var dragged: LookUniforms?
        for first in [false, true] {
            if first {
                postCompare(.keyDown)
                _ = await until { self.isWithoutLooks }
            }
            let at = await take(s, by: 40)
            if !first {
                dragged = table()
                postCompare(.keyDown)
                _ = await until { self.isWithoutLooks }
            }
            let without = isWithoutLooks && table() != dragged
            if first {
                var plain = project?.looks.first { $0.id == look }
                plain?.enabled = false
                if let number = seenNumber("exposure.value") { plain?.exposure = number.value }
                check("Compare stays ungraded when the slider moves under it", without && table() == plain.map { LookUniforms($0) }, "")
            }
            postCompare(.keyUp)
            _ = await until { !self.isWithoutLooks }
            let now = table()
            await pause(0.6)
            let stays = table()
            post(key: 53)
            _ = await until { s.isFinal }
            hand(.leftMouseUp, at, in: s)
            let back = await until { table() == stored && !self.previewShown }, n = await steps() - before
            check("the key for the looks let go in a drag\(first ? " that began under it" : "") shows the drag again at once", without && dragged != stored && now == dragged && stays == dragged && back && n == 0,
                  "without \(without), the drag again \(now == dragged) and stays \(stays == dragged), the stored picture \(now == stored), given up \(back), \(n) steps")
        }
    }

    // MARK: an agent at the same time

    /// An agent changes another clip while something is held: what is held, what it shows and the keyboard stay.
    private func testAgentInDrag(_ main: Clip, _ ids: JSONValue, _ look: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        guard let other = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first(where: { $0.id != main.id }) else { return check("two clips", false, "") }
        _ = try await call("clip.setMask", ["ids": ids, "shape": .string("rectangle"), "width": .number(0.5), "height": .number(0.5)])
        timeline.select([main.id])
        let view = playerView.overlay, agent = EditContext(author: Author(kind: .agent, name: "self-test", id: "gesture-test"))
        func table() -> LookUniforms? { runtime.player.built?.live.current(look) }
        for what in ["exposure", "exposure.value", "cropLeft", "crop", "mask"] {
            showTab(what.hasPrefix("exposure") ? "Color" : "Clip")
            if here == .color { inspector.showTab("Adjust") }
            view.mode = what == "crop" ? .crop : what == "mask" ? .mask : .transform
            _ = await until { self.clip(self.project, main.id)?.mask != nil && self.previewShown == (what == "crop") }
            await pause(0.4)
            let before = await steps()
            var v: NSView? = view, at = NSPoint.zero
            if what == "crop" || what == "mask" {
                let corner = what == "crop" ? view.outlines.first { $0.part == .clip }?.corners.first : view.clip?.mask.map { view.maskGeometry($0).corners[0] }
                guard let corner else { check("\(what) to hold", false, "no handle"); continue }
                hand(.leftMouseDown, corner, in: view)
                for d in [8, 16, 24] { hand(.leftMouseDragged, NSPoint(x: corner.x + CGFloat(d), y: corner.y + CGFloat(d)), in: view) }
                at = NSPoint(x: corner.x + 24, y: corner.y + 24)
            } else {
                window?.makeFirstResponder(nil)
                v = await steady { what == "exposure" ? self.slider(what, in: self.inspector) : self.seenNumber(what) }
                guard let v else { check("\(what) to hold", false, "no control"); continue }
                at = await take(v, by: 21)
            }
            guard let v else { continue }
            /// What is under the mouse, in words.
            func now() -> String { v === view ? "\((view.drag?.command?.args ?? [:]).sorted { $0.key < $1.key }) \(view.outlines.first?.corners ?? [])" : "\((v as? NSControl)?.doubleValue ?? -1) held \((v as? any DragControl)?.isHeld == true)" }
            // Capture the held picture after its frame has been drawn, also
            // when a live adjustment is being shown on an exact still.
            await previewThrough()
            if what == "mask" { _ = await until { self.previewShown } }
            let was = now(), keyboard = window?.firstResponder, live = table(), shown = previewShown
            for gain in [-2.0, -4] {
                try await EditContext.$current.withValue(agent) { _ = try await call("clip.setAudio", ["ids": .array([.string(other.id.raw)]), "gainDB": .number(gain)]) }
                // Its marks, the panels and the player follow in their own time.
                await pause(0.5)
            }
            let lost = table() != live
            _ = try await EditContext.$current.withValue(agent) { try await call("look.update", ["id": .string(look.raw), "saturation": .number(12)]) }
            _ = await until { self.project?.looks.first { $0.id == look }?.saturation == 12 }
            // The agent's color with the one that is held.
            var mixed = project?.looks.first { $0.id == look }
            if let f = seenNumber("exposure.value"), what.hasPrefix("exposure") { mixed?.exposure = f.value }
            let both = mixed.map { LookUniforms($0) }
            await pause(0.5)
            let still = now(), keeps = window?.firstResponder === keyboard, after = previewShown, combined = table() == both
            let picture = after == shown && !lost && combined
            post(key: 53)
            _ = await until { self.heldNow == nil && view.drag == nil }
            hand(.leftMouseUp, at, in: v)
            await pause(0.3)
            let n = await steps() - before
            check("an agent's edits while \(what) is held leave its value, its picture and the keyboard alone", still == was && keeps && picture && n == 3,
                  "\(was) then \(still), keyboard \(keeps), picture \(picture) (lost with the first \(lost), a still \(shown) then \(after), mixed \(combined)), \(n) steps")
            view.exitSpecialMode()
            _ = try await call("look.update", ["id": .string(look.raw), "saturation": .number(0)])
        }
        _ = try await call("clip.setAudio", ["ids": .array([.string(other.id.raw)]), "gainDB": .number(other.gainDB)])
        _ = try await call("clip.setMask", ["ids": ids, "remove": .bool(true)])
    }

    // MARK: the blade

    /// The blade and the controls share Escape and the picture over the player.
    private func testBesideBlade(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        guard let p = project, let track = p.tracks.first(where: { $0.kind == .main }), let other = track.clips.first(where: { $0.id != main.id }) else { return check("two clips", false, "") }
        defer { timeline.tool = .select }
        func scale() async -> Double? { clip(await currentProject(), main.id)?.transform.scale }
        func covered() -> Bool { playerView.stillImage != nil }
        /// The mouse over the middle of the other clip, and the film there.
        let far = other.start + Time(seconds: other.duration.seconds / 2)
        func hover() { timeline.mouseMoved(with: mouse(.mouseMoved, timeline.point(at: far, track: track.id) ?? .zero, in: timeline)) }
        func leave() { timeline.mouseExited(with: mouse(.mouseMoved, .zero, in: timeline)) }
        func off(_ image: CGImage?) -> Double { Self.difference(playerView.stillImage, image) }
        _ = try await call("player.seek", ["time": .number(main.start.seconds + main.duration.seconds / 2)])
        showTab("Effects")
        timeline.select([main.id])
        window?.makeFirstResponder(nil)
        // Wide enough that the middle of the clip does not catch on its ends, in any window.
        let zoom = timeline.pixelsPerSecond
        defer { timeline.pixelsPerSecond = zoom }
        timeline.pixelsPerSecond = 160 / CGFloat(max(0.1, other.duration.seconds))
        timeline.scrollView?.contentView.scroll(to: NSPoint(x: max(0, timeline.xPosition(other.start) - timeline.header - 20), y: 0))
        /// Every change builds the panel again.
        func slider() async -> TrackSlider? { await steady { self.effectsPanel.controls["scale"] as? TrackSlider } }
        func number() async -> ScrubNumberField? { await steady { self.seenNumber("scale.value") } }
        _ = await until { !self.previewShown }

        for what in ["a slider", "a number"] {
            guard let v: NSView = what == "a slider" ? await slider() : await number() else { check("\(what) beside the blade", false, ""); continue }
            let before = await steps(), was = await scale()
            let at = await take(v, by: 21), value = (v as? NSControl)?.doubleValue
            press(11, "b", [])
            press(11, "b", [], up: true)
            let took = await until { self.timeline.tool == .blade }
            await pause(0.3)
            let same = heldNow != nil && (v as? NSControl)?.doubleValue == value
            post(key: 53)
            let free = await until { self.heldNow == nil }, stays = timeline.tool == .blade
            hand(.leftMouseUp, at, in: v)
            await pause(0.4)
            let n = await steps() - before, now = await scale()
            window?.makeFirstResponder(nil)
            post(key: 53)
            let away = await until { self.timeline.tool == .select }, over = await until { !self.previewShown }
            check("the blade taken up while \(what) is held: Escape gives that up first, then puts the blade away", took && same && free && stays && n == 0 && now == was && away && over,
                  "blade \(took), as held \(same), given up \(free), blade still there \(stays), \(n) steps, blade away \(away), preview over \(over)")
        }

        guard let f = await number() else { return check("a number beside the blade", false, "") }
        timeline.tool = .blade
        // In the field, Escape is the text's.
        let middle = NSPoint(x: f.bounds.midX, y: f.bounds.midY)
        hand(.leftMouseDown, middle, in: f)
        hand(.leftMouseUp, middle, in: f)
        let typed = await until { self.typing(in: f) != nil }
        post(key: 53)
        let left = await until { self.typing(in: f) == nil }
        check("Escape while a number is typed leaves the blade", typed && left && timeline.tool == .blade, "typed \(typed), left \(left), \(timeline.tool)")

        // Let go at once: the last value shows, and its picture goes when the player has it.
        guard let s = await slider() else { return check("a slider beside the blade", false, "") }
        var before = await steps()
        hand(.leftMouseDown, knob(s), in: s)
        let from = knob(s)
        for d in [10, 20, 30] { hand(.leftMouseDragged, NSPoint(x: from.x + CGFloat(d), y: from.y), in: s) }
        hand(.leftMouseUp, NSPoint(x: from.x + 30, y: from.y), in: s)
        let set = await until { await self.steps() == before + 1 }, clear = await until { !self.previewShown && !covered() }
        await pause(0.6)
        check("a slider let go at once: one step, and nothing stays over the player", set && clear && !covered() && !previewShown, "set \(set), clear \(clear), covered \(covered())")

        // And the mouse goes straight on to the timeline: the blade's frame is the last word.
        guard let again = await slider() else { return check("the slider again", false, "") }
        before = await steps()
        let knobNow = knob(again)
        hand(.leftMouseDown, knobNow, in: again)
        for d in [10, 20] { hand(.leftMouseDragged, NSPoint(x: knobNow.x - CGFloat(d), y: knobNow.y), in: again) }
        hand(.leftMouseUp, NSPoint(x: knobNow.x - 20, y: knobNow.y), in: again)
        hover()
        _ = await until { await self.steps() == before + 1 && covered() }
        await pause(1.2)
        var film: CGImage?
        if let built = runtime.player.built { film = try? await FrameCapture.timelineFrame(built, at: far, maxWidth: 320) }
        let blade = off(film)
        leave()
        let gone = await until { !self.previewShown && !covered() }
        check("  and under the blade right after: its frame stays, and goes with the mouse", blade < 2 && gone, "off by \(blade), gone \(gone)")

        // Crop mode has its own picture, which comes back.
        playerView.overlay.mode = .crop
        _ = await until { self.previewShown && covered() }
        await pause(0.6)
        let stage = playerView.stillImage
        hover()
        let took = await until { off(stage) > 2 }
        leave()
        let back = await until { off(stage) < 1 && self.previewShown }
        await pause(0.6)
        let holds = off(stage) < 1 && playerView.overlay.isCropping
        check("the blade over the timeline in crop mode: the whole clip is back when the mouse leaves", took && back && holds, "the blade's frame \(took), back \(back), off by \(off(stage))")
        runtime.player.play()
        let plays = await until { self.runtime.player.isPlaying && !covered() && !self.previewShown && !self.playerView.overlay.isCropping }
        await pause(0.3)
        check("playing leaves crop mode with nothing over the film", plays && !covered(), "covered \(covered()), \(playerView.overlay.mode)")
        runtime.player.pause()
        _ = await until { !self.runtime.player.isPlaying }
        _ = try await call("clip.setTransform", ["ids": ids, "scale": .number(1)])
    }

    // MARK: the narrow inspector

    private func testNarrowInspector(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        guard let window else { return }
        let view = playerView.overlay, size = window.frame, asked = editPlace.columns.asked, hides = memory.hidesInspector
        func settle() { window.contentView?.layoutSubtreeIfNeeded() }
        _ = try await call("clip.setMask", ["ids": ids, "shape": .string("rectangle"), "width": .number(0.8), "height": .number(0.5)])
        timeline.select([main.id])
        showTab("Clip")
        let scroll = clipPanel.content.enclosingScrollView
        var wrong: [String] = []
        for (width, height, side) in [(900.0, 600.0, 340.0), (946, 760, 300), (990, 800, 340)] {
            resize(width: width, height: height)
            for (mode, key, end) in [(PictureOverlay.Mode.crop, "crop.onPicture", UInt16(53)), (.mask, "mask.onPicture", 36)] {
                let at = "\(mode) at \(Int(width))"
                editPlace.columns.asked.right = side
                editPlace.show(inspector: true)
                settle()
                guard let b = await steady({ self.clipPanel.controls[key] as? NSButton }), !editPlace.inspector.isHidden else { wrong.append("\(at): no open inspector"); continue }
                b.scrollToVisible(b.bounds)
                settle()
                let place = scroll?.contentView.bounds.origin
                // The button itself is not in question, and its press fails while the app comes forward.
                b.performClick(nil)
                _ = await until { view.mode == mode && (mode == .mask || self.previewShown) }
                settle()
                if view.mode != mode { wrong.append("\(at): not on") }
                if editPlace.inspector.isHidden || editPlace.inspector.frame.intersects(editPlace.columns.middle.frame) {
                    wrong.append("\(at): the inspector must stay beside the picture")
                }
                func handles() -> [NSPoint] {
                    if mode == .crop { return view.outlines.first { $0.part == .clip }?.corners ?? [] }
                    return view.clip?.mask.map { let g = view.maskGeometry($0); return g.corners + [g.radiusHandle, g.featherHandle] } ?? []
                }
                let under = handles().filter { !view.bounds.insetBy(dx: -1, dy: -1).contains($0) || window.contentView?.superview?.hitTest(view.convert($0, to: nil)) !== view }
                if handles().count < 4 || !under.isEmpty { wrong.append("\(at): out of reach \(under) of \(handles())") }
                if side == 340, let corner = handles().dropFirst().first {
                    let before = await steps()
                    hand(.leftMouseDown, corner, in: view)
                    for d in [8, 16, 24] { hand(.leftMouseDragged, NSPoint(x: corner.x - CGFloat(d), y: corner.y + CGFloat(d)), in: view) }
                    hand(.leftMouseUp, NSPoint(x: corner.x - 24, y: corner.y + 24), in: view)
                    _ = await until { await self.steps() != before }
                    await pause(0.4)
                    if await steps() != before + 1 { wrong.append("\(at): the right corner cannot be dragged") } else { try await takeBack() }
                }
                if side == 300 {
                    toggleInspector(nil)
                    settle()
                    toggleInspector(nil)
                    settle()
                    if editPlace.inspector.isHidden || view.mode != mode { wrong.append("\(at): cannot be opened by hand, mode \(view.mode)") }
                    window.makeFirstResponder(view)
                }
                post(key: end)
                _ = await until { view.mode == .transform }
                settle()
                await pause(0.3)
                let now = scroll?.contentView.bounds.origin
                if editPlace.inspector.isHidden || editPlace.inspector.tab != "Clip" || abs((now?.y ?? -9) - (place?.y ?? 9)) > 1 {
                    wrong.append("\(at): not back as it was, hidden \(editPlace.inspector.isHidden), \(editPlace.inspector.tab), at \(String(describing: now)) not \(String(describing: place))")
                }
                if memory.hidesInspector != hides { wrong.append("\(at): remembered") }
            }
        }
        check("a narrow inspector stays beside crop and mask with all handles in reach", wrong.isEmpty, wrong.joined(separator: "; "))

        // Beside the picture it is in nobody's way.
        window.setFrame(size, display: true)
        resize(width: 1300, height: 800)
        editPlace.show(inspector: true)
        settle()
        view.mode = .crop
        settle()
        let stays = editPlace.columns.drawer || !editPlace.inspector.isHidden
        view.exitSpecialMode()
        check("an inspector beside the picture stays", stays, "\(window.frame.width)")
        editPlace.columns.asked = asked
        memory.hidesInspector = hides
        window.setFrame(size, display: true)
        editPlace.resized()
        _ = try await call("clip.setMask", ["ids": ids, "remove": .bool(true)])
    }
}
