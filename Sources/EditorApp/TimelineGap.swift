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
        return r.track.gap(at: Time(seconds: Double((p.x - header) / pps))).map { Gap(track: r.track.id, range: $0) }
    }

    /// The picked gap, as long as it is still there just like that.
    var pickedGap: Gap? {
        guard let g = gapPicked, selection.isEmpty, let t = project?.tracks.first(where: { $0.id == g.track }), !t.locked else { return nil }
        return t.gap(at: g.range.start) == g.range ? g : nil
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
        guard let g = pickedGap else { return }
        gapPicked = nil
        Task { await close(g) }
    }

    /// Looked at again in the project it is done to: an agent may have put
    /// something there since the click.
    func close(_ g: Gap) async {
        guard let owner else { return }
        _ = await owner.perform(in: owner.openSession) { try Blade.close(g.range, on: g.track, in: $0) }
    }
}
