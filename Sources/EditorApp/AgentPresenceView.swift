import AppKit

/// What `AgentPresence` draws over the timeline: the agent's playhead, the
/// rings of the clips it just touched, and the mark at an edge when its
/// playhead is out of view. It lies over the visible part of the timeline
/// and redraws only where something changed, so the timeline under it is
/// never drawn again for it. It lets every click through, but the mark's.
@MainActor
final class AgentPresenceView: NSView {
    struct Picture: Equatable {
        struct Ring: Equatable {
            var rect: NSRect
            var radius: CGFloat
            var alpha: CGFloat
        }
        /// The agent's playhead across this view, nil when there is none.
        var head: CGFloat?, person: CGFloat?
        var alpha: CGFloat = 0
        var live = false
        /// Where the timeline's top is in this view: it scrolls up and down.
        var top: CGFloat = 0
        var ruler: CGFloat = 40
        var rings: [Ring] = []

        static let none = Picture()
    }

    enum Side { case left, right }

    var onClick: (() -> Void)?
    private(set) var picture = Picture.none
    /// The lane boundary. Only the hollow head may straddle zero.
    private let header = TimelineView.headerWidth

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityRole(.button)
        setAccessibilityLabel("Go to where the agent is working")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    private(set) var target: NSRect?

    override func setFrameSize(_ size: NSSize) {
        let resized = size != frame.size
        super.setFrameSize(size)
        if resized { needsDisplay = true; updateTarget() }
    }

    func show(_ p: Picture) {
        guard p != picture else { return }
        for r in areas(picture) + areas(p) { setNeedsDisplay(r) }
        picture = p
        updateTarget()
    }

    private func updateTarget() {
        let next = picture.live && picture.alpha > 0.5 ? edgeRect(picture)?.insetBy(dx: -4, dy: -4) : nil
        guard next != target else { return }
        target = next
        removeAllToolTips()
        if let next { addToolTip(next, owner: "Go to where the agent is working" as NSString, userData: nil) }
        window?.invalidateCursorRects(for: self)
        setAccessibilityElement(next != nil)
    }

    /// Where a picture draws: what has to be drawn again when it changes.
    func areas(_ p: Picture) -> [NSRect] {
        var out = p.rings.map { $0.rect.insetBy(dx: -3, dy: -3) }
        if let e = edgeRect(p) {
            out.append(edgeBackground(e))
        } else if let x = p.head {
            let shaft = x.rounded(), center = headCenter(shaft, p)
            out.append(NSRect(x: min(shaft, center) - 10, y: 0, width: abs(center - shaft) + 20, height: bounds.height))
        }
        return out
    }

    /// Which edge the agent's playhead is past, when it is out of view.
    func side(_ p: Picture) -> Side? {
        guard let x = p.head, p.alpha > 0 else { return nil }
        if x < header - 1 { return .left }
        if x > bounds.maxX + 1 { return .right }
        return nil
    }

    /// The mark at that edge, level with the times: under them are the names of markers.
    func edgeRect(_ p: Picture) -> NSRect? {
        guard let s = side(p) else { return nil }
        let size = NSSize(width: 22, height: 18), y = max(4, p.top + (TimelineView.timesHeight - size.height) / 2)
        return NSRect(x: s == .left ? header + 6 : bounds.maxX - size.width - 6, y: y, width: size.width, height: size.height)
    }

    private func edgeBackground(_ rect: NSRect) -> NSRect { rect.insetBy(dx: -6, dy: -4) }
    var covered: NSRect? { edgeRect(picture).map(edgeBackground) }

    var edge: Side? { side(picture) }

    #if DEBUG
    /// How long each drawing took, during the burst in `ui.perfTest`.
    var drawMs: [Double]?
    #endif

