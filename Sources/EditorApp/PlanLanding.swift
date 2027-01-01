import AppKit
import EditorCore

extension PlanStrip {
    /// Crossing out of the strip ends the reorder. A return trip can cancel
    /// the drop, but can never turn it back into a plan edit.
    func followCard(_ event: NSEvent) {
        guard let d = drag, let t = owner?.timeline else { return }
        let p = convert(event.locationInWindow, from: nil)
        drag?.x = p.x
        needsDisplay = true
        if !bounds.contains(p) { drag?.placing = true }
        guard drag?.placing == true else { return }
        let point = t.convert(event.locationInWindow, from: nil)
        guard t.visibleRect.contains(point), point.x >= t.visibleRect.minX + t.header else {
            t.cancelDrop()
            return
        }
        if t.drop == nil {
            guard let card = plan.rows.first(where: { $0.card.id == d.card })?.card,
                  let take = card.takes.first(where: { $0.suggested == nil }),
                  var asset = try? t.project?.asset(take.asset) else {
                if owner?.message?.0 != "Attach footage first" { owner?.show("Attach footage first") }
                return
            }
            asset.marks = TimeRange(start: take.from, duration: take.to - take.from)
            t.beginDrag()
            t.drop = Incoming(library: [asset])
            t.findFilms()
            t.loadWaveforms()
            t.startTicking()
        }
        t.mouseInWindow = event.locationInWindow
        t.modifiers = event.modifierFlags
        t.followMouse()
    }

    @discardableResult
    func cancelCard() -> Bool {
        guard let drag else { return false }
        self.drag = nil
        if drag.placing { owner?.timeline.cancelDrop() }
        needsDisplay = true
        return true
    }
}
