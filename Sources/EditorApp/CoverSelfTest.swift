import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on what is dragged on the picture: covers and clips.
extension MainWindowController {
    func testPicture(_ check: (String, Bool, String) -> Void) async throws {
        let view = playerView.overlay
        func press(_ key: String) { (clipPanel.controls[key] as? NSButton)?.performClick(nil) }
        func mouse(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ a: NSPoint, by dx: CGFloat, _ dy: CGFloat, midway: (() async -> Void)? = nil) async {
            view.mouseDown(with: mouse(.leftMouseDown, a))
            for k in 1...4 { view.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: a.x + dx * CGFloat(k) / 4, y: a.y + dy * CGFloat(k) / 4))) }
            await midway?()
            view.mouseUp(with: mouse(.leftMouseUp, NSPoint(x: a.x + dx, y: a.y + dy)))
        }
        func middle(_ o: PictureOverlay.Outline) -> NSPoint {
            NSPoint(x: o.corners.map(\.x).reduce(0, +) / 4, y: o.corners.map(\.y).reduce(0, +) / 4)
        }
        guard let main = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first else { return check("a clip to cover", false, "") }
        let t = main.start + Time(seconds: min(0.5, main.duration.seconds / 2)).snapped(to: .fps30)
        _ = try await call("player.seek", ["time": .number(t.seconds)])
        _ = await until { self.runtime.player.currentTime == t && self.timeline.playhead == t }
        timeline.select([main.id])
        showTab("Clip")
        _ = await until { self.clipPanel.controls["cover.box"] != nil }

        // A box, moved and resized on the picture.
        press("cover.box")
        var ok = await until { view.outlines.contains { if case .cover = $0.part { true } else { false } } }
        func outline() -> PictureOverlay.Outline? { view.outlines.last { if case .cover = $0.part { true } else { false } } }
        check("Box by hand puts a box on the picture", ok, "\(view.outlines.map(\.name))")
        guard let first = outline(), case .cover(let id) = first.part else { return }
        func cover() async -> Cover? { await currentProject()?.covers.first { $0.id == id } }
        let source = main.sourceTime(at: t), box = await cover()?.box(at: source)
        var live = false
        await drag(middle(first), by: 30, 20) { live = self.runtime.player.built?.live.boxes(main.asset, at: source).first.map { $0.box.x > (box?.x ?? 1) } ?? false }
        ok = await until { (await cover()?.pins.count ?? 0) == 1 }
        let moved = await cover()?.box(at: source)
        check("a box follows the mouse on the picture and stays where it is let go", live && ok && moved!.x > box!.x && moved!.y > box!.y && moved!.width == box!.width, "\(live) \(String(describing: moved))")
        ok = await until { outline().map { middle($0).x > middle(first).x + 25 } ?? false }
        check("its outline is where the box is", ok, "\(first.corners) \(outline()?.corners ?? [])")
        if let o = outline() { await drag(o.corners[2], by: 20, 0) }
        ok = await until { (await cover()?.box(at: source)?.width ?? 0) > box!.width * 1.02 }
        check("a corner resizes it", ok, "\(String(describing: await cover()?.box(at: source)))")
        ok = await until { self.clipPanel.controls["cover.when.\(id)"] != nil && self.clipPanel.controls["cover.reset.\(id)"] != nil }
        if let m = clipPanel.controls["cover.when.\(id)"] as? NSPopUpButton { m.selectItem(at: 1); m.sendAction(m.action, to: m.target) }
        let from = await until { await cover()?.from == source }
        check("a box can show from the playhead on", ok && from, "\(String(describing: await cover()?.from))")
        press("cover.reset.\(id)")
        ok = await until { await cover()?.pins.isEmpty == true }
        check("moves by hand are taken back", ok, "")
        _ = await until { self.project?.covers.first?.pins.isEmpty == true }
        if let o = outline() {
            view.mouseDown(with: mouse(.leftMouseDown, middle(o)))
            view.mouseUp(with: mouse(.leftMouseUp, middle(o)))
        }
        ok = view.removePicked()
        let gone = await until { await self.currentProject()?.covers.isEmpty == true }
        check("Delete removes the box clicked last", ok && gone, "")

        _ = await until { self.project?.covers.isEmpty == true }
        for menu in [true, false] {
            _ = try await call("history.undo", [:])
            _ = await until { self.project?.covers.first?.id == id && outline() != nil }
            _ = await front(window)
            if let o = outline() {
                view.mouseDown(with: mouse(.leftMouseDown, middle(o)))
                view.mouseUp(with: mouse(.leftMouseUp, middle(o)))
            }
            let picked = view.picked == id && window?.firstResponder === view
            var sent = false
            if menu, let app = NSApp.delegate as? AppDelegate, let item = app.menuItem(for: #selector(NSText.delete(_:))),
               let action = item.action, app.enabled(item) {
                sent = NSApp.sendAction(action, to: item.target, from: item)
            } else if !menu {
                self.press(117, "\u{F728}", [])
                sent = true
            }
            let removed = await until { self.project?.covers.isEmpty == true }
            check((menu ? "Edit › Delete" : "Forward Delete") + " keeps the clip under a picked box",
                  picked && sent && removed && project?.containsID(main.id) == true, "picked \(picked), sent \(sent), removed \(removed), \(timeline.selection)")
        }

        // A clip above, chosen and moved on the picture.
        guard let track = await currentProject()?.tracks.first(where: { t in t.kind == .overlay && !t.locked && !t.overlapping(TimeRange(start: main.start, duration: Time(seconds: 1))).isEmpty == false }) else {
            return check("a free overlay track", false, "")
        }
        let made = try await call("layer.create", ["engine": .string("shape"), "track": .string(track.id.raw), "start": .number(main.start.seconds), "length": .number(1)])
        let above = EntityID(made["layer"]?["clips"]?.arrayValue?.first?["id"]?.stringValue ?? "")
        _ = try await call("clip.setTransform", ["ids": .array([.string(above.raw)]), "scale": .number(0.4)])
        _ = await until { self.clip(self.project, above)?.transform.scale == 0.4 }
        timeline.select([])
        let r = playerView.pictureRect, at = NSPoint(x: r.midX, y: r.midY)
        view.mouseDown(with: mouse(.leftMouseDown, at))
        view.mouseUp(with: mouse(.leftMouseUp, at))
        ok = await until { self.timeline.selection == [above] && view.outlines.contains { $0.part == .clip } }
        check("a click on the picture selects the clip there", ok, "\(timeline.selection)")
        await drag(at, by: 40, -30)
        ok = await until { (self.clip(await self.currentProject(), above)?.transform.x ?? 0) > 0.51 }
        let tr = clip(await currentProject(), above)?.transform
        check("a selected clip is moved on the picture", ok && (tr?.y ?? 1) < 0.49, "\(String(describing: tr))")
        _ = await until { abs((view.outlines.first.map { middle($0).x } ?? 0) - at.x - 40) < 2 }
        if let o = view.outlines.first {
            check("transform corners offer both resize diagonals over their hit areas",
                  o.diagonal(0) != o.diagonal(1) && o.corners.indices.allSatisfy { view.part(at: o.corners[$0])?.corner == $0 }, "")
            await drag(o.corners[2], by: 30, 30)
        }
        ok = await until { (self.clip(await self.currentProject(), above)?.transform.scale ?? 0) > 0.42 }
        check("its corner resizes it", ok, "\(String(describing: clip(await currentProject(), above)?.transform))")

        _ = await until { view.drag == nil && view.rotateHandlePoint != nil }
        let prior = revision, handle = view.rotateHandlePoint
        var held = false
        if let rh = handle {
            await drag(rh, by: 45, 25) {
                held = view.drag?.command != nil
                self.showTab("Effects")
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        check("Switching inspector tabs cancels a rotation before release", held && view.drag == nil && view.rotateHandlePoint == handle && revision == prior, "")
        showTab("Clip")
        window?.contentView?.layoutSubtreeIfNeeded()

        // On-picture rotation handle rotates the clip in one undo step.
        if let rh = view.rotateHandlePoint { await drag(rh, by: 45, 25) }
        ok = await until { abs(self.clip(await self.currentProject(), above)?.transform.rotation ?? 0) > 2 }
        check("on-picture rotate handle rotates the selected clip", ok, "\(String(describing: clip(await currentProject(), above)?.transform.rotation))")

        // On-picture mask mode moves the mask and adjusts its feather.
        _ = try await call("clip.setMask", ["ids": .array([.string(main.id.raw)]), "shape": .string("rectangle"), "width": .number(0.7), "height": .number(0.5)])
        _ = await until { self.clip(self.project, main.id)?.mask != nil }
        timeline.select([main.id])
        _ = await until { self.timeline.selection == [main.id] && view.outlines.contains { $0.part == .clip } }
        view.toggleMaskMode()
        await drag(NSPoint(x: r.midX, y: r.midY), by: 24, 16)
        ok = await until { (self.clip(await self.currentProject(), main.id)?.mask?.x ?? 0.5) > 0.53 }
        check("on-picture mask mode drags the mask position", ok && view.isEditingMask, "\(String(describing: clip(await currentProject(), main.id)?.mask))")
        _ = try await call("clip.setMask", ["ids": .array([.string(main.id.raw)]), "remove": .bool(true)])
        view.exitSpecialMode()

        _ = try await call("clip.remove", ["ids": .array([.string(above.raw)])])
        timeline.select([])
    }
}
