import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on what the player shows once a drag is over, and on
/// shapes that lie outside the picture. The picture is what is compared, not
/// only the value: a value can be right under a wrong picture.
extension MainWindowController {
    /// The frame at the playhead as the player's own composition draws it now.
    private func playerPicture() async -> Data? {
        guard let built = runtime.player.built else { return nil }
        let image = try? await FrameCapture.timelineFrame(built, at: runtime.player.currentTime, maxWidth: 160)
        return image?.dataProvider?.data as Data?
    }

    func slider(_ key: String, in panel: NSView) -> TrackSlider? {
        panel.allSubviews.lazy.compactMap { $0 as? TrackSlider }.first { $0.identifier?.rawValue == key }
    }

    func number(_ key: String, in panel: NSView) -> ScrubNumberField? {
        panel.allSubviews.lazy.compactMap { $0 as? ScrubNumberField }.first { $0.key == key + ".value" }
    }

    func knob(_ s: TrackSlider) -> NSPoint {
        let r = (s.cell as? TrackSliderCell)?.knobRect(flipped: s.isFlipped) ?? .zero
        return NSPoint(x: r.midX, y: r.midY)
    }

    /// Takes the knob and moves it, without letting go. Returns where the mouse is.
    func pull(_ s: TrackSlider, by dx: CGFloat) async -> NSPoint {
        let from = knob(s)
        hand(.leftMouseDown, from, in: s)
        for k in 1...4 {
            hand(.leftMouseDragged, NSPoint(x: from.x + dx * CGFloat(k) / 4, y: from.y), in: s)
            await pause(0.03)
        }
        return NSPoint(x: from.x + dx, y: from.y)
    }

    /// Drags a number out and, with `back`, to where it began.
    private func pull(_ f: ScrubNumberField, back: Bool, midway: () async -> Void = {}) async {
        let p = NSPoint(x: f.bounds.midX, y: f.bounds.midY)
        hand(.leftMouseDown, p, in: f)
        for x in [5, 10, 15, 20] { hand(.leftMouseDragged, NSPoint(x: p.x + CGFloat(x), y: p.y), in: f) }
        await midway()
        if back { for x in [15, 10, 5, 0] { hand(.leftMouseDragged, NSPoint(x: p.x + CGFloat(x), y: p.y), in: f) } }
        hand(.leftMouseUp, NSPoint(x: p.x + (back ? 0 : 20), y: p.y), in: f)
    }

    // MARK: values that go straight into the player's table

