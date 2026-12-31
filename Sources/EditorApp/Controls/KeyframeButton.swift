import AppKit

/// A 22×22 SF Symbol diamond keyframe button with three clear states:
/// `.off` (dim outline), `.animatedElsewhere` (amber outline), `.here` (filled amber).
@MainActor
final class KeyframeButton: NSButton, Hovering {
    enum KeyframeState: Equatable {
        case off
        case animatedElsewhere
        case here
    }

    var keyframeState: KeyframeState = .off {
        didSet {
            if keyframeState != oldValue { needsDisplay = true }
            state = keyframeState == .here ? .on : .off
            updateAccessibility()
        }
    }

    var hovered = false { didSet { needsDisplay = true } }
    var onClearAll: (() -> Void)?

    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill() }

    convenience init(property: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.target = target
        self.action = action
        self.identifier = .init(property)
        self.toolTip = "Keyframe \(property) at the playhead"
        self.setAccessibilityLabel("Keyframe \(property)")
        updateAccessibility()
    }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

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

    private func updateAccessibility() {
        let text = switch keyframeState {
        case .off: "Off"
        case .animatedElsewhere: "Animated at another time"
        case .here: "Keyframe at playhead"
        }
        setAccessibilityValue(text)
    }

    override func draw(_ dirty: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        if isHighlighted {
            Theme.controlHover.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        } else if hovered && isEnabled {
            Theme.control.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }

        let symbolName = keyframeState == .here ? "diamond.fill" : "diamond"
        let tint: NSColor = switch keyframeState {
        case .off: hovered && isEnabled ? Theme.text : Theme.faint
        case .animatedElsewhere, .here: Theme.you
        }
        if let img = Theme.symbol(symbolName, 11, tint.withAlphaComponent(alpha), .semibold) {
            let r = NSRect(x: ((bounds.width - img.size.width) / 2).rounded(),
                           y: ((bounds.height - img.size.height) / 2).rounded(),
                           width: img.size.width, height: img.size.height)
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        if ControlDraw.isFocused(self) {
            ControlDraw.focusRing(in: bounds, radius: 5)
        }
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        guard keyframeState != .off, onClearAll != nil else { return nil }
        let m = NSMenu()
        let item = NSMenuItem(title: "Remove all keyframes", action: #selector(clearAll), keyEquivalent: "")
        item.target = self
        m.addItem(item)
        return m
    }

    @objc private func clearAll() { onClearAll?() }
}
