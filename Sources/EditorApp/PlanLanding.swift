import AppKit
import EditorCore

extension PlanStrip {
    /// The pointer can cross the ruler and return to the strip in one reorder.
    func followCard(_ event: NSEvent) {
        guard let d = drag, let t = owner?.timeline else { return }
        let p = convert(event.locationInWindow, from: nil)
        drag?.x = p.x
        needsDisplay = true
        let point = t.convert(event.locationInWindow, from: nil)
        let placing = t.visibleRect.contains(point) && point.x >= t.visibleRect.minX + t.header
        drag?.placing = placing
        guard placing else {
            if d.placing {
                t.cancelDrop()
                owner?.clearAttachmentHint()
            }
            return
        }
        if t.drop == nil {
            let takes = plan.rows.first { $0.card.id == d.card }?.card.takes.filter { $0.suggested == nil } ?? []
            guard let take = takes.first, var asset = try? t.project?.asset(take.asset) else {
                if owner?.message?.0 != "Attach footage first" { owner?.show("Attach footage first") }
                return
            }
            asset.marks = TimeRange(start: take.from, duration: take.to - take.from)
            t.beginDrag()
            t.drop = Incoming(library: [asset], takes: takes.count)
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
        if drag.placing {
            owner?.timeline.cancelDrop()
            owner?.clearAttachmentHint()
        }
        needsDisplay = true
        return true
    }
}
