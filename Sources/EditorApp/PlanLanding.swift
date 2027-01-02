import AppKit
import EditorCore

extension PlanStrip {
    /// The pointer can cross the ruler and return to the strip in one reorder.
    func followCard(_ event: NSEvent) { followCard(at: event.locationInWindow, event.modifierFlags) }

    /// Tab, with a card held over the timeline: its next take, in the same place.
    func nextTake() {
        guard let d = drag, d.placing, let t = owner?.timeline, t.drop != nil,
              let count = plan.rows.first(where: { $0.card.id == d.card })?.card.takes.filter({ $0.suggested == nil }).count, count > 1 else { return }
        drag?.take = (d.take + 1) % count
        let keys = t.modifiers
        t.cancelDrop()
        followCard(at: d.at, keys)
    }

    private func followCard(at mouse: NSPoint, _ keys: NSEvent.ModifierFlags) {
        guard let d = drag, let t = owner?.timeline else { return }
        let p = convert(mouse, from: nil)
        drag?.x = p.x
        drag?.at = mouse
        needsDisplay = true
        let point = t.convert(mouse, from: nil)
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
            guard let take = takes.indices.contains(d.take) ? takes[d.take] : takes.first, let project = t.project, let owner else {
                if owner?.message?.0 != "Attach footage first" { owner?.show("Attach footage first") }
                return
            }
            let item: Landing.Item
            do { item = try owner.takeItem(take, in: project) }
            catch {
                // Said once, not again with every move of the mouse.
                let line = owner.plain("plan.attach", error)
                if owner.message?.0 != line.text { owner.say(line, PlainWords.message(error)) }
                return
            }
            t.beginDrag()
            t.drop = Incoming(take: item, card: d.card, number: d.take + 1, count: takes.count)
            t.findFilms()
            t.loadWaveforms()
            t.startTicking()
        }
        t.mouseInWindow = mouse
        t.modifiers = keys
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
