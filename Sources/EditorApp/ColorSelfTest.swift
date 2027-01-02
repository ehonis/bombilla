import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on curves, LUTs, glow and how footage is read.
extension MainWindowController {
    func testColor(_ check: (String, Bool, String) -> Void) async throws {
        testAccentExamples(check)
        testInspectorVisuals(check)
        guard let main = await currentProject()?.tracks.first(where: { $0.kind == .main })?.clips.first else { return check("a clip to color", false, "") }
        showTab("Color")
        timeline.select([main.id])
        _ = await until { self.lastPanelTarget == [main.id] }
        func look() async -> Look? {
            guard let p = await currentProject(), let (t, c) = try? p.locate(clip: main.id) else { return nil }
            return (p.tracks[t].clips[c].look ?? p.tracks[t].look).flatMap { id in p.looks.first { $0.id == id } }
        }
        _ = try await call("look.create", ["id": .string("look_selftest"), "name": .string("curves")])
        _ = try await call("look.assign", ["look": .string("look_selftest"), "clips": .array([.string(main.id.raw)])])
        _ = await until { self.inspector.shownLook?.id == "look_selftest" }

        // A point put on the curve and pulled up, as the mouse does it.
        let view = inspector.curveEditor
        inspector.showTab("Curves")
        view.layoutSubtreeIfNeeded()
        func mouse(_ type: NSEvent.EventType, _ p: [Double], clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(view.place(p), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        let revision = await runtime.editor.session?.revision ?? 0
        view.mouseDown(with: mouse(.leftMouseDown, [0.5, 0.5]))
        for y in [0.55, 0.6, 0.65] { view.mouseDragged(with: mouse(.leftMouseDragged, [0.5, y])) }
        let flat = LookUniforms(Look(id: "look_selftest", name: ""))
        let live = await until { self.runtime.player.built?.live.current("look_selftest").map { $0 != flat } == true }
        view.mouseUp(with: mouse(.leftMouseUp, [0.5, 0.65]))
        var ok = await until { (await look()?.curves["all"]?.count ?? 0) == 3 }
        let points = await look()?.curves["all"] ?? []
        let steps = (await runtime.editor.session?.revision ?? 0) - revision
        check("a point drawn on the curve is one change, seen while it is dragged",
              ok && live && steps == 1 && abs(points[1][0] - 0.5) < 0.02 && abs(points[1][1] - 0.65) < 0.02, "live \(live), \(steps) steps, \(points)")
        _ = await until { self.inspector.shownLook?.curves["all"]?.count == 3 }
        view.mouseDown(with: mouse(.leftMouseDown, points.count > 1 ? points[1] : [0.5, 0.65], clicks: 2))
        ok = await until { await look()?.curves.isEmpty == true }
        check("a double click takes the point away", ok, "\(await look()?.curves ?? [:])")

        // A LUT, in and out.
        let cube = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString.prefix(6)).cube")
        defer { try? FileManager.default.removeItem(at: cube) }
        try Data("LUT_3D_SIZE 2\n1 1 1\n0 1 1\n1 0 1\n0 0 1\n1 1 0\n0 1 0\n1 0 0\n0 0 0\n".utf8).write(to: cube)
        await inspector.setLUT(cube.path)
        ok = await until { self.inspector.shownLook?.lut != nil }
        check("a LUT is brought into the look", ok, "")
        try await testGrade(check)
        await inspector.setLUT(nil)
        ok = await until { self.inspector.shownLook != nil && self.inspector.shownLook?.lut == nil }
        check("and taken out", ok, "")

        // Flat footage.
        inspector.inputPopup.selectItem(at: 1)
        inspector.inputPopup.sendAction(inspector.inputPopup.action, to: inspector.inputPopup.target)
        ok = await until { await self.currentProject()?.media.first { $0.id == main.asset }?.input?.kind == .dlogm }
        check("footage can be read as D-Log M", ok, "")
        _ = await until { self.inspector.inputPopup.indexOfSelectedItem == 1 }
        inspector.inputPopup.selectItem(at: 0)
        inspector.inputPopup.sendAction(inspector.inputPopup.action, to: inspector.inputPopup.target)
        ok = await until { await self.currentProject()?.media.first { $0.id == main.asset }?.input == nil }
        check("and as normal again", ok, "")
        check("the looks that come with the app are in the preset list", inspector.gallery.names.contains("Last light"), inspector.gallery.names.joined(separator: ","))

        // Control kit: HSL ColorBandPicker, changed-dot reset, and log2 scale mapping.
        inspector.showTab("HSL")
        let picker = inspector.allSubviews.compactMap { $0 as? ColorBandPicker }.first
        check("the HSL tab picks a color band", picker != nil, "")
        let logTest = TrackSlider(value: 1, minValue: 0.1, maxValue: 4, target: nil, action: nil)
        logTest.style = .log2(center: 1)
        check("log2 TrackSlider centers 1.0 at 50% of the track", abs(logTest.fraction(for: 1) - 0.5) < 0.001 && abs(logTest.value(for: 0.5) - 1) < 0.001, "\(logTest.fraction(for: 1))")

        _ = try await call("look.remove", ["id": .string("look_selftest")])
        try await testColorPictures(check)
        inspector.showTab("Adjust")
    }

    func debugTestTools() -> [Tool] {
        #if DEBUG
        let w = AppBox(value: self)
        return [
            Tool("ui.debugGesture", .manage, "Debug-only helper to drive overlay modes, hover and focus for visual inspection.", [
                Parameter("fineDrag", .oneOf(["rotation.value", "scale", "position"]), "Start an Option drag on a visible Effects control for a picture"),
                Parameter("overlayMode", .string, "transform, crop, or mask"),
                Parameter("hoverKind", .string, "View class name or identifier to hover"),
                Parameter("focusKind", .string, "View class name or identifier to focus"),
                Parameter("accentMode", .string, "solid, gradient, or three"),
                Parameter("galleryMode", .string, "strip or grid"),
                Parameter("openSection", .string, "FoldingSection key to open"),
            ]) { _, args in
                let fineDrag = try args.string("fineDrag")
                let overlayMode = try args.string("overlayMode")
                let hoverKind = try args.string("hoverKind")
                let focusKind = try args.string("focusKind")
                let accentMode = try args.string("accentMode")
                let galleryMode = try args.string("galleryMode")
                let openSection = try args.string("openSection")
                return await MainActor.run {
                    let ctrl = w.value
                    if let fineDrag, let v = ctrl.effectsPanel.controls[fineDrag], v.window != nil, !v.isHiddenOrHasHiddenAncestor {
                        _ = ctrl.fineDrag(v)
                    }
                    if let m = overlayMode {
                        switch m {
                        case "crop": ctrl.playerView.overlay.mode = .crop
                        case "mask": ctrl.playerView.overlay.mode = .mask
                        default: ctrl.playerView.overlay.mode = .transform
                        }
                        ctrl.clipPanel.refresh()
                    }
                    if let g = galleryMode {
                        ctrl.inspector.gallery.layoutMode = g == "grid" ? .grid : .strip
                    }
                    if let am = accentMode {
                        if let seg = ctrl.accentPanel.allSubviews.compactMap({ $0 as? SegmentedChoice }).first {
                            let idx = am == "gradient" ? 1 : am == "three" ? 2 : 0
                            seg.selectedIndex = idx
                            seg.onSelect?(idx)
                        }
                    }
                    if let key = openSection, let root = ctrl.window?.contentView {
                        for sec in root.allSubviews.compactMap({ $0 as? FoldingSection }) where sec.storageKey == key {
                            sec.isOpen = true
                        }
                    }
                    @MainActor func findView(_ query: String) -> NSView? {
                        guard let root = ctrl.window?.contentView else { return nil }
                        let visible = root.allSubviews.filter { !$0.isHiddenOrHasHiddenAncestor }
                        return visible.first { $0.identifier?.rawValue == query }
                            ?? visible.first { String(describing: type(of: $0)) == query }
                    }
                    if let fk = focusKind, let v = findView(fk) {
                        NSApp.activate(ignoringOtherApps: true)
                        ctrl.window?.makeKeyAndOrderFront(nil)
                        ctrl.window?.makeFirstResponder(v)
                        v.needsDisplay = true
                    }
                    if let hk = hoverKind, let v = findView(hk) {
                        let mid = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
                        if let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: mid, modifierFlags: [],
                                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                                              windowNumber: ctrl.window?.windowNumber ?? 0, context: nil,
                                                              eventNumber: 0, trackingNumber: 0, userData: nil) {
                            v.mouseEntered(with: enter)
                        }
                        if let move = NSEvent.mouseEvent(with: .mouseMoved, location: mid, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: ctrl.window?.windowNumber ?? 0, context: nil,
                                                         eventNumber: 0, clickCount: 0, pressure: 0) {
                            v.mouseMoved(with: move)
                        }
                        v.needsDisplay = true
                    }
                    return .object(["ok": .bool(true)])
                }
            },
        ] + selfTestPartTools()
        #else
        return []
        #endif
    }
}
