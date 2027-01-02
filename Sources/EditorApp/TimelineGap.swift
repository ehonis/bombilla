import AppKit
import EditorCore

/// The empty space between two clips: a click picks it, Delete or its menu closes it.
extension TimelineView {
    struct Gap: Equatable {
        var track: EntityID
        var range: TimeRange
    }

    /// The gap at a point; the space after the last clip is none.
    func gap(at p: CGPoint) -> Gap? {
        guard p.y >= rulerBottom, p.x >= visibleRect.minX + header, let r = row(atY: p.y), !r.track.locked else { return nil }
        let t = Time(seconds: Double((p.x - header) / pps)), i = r.track.firstClipIndex(endingAfter: t)
        guard i < r.track.clips.count, r.track.clips[i].start > t else { return nil }
        let from = i > 0 ? r.track.clips[i - 1].end : .zero
        return Gap(track: r.track.id, range: TimeRange(start: from, end: r.track.clips[i].start))
    }

    /// The picked gap, as long as it is still there just like that.
    var pickedGap: Gap? {
        guard let g = gapPicked, selection.isEmpty, let t = project?.tracks.first(where: { $0.id == g.track }), !t.locked else { return nil }
        let i = t.firstClipIndex(endingAfter: g.range.start)
        guard i < t.clips.count, t.clips[i].start == g.range.end, (i > 0 ? t.clips[i - 1].end : .zero) == g.range.start else { return nil }
        return g
    }

    func drawGap() {
        guard let g = pickedGap, plan == nil, let r = rows.first(where: { $0.track.id == g.track }) else { return }
        let a = x(g.range.start), b = x(g.range.end)
        let shape = NSBezierPath(roundedRect: NSRect(x: a + 1.5, y: r.y + 1, width: max(2, b - a - 3), height: r.height - 2), xRadius: min(6, (b - a) / 3), yRadius: 6)
        Theme.you.withAlphaComponent(0.08).setFill()
        shape.fill()
        shape.lineWidth = 2
        Theme.you.setStroke()
        shape.stroke()
    }

    @objc func menuCloseGap(_ i: NSMenuItem) { closeGap() }

    /// What comes after it on its track moves up. The other tracks stay, but
    /// titles go with their shots as in every edit by hand.
    func closeGap() {
        guard let g = pickedGap, let owner else { return }
        gapPicked = nil
        let session = owner.openSession
        Task { _ = await owner.perform([DeleteRange(start: g.range.start, end: g.range.end, ripple: true, tracks: [g.track])], in: session) }
    }
}
