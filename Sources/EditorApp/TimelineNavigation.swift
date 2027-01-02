import AppKit
import EditorCore

extension TimelineView {
    /// A step or jump reveals its destination once. Manual scrolling after
    /// that stays put, even as the player reports more frames.
    func revealDestination(_ time: Time) {
        guard let sv = scrollView, window != nil, !isCarrying else { return }
        let seen = sv.contentView.bounds, px = x(time)
        let left = seen.minX + header + 40, right = seen.maxX - 40
        guard px < left || px > right else { return }
        let target = px < left ? px - header - 40 : px - seen.width + 40
        sv.contentView.scroll(to: NSPoint(x: min(max(0, target), max(0, bounds.width - seen.width)), y: seen.minY))
        sv.reflectScrolledClipView(sv.contentView)
    }

    var zoomAnchor: CGFloat {
        let seen = visibleRect, left = seen.minX + header, head = x(playhead)
        return head >= left && head < seen.maxX ? head : (left + seen.maxX) / 2
    }
}
