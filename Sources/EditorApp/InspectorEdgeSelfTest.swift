import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testInspectorEdges(asset: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        let tab = editPlace.tab, inspectorTab = editPlace.inspector.tab
        let library = editPlace.showsLibrary, inspector = editPlace.showsInspector
        defer {
            go(to: .edit, tab: inspectorTab)
            if tab != inspectorTab { editPlace.tab = tab }
            if editPlace.showsLibrary != library { editPlace.show(library: library) }
            if editPlace.showsInspector != inspector { editPlace.show(inspector: inspector) }
        }
        go(to: .edit, tab: "Effects")
        // With Media open in a narrow window the inspector drawer covers
        // the picture's corner. A press there folds Move and scale instead.
        if editPlace.columns.drawer && library { editPlace.show(library: false) }
        guard let film = try await stage(asset), let a = clip(film.start, film.a), let b = clip(film.start, film.b) else {
            return check("Clips for inspector checks", false, "")
        }
        comeForward()
        testScrubLimits(check)
        try await testKeyframeBoundaries(a, b, film.start.settings.frameRate, check)
        try await testKeyEdits(a, b, film.start.settings.frameRate, check)
        _ = try await call("clip.removeKeyframes", ["clip": .string(a.id.raw)])
        _ = await until { self.effectsPanel.clip?.keyframes.isEmpty == true }
        try await testFineRelease(a.id, b.id, check)
        try await testEndValues(a, film.start.settings.frameRate, check)
    }

    private func testScrubLimits(_ check: (String, Bool, String) -> Void) {
        let field = ScrubNumberField(range: -180...180)
        func scrub(_ start: Double, _ dx: CGFloat, _ flags: NSEvent.ModifierFlags = []) -> Double {
            field.value = start
            let p = NSPoint(x: dx, y: 0)
            field.mouseDown(with: mouse(.leftMouseDown, .zero, in: field, flags))
            field.mouseDragged(with: mouse(.leftMouseDragged, p, in: field, flags))
            let limit = field.value
            field.mouseDragged(with: mouse(.leftMouseDragged, .zero, in: field, flags))
            field.mouseUp(with: mouse(.leftMouseUp, .zero, in: field, flags))
            check("Scrub from \(start) by \(dx) returns exactly", field.value == start, "\(field.value)")
            return limit
        }
        let high = scrub(179.6, 300), low = scrub(-179.6, -300), coarse = scrub(176, 300, .shift)
        check("A partial step reaches either rotation limit", high == 180 && low == -180 && coarse == 180, "\(high), \(low), \(coarse)")
        field.range = 0...100
        let beyond = scrub(125, 10), inward = scrub(125, -10), top = scrub(99.8, 10)
        check("An outlying number moves only inward", beyond == 125 && inward < 125 && top == 100, "")
    }

    private func testFineRelease(_ a: EntityID, _ b: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        timeline.select([a])
        if let pad = await steady({ self.effectsPanel.place?.pad }) {
            let n = await steps()
            var p = fineDrag(pad)
            let fine = pad.point.x
            p.x += 1
            hand(.leftMouseDragged, p, in: pad)
            hand(.leftMouseUp, p, in: pad)
            _ = await until { await self.steps() > n }
            let saved = clip(await currentProject(), a)?.transform.x
            check("One point after Option on the pad preserves the fine position in one edit",
                  await steps() == n + 1 && fine != 0.5 && saved == fine, "\(fine) → \(saved ?? -1)")
        } else { check("Position pad for fine release", false, "") }

        showTab("Color")
        inspector.showTab("Adjust")
        let id = "look_release"
        _ = try await call("look.create", ["id": .string(id), "exposure": .number(1)])
        _ = try await call("look.assign", ["look": .string(id), "clips": .array([.string(a.raw), .string(b.raw)])])
        _ = await until { self.inspector.shownLook?.id.raw == id }
        guard let s = slider("contrast", in: inspector), let cell = s.cell as? TrackSliderCell else {
            return check("Contrast for fine release", false, "")
        }
        window?.layoutIfNeeded()
        let start = knob(s), n = await steps()
        hand(.leftMouseDown, start, in: s, .option)
        hand(.leftMouseUp, start, in: s)
        check("Option click leaves fine mode", !s.fineDrag, "")
        let travel = cell.barRect(flipped: s.isFlipped).width - cell.knobRect(flipped: s.isFlipped).width
        var p = start
        hand(.leftMouseDown, p, in: s, .option)
        p.x += 4 * travel / (s.maxValue - s.minValue)
        hand(.leftMouseDragged, p, in: s, .option)
        p.x += 1
        hand(.leftMouseDragged, p, in: s)
        hand(.leftMouseUp, p, in: s)
        _ = await until { await self.steps() > n }
        _ = await until { self.inspector.shownLook?.contrast == 0.4 }
        let saved = inspector.shownLook?.contrast
        check("One point after Option saves Contrast 0.4 in one edit", await steps() == n + 1 && saved == 0.4, "\(saved ?? -1)")
        p = fineDrag(s)
        p.x += 12
        hand(.leftMouseDragged, p, in: s)
        hand(.leftMouseUp, p, in: s)
        let whole = await until { self.inspector.shownLook?.contrast == s.doubleValue.rounded() }
        check("A longer drag after Option resumes whole steps", whole && s.doubleValue > 1, "\(s.doubleValue)")

        guard let button = inspector.allSubviews.compactMap({ $0 as? SoftButton }).first(where: { $0.title == "Changes affect 2 clips" }) else {
            return check("Shared look button", false, "")
        }
        var plain = true
        for _ in 1...3 {
            await Hands.click(button)
            plain = plain && button.color != Theme.you
        }
        let source = inspector.allSubviews.compactMap { $0 as? FoldingSection }.first { $0.storageKey == "color.source" }
        check("Three clicks open Source without latching the shared look button", plain && source?.isOpen == true, "")
        source?.isOpen = false
        _ = try await call("look.remove", ["id": .string(id)])
    }
}
