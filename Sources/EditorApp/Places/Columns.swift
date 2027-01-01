import AppKit

/// Three panes side by side: something at the left, the picture, something at
/// the right. The picture gets the room its shape can use, the sides what is
/// left, and a drag on the gap between them settles it by hand.
@MainActor
final class Columns: NSView {
    struct Plan: Equatable { var left: CGFloat, right: CGFloat }

    let left: NSView, middle: NSView, right: NSView
    private let grips = [Grip(), Grip()]
    /// Shape of the film: width over height.
    var shape: CGFloat = 16 / 9 { didSet { if shape != oldValue { needsLayout = true } } }
    var showsLeft = true { didSet { needsLayout = true } }
    var showsRight = true { didSet { needsLayout = true } }
    /// In a small window the right side lies over the picture and takes nothing from it.
    var drawer = false { didSet { needsLayout = true } }
    /// Widths set by hand.
    var asked: (left: CGFloat?, right: CGFloat?) { didSet { needsLayout = true } }
    var onDrag: (() -> Void)?

    static let leftSize: CGFloat = 280, rightSize: CGFloat = 340, most: CGFloat = 420

    init(_ left: NSView, _ middle: NSView, _ right: NSView) {
        (self.left, self.middle, self.right) = (left, middle, right)
        super.init(frame: .zero)
        for v in [middle, left, right] { addSubview(v) }
        for (i, g) in grips.enumerated() {
            addSubview(g)
            g.onDrag = { [weak self] dx in self?.drag(i, dx) }
            g.onReset = { [weak self] in
                guard let self else { return }
                if i == 0 { asked.left = nil } else { asked.right = nil }
                onDrag?()
            }
        }
        right.shadow = NSShadow()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// How wide the sides are. A pure sum, so it can be checked without a window.
    static func plan(_ size: CGSize, shape: CGFloat, left: Bool, right: Bool, asked: (left: CGFloat?, right: CGFloat?) = (nil, nil)) -> Plan {
        var l = left ? asked.left.map { min(480, max(240, $0)) } ?? leftSize : 0
        var r = right ? asked.right.map { min(480, max(320, $0)) } ?? rightSize : 0
        let gaps = (left ? Theme.gap : 0) + (right ? Theme.gap : 0)
        if shape < 1 {
            // A tall picture needs little width: its own and some air. The sides take the rest.
            let picture = max(440, (size.height - Stage.transport - 12) * shape + 192)
            let spare = size.width - gaps - picture - l - r
            let grow = [left && asked.left == nil ? most - l : 0, right && asked.right == nil ? most - r : 0], all = grow[0] + grow[1]
            if spare > 0, all > 0 {
                let part = min(1, spare / all)
                l += grow[0] * part
                r += grow[1] * part
            }
        }
        // Too little room: the left side gives first.
        var over = l + r + gaps + Stage.least - size.width
        if over > 0, left { let d = min(over, l - 240); l -= d; over -= d }
        if over > 0, right { r -= min(over, r - 320) }
        return Plan(left: l.rounded(), right: r.rounded())
    }

    override func layout() {
        super.layout()
        let p = Self.plan(bounds.size, shape: shape, left: showsLeft, right: showsRight && !drawer, asked: asked)
        let h = bounds.height, w = bounds.width, over = min(w - 40, asked.right ?? Self.rightSize)
        left.isHidden = !showsLeft
        right.isHidden = !showsRight
        left.frame = NSRect(x: 0, y: 0, width: showsLeft ? p.left : Self.leftSize, height: h)
        let x = showsLeft ? p.left + Theme.gap : 0, end = showsRight && !drawer ? w - p.right - Theme.gap : w
        middle.frame = NSRect(x: x, y: 0, width: max(0, end - x), height: h)
        right.frame = drawer ? NSRect(x: w - over, y: 0, width: over, height: h) : NSRect(x: w - max(p.right, 1), y: 0, width: max(p.right, 1), height: h)
        right.shadow?.shadowColor = drawer ? .black.withAlphaComponent(0.6) : .clear
        right.shadow?.shadowBlurRadius = drawer ? 24 : 0
        grips[0].isHidden = !showsLeft
        grips[1].isHidden = !showsRight || drawer
        grips[0].frame = NSRect(x: x - Theme.gap / 2 - 4, y: 0, width: 8, height: h)
        grips[1].frame = NSRect(x: end + Theme.gap / 2 - 4, y: 0, width: 8, height: h)
    }

    private func drag(_ i: Int, _ dx: CGFloat) {
        if i == 0 { asked.left = min(480, max(240, left.frame.width + dx)) } else { asked.right = min(480, max(320, right.frame.width - dx)) }
        layoutSubtreeIfNeeded()
        onDrag?()
    }

    /// The gap between two panes, a little wider than it looks.
    private final class Grip: NSView {
        var onDrag: ((CGFloat) -> Void)?, onReset: (() -> Void)?
        private var last: CGFloat = 0
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDown(with e: NSEvent) { last = e.locationInWindow.x; if e.clickCount == 2 { onReset?() } }
        override func mouseDragged(with e: NSEvent) {
            onDrag?(e.locationInWindow.x - last)
            last = e.locationInWindow.x
        }
    }
}
