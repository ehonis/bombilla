import AppKit

/// A compact circular dial for angles (clip rotation, gradient angle). Drag
/// around the dial to turn, hold ⌥ for 0.1× precision, ⇧ to snap to 15° steps,
/// or double-click to reset to `defaultAngle`.
@MainActor
final class RotaryDial: NSControl, InspectorControl, Hovering {
    var range: ClosedRange<Double> = -180...180
    var defaultAngle: Double = 0 { didSet { needsDisplay = true } }
    var detents: [Double] = [0, -90, 90, -180, 180]
    var snapStep: Double = 15
    var onReset: (() -> Void)?

    var angle: Double = 0 {
        didSet {
            let clamped = min(range.upperBound, max(range.lowerBound, angle))
            if clamped != angle { angle = clamped; return }
            needsDisplay = true
        }
    }

    override var doubleValue: Double {
        get { angle }
        set { angle = newValue }
    }

    var hovered = false { didSet { needsDisplay = true } }
    private var tracking = false { didSet { needsDisplay = true } }
    private var dragStartAngle: Double = 0
    private var dragPrevPointerAngle: Double = 0
    private var dragAccumAngle: Double = 0
    private var dragMoved = false

    var isFinal: Bool { !tracking }
    var isDefault: Bool { abs(angle - defaultAngle) < 0.05 }

    convenience init(angle: Double = 0, range: ClosedRange<Double> = -180...180, defaultAngle: Double = 0, detents: [Double] = [0, -90, 90, -180, 180]) {
        self.init(frame: .zero)
        self.range = range
        self.defaultAngle = defaultAngle
        self.detents = detents
        self.angle = angle
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var intrinsicContentSize: NSSize { NSSize(width: 30, height: 30) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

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

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        let size = min(bounds.width, bounds.height) - 2
        let circleRect = NSRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size)
        let center = NSPoint(x: circleRect.midX, y: circleRect.midY)
        let r = size / 2
        let alpha: CGFloat = isEnabled ? 1 : 0.4

        // Well
        Theme.ground.withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: circleRect).fill()

        // Outer border
        let border = ControlDraw.isFocused(self) || tracking ? Theme.you : hovered && isEnabled ? Theme.quiet : Theme.line
        border.withAlphaComponent(alpha).setStroke()
        let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 0.75, dy: 0.75))
        ring.lineWidth = tracking || ControlDraw.isFocused(self) ? 1.5 : 1.2
        ring.stroke()

        // Subtle arc from defaultAngle to current angle (0° is up / 12 o'clock, clockwise positive)
        if abs(angle - defaultAngle) > 0.5 {
            let startDeg = CGFloat(defaultAngle - 90)
            let endDeg = CGFloat(angle - 90)
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: r - 2.5, startAngle: startDeg, endAngle: endDeg, clockwise: angle < defaultAngle)
            Theme.you.withAlphaComponent(0.75 * alpha).setStroke()
            arc.lineWidth = 2
            arc.lineCapStyle = .round
            arc.stroke()
        }

        // Neutral tick at defaultAngle
        let defRad = (defaultAngle - 90) * .pi / 180
        let tickIn = NSPoint(x: center.x + cos(defRad) * (r - 4), y: center.y + sin(defRad) * (r - 4))
        let tickOut = NSPoint(x: center.x + cos(defRad) * (r - 1.5), y: center.y + sin(defRad) * (r - 1.5))
        let tick = NSBezierPath()
        tick.move(to: tickIn)
        tick.line(to: tickOut)
        Theme.faint.withAlphaComponent(alpha).setStroke()
        tick.lineWidth = 1.2
        tick.stroke()

        // Needle
        let rad = (angle - 90) * .pi / 180
        let tip = NSPoint(x: center.x + cos(rad) * (r - 4.5), y: center.y + sin(rad) * (r - 4.5))
        let needle = NSBezierPath()
        needle.move(to: center)
        needle.line(to: tip)
        (isEnabled ? Theme.text : Theme.faint).setStroke()
        needle.lineWidth = 1.75
        needle.lineCapStyle = .round
        needle.stroke()

        // Center dot
        (tracking ? Theme.you : isEnabled ? Theme.text : Theme.faint).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4)).fill()
    }

    // MARK: mouse

    private func pointerAngle(for e: NSEvent) -> Double {
        let p = convert(e.locationInWindow, from: nil)
        let dx = Double(p.x - bounds.midX), dy = Double(p.y - bounds.midY)
        return atan2(dy, dx) * 180 / .pi + 90
    }

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2 {
            tracking = false
            angle = defaultAngle
            sendAction(action, to: target)
            onReset?()
            return
        }
        tracking = true
        dragStartAngle = angle
        dragAccumAngle = angle
        dragPrevPointerAngle = pointerAngle(for: e)
        dragMoved = false
    }

    override func mouseDragged(with e: NSEvent) {
        guard tracking else { return }
        dragMoved = true
        let cur = pointerAngle(for: e)
        var delta = cur - dragPrevPointerAngle
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        dragPrevPointerAngle = cur
        let mods = e.modifierFlags
        dragAccumAngle += mods.contains(.option) ? delta * 0.1 : delta
        var candidate = dragAccumAngle
        if range == 0...360 {
            candidate = ((candidate.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        } else {
            candidate = min(range.upperBound, max(range.lowerBound, candidate))
        }
        if mods.contains(.shift), snapStep > 0 {
            candidate = (candidate / snapStep).rounded() * snapStep
        } else if !mods.contains(.option), !mods.contains(.command) {
            if let hit = detents.first(where: { abs($0 - candidate) < 4 }) { candidate = hit }
        }
        let rounded = mods.contains(.option) ? (candidate * 10).rounded() / 10 : candidate.rounded()
        if rounded != angle {
            angle = rounded
            sendAction(action, to: target)
        }
    }

    override func mouseUp(with e: NSEvent) {
        guard tracking else { return }
        tracking = false
        if dragMoved || angle != dragStartAngle {
            sendAction(action, to: target)
        }
    }

    // MARK: keyboard

    override func keyDown(with e: NSEvent) {
        guard isEnabled else { super.keyDown(with: e); return }
        let mods = e.modifierFlags
        let step: Double = mods.contains(.shift) ? snapStep : mods.contains(.option) ? 0.1 : 1
        switch e.keyCode {
        case 123, 125: // Left / Down
            angle = min(range.upperBound, max(range.lowerBound, angle - step))
            sendAction(action, to: target)
        case 124, 126: // Right / Up
            angle = min(range.upperBound, max(range.lowerBound, angle + step))
            sendAction(action, to: target)
        default:
            super.keyDown(with: e)
        }
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? "Rotation" }
    override func accessibilityValue() -> Any? { "\(ControlDraw.format(angle, decimals: 1))°" }
}
