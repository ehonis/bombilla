import AppKit

/// Evolves `SoftTabs` into a rich segmented control supporting text, SF Symbols,
/// colored swatches, dirty indicator dots, nullable selection (for custom speed),
/// hover & pressed states, keyboard arrows, and VoiceOver.
@MainActor
final class SegmentedChoice: NSControl {
    struct Segment {
        var title: String?
        var symbol: String?
        var swatch: NSColor?
        var hasIndicatorDot: Bool = false
        var toolTip: String?
        var accessibilityLabel: String?

        init(_ title: String, symbol: String? = nil, swatch: NSColor? = nil, hasIndicatorDot: Bool = false, toolTip: String? = nil) {
            self.title = title
            self.symbol = symbol
            self.swatch = swatch
            self.hasIndicatorDot = hasIndicatorDot
            self.toolTip = toolTip
            self.accessibilityLabel = title
        }

        init(symbol: String, accessibilityLabel: String, toolTip: String? = nil, hasIndicatorDot: Bool = false) {
            self.title = nil
            self.symbol = symbol
            self.swatch = nil
            self.hasIndicatorDot = hasIndicatorDot
            self.toolTip = toolTip ?? accessibilityLabel
            self.accessibilityLabel = accessibilityLabel
        }
    }

    var segments: [Segment] = [] {
        didSet {
            if let s = selectedIndex, !segments.indices.contains(s) { selectedIndex = nil }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// Nullable so controls like `SteppedSpeedControl` can show a custom value with no preset selected.
    var selectedIndex: Int? {
        didSet {
            if selectedIndex != oldValue { needsDisplay = true }
        }
    }

    /// Convenience mirroring `NSSegmentedControl` for compact callers.
    var selectedSegment: Int {
        get { selectedIndex ?? -1 }
        set { selectedIndex = segments.indices.contains(newValue) ? newValue : nil }
    }

    var onSelect: ((Int) -> Void)?

    private var hoveredIndex: Int? { didSet { if hoveredIndex != oldValue { needsDisplay = true } } }
    private var pressedIndex: Int? { didSet { if pressedIndex != oldValue { needsDisplay = true } } }
    private var segmentHeight: CGFloat = 26

    convenience init(segments: [Segment], selected: Int? = 0, height: CGFloat = 26) {
        self.init(frame: .zero)
        self.segments = segments
        self.selectedIndex = selected
        self.segmentHeight = height
    }

    convenience init(labels: [String], selected: Int? = 0, height: CGFloat = 26) {
        self.init(segments: labels.map { Segment($0) }, selected: selected, height: height)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius + 1, yRadius: Theme.controlRadius + 1).fill() }

    func setIndicatorDot(_ on: Bool, at index: Int) {
        guard segments.indices.contains(index), segments[index].hasIndicatorDot != on else { return }
        segments[index].hasIndicatorDot = on
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    private func attributed(_ seg: Segment, selected: Bool, hovered: Bool) -> NSAttributedString {
        let color: NSColor = !isEnabled ? Theme.faint : selected ? Theme.text : hovered ? Theme.text.withAlphaComponent(0.9) : Theme.quiet
        return NSAttributedString(string: seg.title ?? "", attributes: [.font: Theme.font(12, selected ? .semibold : .medium), .foregroundColor: color])
    }

    private func neededWidth(_ seg: Segment) -> CGFloat {
        var w: CGFloat = 14
        if seg.swatch != nil { w += 7 + (seg.title != nil ? 5 : 0) }
        if let sym = seg.symbol, let img = Theme.symbol(sym, 12, .medium) { w += img.size.width + (seg.title != nil ? 5 : 0) }
        if let title = seg.title, !title.isEmpty { w += ceil(attributed(seg, selected: true, hovered: false).size().width) }
        if seg.hasIndicatorDot { w += 5 }
        return max(26, w)
    }

    override var intrinsicContentSize: NSSize {
        let total = segments.reduce(CGFloat(4)) { $0 + neededWidth($1) }
        return NSSize(width: total, height: segmentHeight)
    }

    private var rects: [NSRect] {
        guard !segments.isEmpty else { return [] }
        let needs = segments.map { neededWidth($0) }
        let sum = needs.reduce(0, +)
        let innerW = max(0, bounds.width - 4)
        var x: CGFloat = 2
        if sum <= innerW {
            let extra = (innerW - sum) / CGFloat(segments.count)
            return needs.map { w in
                defer { x += w + extra }
                return NSRect(x: x, y: 2, width: w + extra, height: bounds.height - 4)
            }
        } else {
            let scale = innerW / max(1, sum)
            return needs.map { w in
                let sw = w * scale
                defer { x += sw }
                return NSRect(x: x, y: 2, width: sw, height: bounds.height - 4)
            }
        }
    }

    override func draw(_ dirty: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.45
        Theme.ground.withAlphaComponent(0.75 * alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius + 1, yRadius: Theme.controlRadius + 1).fill()

        for (i, r) in rects.enumerated() {
            let seg = segments[i]
            let isSel = i == selectedIndex
            let isHov = i == hoveredIndex && isEnabled
            let isPre = i == pressedIndex && isEnabled

            if isSel {
                (isPre ? Theme.raised : isEnabled ? Theme.controlHover : Theme.control).setFill()
                NSBezierPath(roundedRect: r, xRadius: Theme.controlRadius - 1, yRadius: Theme.controlRadius - 1).fill()
            } else if isPre || isHov {
                Theme.control.withAlphaComponent(isPre ? 0.9 : 0.55).setFill()
                NSBezierPath(roundedRect: r, xRadius: Theme.controlRadius - 1, yRadius: Theme.controlRadius - 1).fill()
            }

            let text = attributed(seg, selected: isSel, hovered: isHov)
            let textSize = seg.title?.isEmpty == false ? text.size() : .zero
            let icon = seg.symbol.flatMap { Theme.symbol($0, 12, !isEnabled ? Theme.faint : isSel ? Theme.text : isHov ? Theme.text : Theme.quiet, .medium) }
            let swatchW: CGFloat = seg.swatch != nil ? 7 : 0
            let iconW: CGFloat = icon?.size.width ?? 0
            let hasTitle = textSize.width > 0
            let gap1: CGFloat = swatchW > 0 && (iconW > 0 || hasTitle) ? 5 : 0
            let gap2: CGFloat = iconW > 0 && hasTitle ? 5 : 0
            let contentW = swatchW + gap1 + iconW + gap2 + min(ceil(textSize.width), max(0, r.width - swatchW - gap1 - iconW - gap2 - 6))
            var x = (r.minX + (r.width - contentW) / 2).rounded()

            if let sw = seg.swatch {
                sw.withAlphaComponent(alpha).setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: (r.midY - 3.5).rounded(), width: 7, height: 7)).fill()
                x += swatchW + gap1
            }
            if let icon {
                icon.draw(in: NSRect(x: x, y: (r.midY - icon.size.height / 2).rounded(), width: icon.size.width, height: icon.size.height),
                          from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
                x += iconW + gap2
            }
            if hasTitle {
                let avail = max(0, r.maxX - x - 3)
                text.draw(with: NSRect(x: x, y: (r.midY - textSize.height / 2).rounded(), width: avail, height: textSize.height),
                          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            if seg.hasIndicatorDot {
                Theme.you.withAlphaComponent(alpha).setFill()
                NSBezierPath(ovalIn: NSRect(x: r.midX - 2, y: r.maxY - 4.5, width: 4, height: 4)).fill()
            }
        }

        if ControlDraw.isFocused(self) {
            ControlDraw.focusRing(in: bounds, radius: Theme.controlRadius + 1)
        }
    }

    // MARK: mouse & keyboard

    private func index(at p: NSPoint) -> Int? {
        rects.firstIndex { $0.contains(p) }
    }

    override func mouseMoved(with e: NSEvent) {
        let i = index(at: convert(e.locationInWindow, from: nil))
        hoveredIndex = i
        toolTip = i.flatMap { segments[$0].toolTip }
    }

    override func mouseExited(with e: NSEvent) { hoveredIndex = nil }

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        pressedIndex = index(at: convert(e.locationInWindow, from: nil))
    }

    override func mouseDragged(with e: NSEvent) {
        guard pressedIndex != nil else { return }
        let i = index(at: convert(e.locationInWindow, from: nil))
        hoveredIndex = i
    }

    override func mouseUp(with e: NSEvent) {
        guard let start = pressedIndex else { return }
        pressedIndex = nil
        let end = index(at: convert(e.locationInWindow, from: nil))
        guard end == start, isEnabled else { return }
        select(start)
    }

    private func select(_ index: Int) {
        guard segments.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        onSelect?(index)
        sendAction(action, to: target)
    }

    override func keyDown(with e: NSEvent) {
        guard isEnabled, !segments.isEmpty else { super.keyDown(with: e); return }
        switch e.keyCode {
        case 123: // Left
            let next = max(0, (selectedIndex ?? 1) - 1)
            select(next)
        case 124: // Right
            let next = min(segments.count - 1, (selectedIndex ?? -1) + 1)
            select(next)
        default:
            super.keyDown(with: e)
        }
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
    override func accessibilityValue() -> Any? {
        selectedIndex.flatMap { segments.indices.contains($0) ? (segments[$0].accessibilityLabel ?? segments[$0].title) : nil } ?? "None"
    }
}