    func testLivePreview(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        let id = EntityID("look_live")
        _ = try await call("look.create", ["id": .string(id.raw), "name": .string("live")])
        _ = try await call("look.assign", ["look": .string(id.raw), "clips": ids])
        timeline.select([main.id])
        showTab("Color")
        inspector.showTab("Adjust")
        _ = await until { self.inspector.shownLook?.id == id && self.runtime.player.built?.live.current(id) != nil && !self.previewShown }
        await pause(0.5)
        func table() -> LookUniforms? { runtime.player.built?.live.current(id) }
        let stored = table(), picture = await playerPicture()
        guard stored != nil, picture != nil, let s = slider("exposure", in: inspector), let f = number("exposure", in: inspector) else {
            return check("a look to drag", false, "table \(stored != nil), picture \(picture != nil)")
        }
        /// Whether the drag was seen, and the player then went back to the project.
        func over(_ what: String, _ seen: Bool, _ before: Int) async {
            let back = await until { table() == stored }
            await pause(0.5)
            // A still of the stored picture may lie over the player until it has drawn its own; on a slow Mac that takes longer.
            let ended = await until { !self.previewShown }
            let same = await playerPicture() == picture, n = await steps() - before, stays = table() == stored
            check("\(what): the player shows the project again", seen && back && stays && ended && same && n == 0,
                  "seen \(seen), values back \(back) and stay \(stays), preview over \(ended), picture the same \(same), \(n) steps")
        }

        var before = await steps()
        var at = await pull(s, by: 60)
        var seen = await until { table() != stored }
        window?.makeFirstResponder(s)
        post(key: 53)
        _ = await until { s.isFinal }
        hand(.leftMouseUp, at, in: s)
        await over("Escape in a color slider's drag", seen, before)

        before = await steps()
        await pull(f, back: true) { seen = await self.until { table() != stored } }
        await over("a number dragged out and back", seen, before)

        inspector.showTab("Curves")
        let curve = inspector.curveEditor
        curve.layoutSubtreeIfNeeded()
        before = await steps()
        window?.makeFirstResponder(curve)
        hand(.leftMouseDown, curve.place([0.5, 0.5]), in: curve)
        for y in [0.6, 0.75, 0.9] { hand(.leftMouseDragged, curve.place([0.5, y]), in: curve) }
        seen = await until { table() != stored }
        post(key: 53)
        _ = await until { !curve.isDragging }
        hand(.leftMouseUp, curve.place([0.5, 0.9]), in: curve)
        await over("Escape in a curve's drag", seen, before)
        inspector.showTab("Adjust")

        before = await steps()
        if var p = project, let i = p.looks.firstIndex(where: { $0.id == id }) {
            p.looks[i].exposure = 80
            preview(p)
        }
        seen = await until { table() != stored }
        let done = await InspectorEdits.commit("look.update", ["id": .string(id.raw), "exposure": .number(9000)], in: self).value
        await over("a refused edit", seen && !done, before)

        // A box on the picture goes the same way.
        _ = try await call("cover.add", ["clip": .string(main.id.raw), "id": .string("cover_live"), "width": .number(0.3), "height": .number(0.3)])
        let view = playerView.overlay
        func outline() -> PictureOverlay.Outline? { view.outlines.first { $0.part == .cover("cover_live") } }
        func box() -> Box? { runtime.player.built?.live.boxes(main.asset, at: main.sourceTime(at: timeline.playhead)).first?.box }
        showTab("Clip")
        _ = await until { outline() != nil && box() != nil }
        let there = box()
        before = await steps()
        if let o = outline() {
            let p = NSPoint(x: (o.corners[0].x + o.corners[2].x) / 2, y: (o.corners[0].y + o.corners[2].y) / 2)
            hand(.leftMouseDown, p, in: view)
            for d in [10, 20, 30] { hand(.leftMouseDragged, NSPoint(x: p.x + CGFloat(d), y: p.y), in: view) }
            seen = await until { box() != there }
            post(key: 53)
            let back = await until { view.drag == nil && box() == there }
            hand(.leftMouseUp, NSPoint(x: p.x + 30, y: p.y), in: view)
            await pause(0.5)
            let n = await steps() - before
            check("Escape in a box's drag: the player shows it where it is stored", seen && back && box() == there && n == 0, "seen \(seen), back \(back), \(n) steps")
        } else { check("a box to drag", false, "") }
        _ = try await call("cover.remove", ["ids": .array([.string("cover_live")])])
        showTab("Color")
        _ = await until { box() == nil }

        // A drag that sets something never shows the old value on the way.
        before = await steps()
        at = await pull(s, by: 60)
        seen = await until { table() != stored }
        let dragged = table()
        hand(.leftMouseUp, at, in: s)
        var flashes = 0
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            if table() == stored { flashes += 1 }
            try? await Task.sleep(nanoseconds: 500_000)
        }
        let ended = await until { !self.previewShown }
        let n = await steps() - before, changed = await playerPicture() != picture
        check("a color that is set does not flash the old picture", seen && flashes == 0 && n == 1 && changed && table() != stored && ended,
              "seen \(seen), preview over \(ended), old values seen \(flashes) times, \(n) steps, picture changed \(changed), as dragged \(table() == dragged)")
        _ = try await call("look.remove", ["id": .string(id.raw)])
    }

    // MARK: effects

    func testEffectControls(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        timeline.select([main.id])
        showTab("Effects")
        for (effect, names) in [("blur.gaussian", ["radius"]), ("blur.in", ["duration", "radius"])] {
            let r = try await call("effect.add", ["clips": ids, "effect": .string(effect)])
            guard let fx = r["added"]?.arrayValue?.first?["effect"]?.stringValue else { check("\(effect) is added", false, ""); continue }
            func stored() async -> EffectInstance? { clip(await currentProject(), main.id)?.effects.first { $0.id.raw == fx } }
            for name in names {
                let key = "\(fx)|\(name)"
                let s = await steady { self.slider(key, in: self.effectsPanel) }
                effectsPanel.layoutSubtreeIfNeeded()
                guard let s, let f = number(key, in: effectsPanel) else { check("\(effect) \(name)", false, "no control"); continue }
                let first = await stored()
                var before = await steps()
                let p = knob(s)
                hand(.leftMouseDown, p, in: s)
                hand(.leftMouseUp, p, in: s)
                hand(.leftMouseDown, p, in: s, clicks: 2)
                hand(.leftMouseUp, p, in: s, clicks: 2)
                await pause(0.5)
                let click = await steps() - before
                var seen = false
                await pull(f, back: true) { seen = await self.until { self.previewShown } }
                await pause(0.5)
                let scrub = await steps() - before - click
                let at = await pull(s, by: 30)
                window?.makeFirstResponder(s)
                post(key: 53)
                _ = await until { s.isFinal }
                hand(.leftMouseUp, at, in: s)
                await pause(0.5)
                let escape = await steps() - before - click - scrub, gone = await until { !self.previewShown }
                let kept = await stored() == first
                check("\(effect) \(name): a reset at the default, a number dragged out and back and Escape are no steps",
                      click == 0 && scrub == 0 && escape == 0 && kept, "\(click), \(scrub), \(escape) steps, value kept \(kept)")
                check("\(effect) \(name) shows on the picture while it is dragged, and not after", seen && gone, "seen \(seen), gone \(gone)")
                before = await steps()
                await pull(f, back: false)
                _ = await until { await stored() != first }
                await pause(0.5)
                let n = await steps() - before, now = await stored()
                check("\(effect) \(name): a real change is one step", n == 1 && now != first, "\(n) steps")
            }
            guard let on = await steady({ self.effectsPanel.controls[fx] as? NSButton }) else { check("\(effect) has a switch", false, ""); continue }
            var before = await steps()
            on.sendAction(on.action, to: on.target)
            await pause(0.5)
            let same = await steps() - before
            before = await steps()
            on.performClick(nil)
            _ = await until { await stored()?.enabled == false }
            await pause(0.5)
            let off = await steps() - before, enabled = await stored()?.enabled
            check("\(effect): switched to what it is, no step; switched off, one", same == 0 && off == 1 && enabled == false, "\(same), \(off) steps")
            _ = try await call("effect.remove", ["clip": .string(main.id.raw), "effect": .string(fx)])
        }
    }

    // MARK: outside the picture

    func testOutOfView(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        let view = playerView.overlay
        timeline.select([main.id])
        showTab("Clip")
        for (x, y) in [(4.0, 4.0), (-3.0, 0.5)] {
            _ = try await call("clip.setMask", ["ids": ids, "shape": .string("rectangle"), "x": .number(x), "y": .number(y), "width": .number(0.2), "height": .number(0.2)])
            _ = await until { self.clip(self.project, main.id)?.mask?.x == x && self.clipPanel.controls["mask.x"] != nil }
            view.mode = .mask
            // As AppKit does before the next event; a null rect ends the app here.
            window?.resetCursorRects()
            view.display()
            let opened = view.isEditingMask
            // In a narrow window the panel has made room for the handles: it is opened by hand.
            if !editPlace.showsInspector { editPlace.show(inspector: true) }
            window?.contentView?.layoutSubtreeIfNeeded()
            let n = [await enter("50", into: "mask.x", end: 36), await enter("50", into: "mask.y", end: 36)]
            let middle = NSPoint(x: playerView.pictureRect.midX, y: view.canvasTopY + playerView.pictureRect.height / 2)
            let back = await until { view.clip?.mask?.x == 0.5 && view.clip?.mask?.y == 0.5 && view.part(at: middle)?.0 == .maskBody }
            check("mask mode opens with the mask at \(Int(x * 100))% and the panel brings it back", opened && back && view.isEditingMask, "opened \(opened), back \(back), \(view.mode), steps \(n), \(String(describing: view.clip?.mask))")
            view.exitSpecialMode()
        }
        if let window, let mask = view.clip?.mask {
            let frame = window.frame
            resize(width: Self.least.width, height: Self.least.height)
            view.mode = .mask
            window.contentView?.layoutSubtreeIfNeeded()
            let g = view.maskGeometry(mask)
            func grab(_ point: CGPoint) -> PictureOverlay.Part? {
                hand(.leftMouseDown, point, in: view)
                let part = view.drag?.part
                hand(.leftMouseUp, point, in: view)
                return part
            }
            let center = grab(CGPoint(x: g.rect.midX, y: g.rect.midY))
            let radius = grab(g.radiusHandle)
            check("The smallest window keeps the mask crosshair and corner radius separate",
                  center == .maskBody && radius == .maskRadius, "\(g.rect), \(String(describing: center)), \(String(describing: radius))")
            view.exitSpecialMode()
            window.setFrame(frame, display: true)
        }
        _ = try await call("clip.setMask", ["ids": ids, "remove": .bool(true)])

        _ = try await call("clip.setTransform", ["ids": ids, "x": .number(4), "y": .number(4), "scale": .number(0.3)])
        _ = await until { self.clip(self.project, main.id)?.transform.x == 4 && view.clip?.transform.x == 4 }
        window?.resetCursorRects()
        view.display()
        let handle = view.rotateHandlePoint
        view.mode = .crop
        window?.resetCursorRects()
        view.display()
        let corners = view.outlines.first { $0.part == .clip }?.corners ?? []
        check("crop mode opens with the clip at 400%, its handles in view", view.isCropping && corners.count == 4 && corners.allSatisfy(view.bounds.contains), "\(view.mode), \(corners)")
        check("and its rotate handle stays in view", handle.map(view.bounds.contains) == true, "\(String(describing: handle))")
        view.exitSpecialMode()
        _ = try await call("clip.setTransform", ["ids": ids, "x": .number(0.5), "y": .number(0.5), "scale": .number(1)])
        _ = await until { self.clip(self.project, main.id)?.transform.x == 0.5 }
    }

    // MARK: the timeline first

    /// Escape in a drag on the timeline puts the clip back, whatever has the keyboard by then.
    func testEscapeOnTimeline(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        guard let p = await currentProject(), let (ti, _) = try? p.locate(clip: main.id) else { return check("a clip to drag", false, "") }
        let view = playerView.overlay, track = p.tracks[ti].id
        _ = try await call("clip.setMask", ["ids": ids, "shape": .string("rectangle"), "width": .number(0.5), "height": .number(0.5)])
        timeline.select([main.id])
        showTab("Clip")
        _ = await until { self.clip(self.project, main.id)?.mask != nil && self.clipPanel.controls["mask.x"] != nil }
        // The start of the clip in view, where the mouse takes it.
        timeline.pixelsPerSecond = 40
        timeline.scrollView?.contentView.scroll(to: .zero)
        let tracks = await currentProject()?.tracks
        for who in ["the mask on the picture", "a number being typed", "a control"] {
            view.mode = who == "the mask on the picture" ? .mask : .transform
            let before = await steps(), mode = view.mode
            guard let d = HandDrag(self, clip: main.id) else { check("Escape on the timeline with \(who)", false, "nothing held"); continue }
            d.move(to: main.start + Time(seconds: 0.7), .track(track))
            let held = timeline.plan != nil
            let v: NSView? = who == "a control" ? clipPanel.controls["mask.xy"] : who == "a number being typed" ? clipPanel.controls["mask.x"] : view
            window?.makeFirstResponder(v)
            post(key: 53)
            let back = await until { self.timeline.plan == nil }
            d.cancel()
            await pause(0.3)
            let n = await steps() - before, same = await currentProject()?.tracks == tracks
            check("Escape in a drag on the timeline puts the clip back while \(who) has the keyboard", held && back && n == 0 && same && view.mode == mode,
                  "held \(held), back \(back), \(n) steps, mode \(view.mode)")
            view.exitSpecialMode()
        }
        window?.makeFirstResponder(timeline)
        _ = try await call("clip.setMask", ["ids": ids, "remove": .bool(true)])
    }

    // MARK: from place to place

    /// The handles where the picture is bare, what is held when the window goes
    /// elsewhere, and the key that shows the film without its looks.
    func testPicturePlaces(_ main: Clip, _ ids: JSONValue, _ check: (String, Bool, String) -> Void) async throws {
        let view = playerView.overlay, id = EntityID("look_places")
        _ = try await call("look.create", ["id": .string(id.raw), "name": .string("places"), "exposure": .number(30)])
        _ = try await call("look.assign", ["look": .string(id.raw), "clips": ids])
        _ = try await call("clip.setMask", ["ids": ids, "shape": .string("rectangle"), "width": .number(0.5), "height": .number(0.5)])
        timeline.select([main.id])
        func table() -> LookUniforms? { runtime.player.built?.live.current(id) }

        go(to: .color, tab: "Grade")
        _ = await until { self.inspector.shownLook?.id == id && self.clip(self.project, main.id)?.mask != nil && table() != nil && !self.previewShown }
        await pause(0.5)
        let bare = view.isHidden
        var wrong: [String] = []
        for mode in [PictureOverlay.Mode.crop, .mask] {
            view.mode = mode
            if view.mode != mode || view.isHidden { wrong.append("\(mode) does not show") }
            if mode == .crop, !(await until { self.previewShown }) { wrong.append("no whole picture to crop") }
            view.exitSpecialMode()
            if !view.isHidden { wrong.append("\(mode) stays") }
        }
        check("in Color the handles show only while a mode on the picture is on", bare && wrong.isEmpty, "bare \(bare) \(wrong)")
        _ = await until { !self.previewShown }

        // The looks come back, and a drag that begins at once is not taken back with them.
        let stored = table(), before = await steps()
        look(without: true)
        let plain = await until { table() != stored }
        look(without: false)
        let back = await until { table() == stored }
        await pause(0.5)
        let still = await until { !self.previewShown }
        look(without: true)
        look(without: false)
        InspectorEdits.preview("look.update", ["id": .string(id.raw), "exposure": .number(-40)], in: self)
        let dragged = table()
        await pause(0.8)
        let held = table() == dragged && dragged != stored
        InspectorEdits.cancelPreview(in: self)
        let given = await until { table() == stored && !self.previewShown }
        check("the looks are back once the key is let go, and a drag right after it stays on the picture", plain && back && still && held && given,
              "without \(plain), back \(back), still gone \(still), drag held \(held), given up \(given)")

        // Another place while something on the picture is held, and while cropping.
        wrong = []
        for mode in [PictureOverlay.Mode.transform, .mask, .crop] {
            go(to: .edit, tab: "Clip")
            window?.contentView?.layoutSubtreeIfNeeded()
            _ = try await call("clip.setTransform", ["ids": ids, "scale": .number(0.6)])
            _ = await until { view.clip?.transform.scale == 0.6 }
            view.mode = mode
            if stage.guide.isHidden != (mode != .transform) { wrong.append("\(mode): the button for the guide is in the way, or gone") }
            if mode == .crop { _ = await until { self.previewShown } }
            let n = await steps()
            guard let c = view.outlines.first(where: { $0.part == .clip })?.corners ?? view.clip?.mask.map({ view.maskGeometry($0).corners }), c.count == 4 else { wrong.append("\(mode): nothing to hold"); continue }
            let p = mode == .crop ? NSPoint(x: c[0].x, y: (c[0].y + c[3].y) / 2) : NSPoint(x: (c[0].x + c[2].x) / 2, y: (c[0].y + c[2].y) / 2)
            hand(.leftMouseDown, p, in: view)
            for d in [10, 20, 30] { hand(.leftMouseDragged, NSPoint(x: p.x + CGFloat(d), y: p.y + CGFloat(d)), in: view) }
            if view.drag?.moved != true { wrong.append("\(mode): not held") }
            go(to: .color)
            if view.mode != .transform || view.drag != nil || !view.isHidden || stage.handles { wrong.append("\(mode): still on") }
            hand(.leftMouseUp, NSPoint(x: p.x + 30, y: p.y + 30), in: view)
            await pause(0.5)
            if !(await until { !self.previewShown }) { wrong.append("\(mode): its picture stays") }
            if await steps() != n { wrong.append("\(mode): \(await steps() - n) steps") }
            go(to: .edit)
            if view.isHidden || stage.guide.isHidden { wrong.append("\(mode): no handles back in Edit") }
        }
        check("what is held on the picture goes back when the window goes elsewhere, and crop and mask mode end", wrong.isEmpty, wrong.joined(separator: "; "))
        check("none of it is a step of the film's look", clip(await currentProject(), main.id)?.look == id && table() == stored, "\(await steps() - before) steps")
        _ = try await call("clip.setTransform", ["ids": ids, "scale": .number(main.transform.scale)])
        _ = try await call("look.remove", ["id": .string(id.raw)])
        _ = try await call("clip.setMask", ["ids": ids, "remove": .bool(true)])
        showTab("Clip")
    }
}
