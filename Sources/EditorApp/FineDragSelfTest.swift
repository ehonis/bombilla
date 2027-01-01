import AppKit
import EditorCore

extension MainWindowController {
    /// Stop partway through for a picture, or continue through release and undo.
    func fineDrag(_ view: NSView) -> NSPoint {
        let start = (view as? TrackSlider).map(knob) ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        hand(.leftMouseDown, start, in: view, .option)
        var p = start
        for _ in 1...8 {
            p.x += 1
            hand(.leftMouseDragged, p, in: view, .option)
        }
        return p
    }

    func testFineDrags(_ id: EntityID, _ check: (String, Bool, String) -> Void) async throws {
        showTab("Effects")
        timeline.select([id])
        _ = await until { self.effectsPanel.selection == [id] }
        for key in ["rotation.value", "scale", "position"] {
            for order in ["mouse first", "Option first", "change gears"] {
                let name = "Fine drag on \(key), \(order), keeps the preview in one undo"
                guard let v = await steady({ self.effectsPanel.controls[key] }),
                      let original = clip(await currentProject(), id) else { check(name, false, "missing control"); continue }
                let before = await steps()
                func shown() -> Double {
                    if let pad = v as? XYPad { return pad.point.x }
                    return v.doubleValue
                }
                let start = shown(), p = fineDrag(v), preview = shown()
                if order == "change gears" {
                    for flags: NSEvent.ModifierFlags in [.shift, [], .option] { hand(.leftMouseDragged, p, in: v, flags) }
                }
                let stable = shown() == preview
                hand(.leftMouseUp, p, in: v, order == "mouse first" ? .option : [])
                _ = await until(1) { await self.steps() > before }
                let change = await steps() - before
                let after = clip(await currentProject(), id)?.transform
                let saved = key == "rotation.value" ? after?.rotation : key == "scale" ? after?.scale : after?.x
                if change > 0 { _ = try await call("history.undo", [:]) }
                let restored = await until { self.clip(self.project, id) == original }
                check(name, stable && preview != start && saved == preview && change == 1 && restored,
                      "\(start) → \(preview) → \(saved ?? -1), stable \(stable), steps \(change)")
            }
        }
    }
}