    override func draw(_ dirty: NSRect) {
        let p = picture
        NSGraphicsContext.saveGraphicsState()
        #if DEBUG
        let t0 = CACurrentMediaTime()
        defer { drawMs?.append((CACurrentMediaTime() - t0) * 1000) }
        #endif
        defer { NSGraphicsContext.restoreGraphicsState() }
        // Even the rings leave the person's amber shaft intact.
        if let x = p.person {
            let mask = NSBezierPath(rect: bounds)
            mask.append(NSBezierPath(rect: NSRect(x: x - 1, y: 0, width: 2, height: bounds.height)))
            mask.windingRule = .evenOdd
            mask.addClip()
        }
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: header, y: 0, width: max(0, bounds.width - header), height: bounds.height).clip()
        for r in p.rings {
            let ring = NSBezierPath(roundedRect: r.rect.insetBy(dx: 1, dy: 1), xRadius: max(0, r.radius - 1), yRadius: max(0, r.radius - 1))
            ring.lineWidth = Accessibility.increaseContrast ? 3 : 2
            Theme.agent.withAlphaComponent(r.alpha).setStroke()
            ring.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let x = p.head?.rounded(), p.alpha > 0 else { return }
        if let e = edgeRect(p), let s = side(p) { drawEdge(e, s, p.alpha) } else { drawHead(x, p) }
    }

    private func headCenter(_ x: CGFloat, _ p: Picture) -> CGFloat {
        // At the same frame, put the hollow head beside the solid one.
        var center = min(x, bounds.maxX - 7)
        if let person = p.person, abs(person - center) < 14 {
            center = person + 14 <= bounds.maxX - 7 && x >= person ? person + 14 : person - 14
        }
        return center
    }

    /// The agent's playhead: the person's shape in daylight, with a hollow
    /// head, so where the two meet the person's still shows.
    private func drawHead(_ x: CGFloat, _ p: Picture) {
        let a = p.alpha, top = p.top
        NSColor.black.withAlphaComponent(0.35 * a).setFill()
        NSRect(x: x - 2, y: top + p.ruler, width: 4, height: max(0, bounds.height - top - p.ruler)).fill()
        let center = headCenter(x, p)
        let l = center - 5.5, r = center + 5.5, t = top + 3.75, side = top + 11, tip = top + 18.5, round: CGFloat = 3
        Theme.agent.withAlphaComponent(a).setStroke()
        if x != p.person {
            let shaft = NSBezierPath()
            shaft.move(to: NSPoint(x: center, y: tip))
            shaft.line(to: NSPoint(x: x, y: top + 26))
            shaft.line(to: NSPoint(x: x, y: bounds.maxY))
            shaft.lineWidth = Accessibility.increaseContrast ? 3 : 2
            shaft.stroke()
        }
        let head = NSBezierPath()
        head.move(to: NSPoint(x: l, y: side))
        head.line(to: NSPoint(x: l, y: t + round))
        head.appendArc(from: NSPoint(x: l, y: t), to: NSPoint(x: l + round, y: t), radius: round)
        head.line(to: NSPoint(x: r - round, y: t))
        head.appendArc(from: NSPoint(x: r, y: t), to: NSPoint(x: r, y: t + round), radius: round)
        head.line(to: NSPoint(x: r, y: side))
        head.line(to: NSPoint(x: center, y: tip))
        head.close()
        head.lineWidth = 1.5
        head.lineJoinStyle = .round
        Theme.pane.withAlphaComponent(a).setFill()
        head.fill()
        head.stroke()
    }

    /// Out of view: a mark at that edge says which way, and a click goes there.
    private func drawEdge(_ rect: NSRect, _ s: Side, _ a: CGFloat) {
        let box = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        Theme.pane.withAlphaComponent(a).setFill()
        edgeBackground(rect).fill()
        Theme.agent.withAlphaComponent(a).setStroke()
        box.lineWidth = Accessibility.increaseContrast ? 2 : 1
        box.stroke()
        guard let c = Theme.symbol(s == .left ? "chevron.left" : "chevron.right", 10, Theme.agent, .bold) else { return }
        let at = NSRect(x: (rect.midX - c.size.width / 2).rounded(), y: (rect.midY - c.size.height / 2).rounded(), width: c.size.width, height: c.size.height)
        c.draw(in: at, from: .zero, operation: .sourceOver, fraction: a, respectFlipped: true, hints: nil)
    }

    // MARK: the mark is the one thing here that takes a click

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let e = target, let superview else { return nil }
        return e.contains(convert(point, from: superview)) ? self : nil
    }

    override func resetCursorRects() {
        if let target { addCursorRect(target, cursor: .pointingHand) }
    }

    override func mouseDown(with e: NSEvent) { if target != nil { onClick?() } }

    override func accessibilityPerformPress() -> Bool {
        guard target != nil else { return false }
        onClick?()
        return true
    }

    override func accessibilityFrame() -> NSRect {
        guard let target, let window else { return .zero }
        return window.convertToScreen(convert(target, to: nil))
    }
}
