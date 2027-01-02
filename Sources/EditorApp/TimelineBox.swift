import AppKit
import EditorCore

/// A box drawn over empty space selects the clips it touches.
extension TimelineView {
    /// Lights what the box touches now. The selection itself waits until the
    /// mouse lets go, so the panels are not filled again with every clip.
    func followBox(_ from: CGPoint, _ kept: Set<EntityID>) {
        let box = boxRect(from)
        var touched = Set<EntityID>()
        // Under the ruler and beside the names, also when it was pulled over them.
        for r in rows where !r.track.locked && r.y < box.maxY && r.y + r.height > box.minY {
            var i = r.track.firstClipIndex(endingAfter: Time(seconds: Double((box.minX - header) / pps)))
            while i < r.track.clips.count, x(r.track.clips[i].start) < box.maxX {
                touched.insert(r.track.clips[i].id)
                i += 1
            }
        }
        // With Shift it adds, and takes out what was in.
        boxed = kept.symmetricDifference(touched)
    }

    private func boxRect(_ from: CGPoint) -> NSRect {
        let to = CGPoint(x: max(header, dragPoint.x), y: max(rulerBottom, min(dragPoint.y, bounds.height)))
        return NSRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
    }

    /// The mouse came up: the box selects, a click clears, picks the gap it is in and moves the playhead there.
    func endBox(adding: Bool) {
        let picked = boxed
        endDrag()
        // An agent may have taken one away in the meantime.
        if let picked { return select(picked.filter { clip($0) != nil }.sorted()) }
        if !adding {
            select([])
            gapPicked = gap(at: downPoint)
        }
        scrub(to: downPoint.x)
    }

    func drawBox() {
        guard case .box(let from, _) = drag, dragStarted else { return }
        let box = boxRect(from).intersection(NSRect(x: visibleRect.minX + header, y: rulerBottom, width: visibleRect.width - header, height: bounds.height - rulerBottom))
        guard !box.isNull else { return }
        let shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
        Theme.you.withAlphaComponent(0.12).setFill()
        shape.fill()
        shape.lineWidth = 1
        Theme.you.setStroke()
        shape.stroke()
    }

    /// A clip as it is now.
    func clip(_ id: EntityID) -> Clip? { project.flatMap { p in (try? p.locate(clip: id)).map { p.tracks[$0.track].clips[$0.clip] } } }
}
