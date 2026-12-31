import AppKit

/// A 2D spatial pad for Position (X/Y) and Mask center. Shows an aspect-matched
/// canvas frame, center crosshair with magnetic snap, ⇧ axis lock, ⌥ fine drag,
/// and double-click reset.
@MainActor
final class XYPad: NSControl, InspectorControl, Hovering {
    var xRange: ClosedRange<Double> = -0.5...1.5
    var yRange: ClosedRange<Double> = -0.5...1.5
    var defaultPoint = CGPoint(x: 0.5, y: 0.5) { didSet { needsDisplay = true } }
    /// Canvas aspect ratio (width / height) for the inner guide rectangle.
    var aspectRatio: CGFloat = 9 / 16 { didSet { needsDisplay = true } }
    var onReset: (() -> Void)?

    var point = CGPoint(x: 0.5, y: 0.5) {
        didSet {
            let cx = min(xRange.upperBound, max(xRange.lowerBound, Double(point.x)))
            let cy = min(yRange.upperBound, max(yRange.lowerBound, Double(point.y)))
            if cx != Double(point.x) || cy != Double(point.y) {
                point = CGPoint(x: cx, y: cy)
                return
            }
            needsDisplay = true
        }
    }

    var hovered = false { didSet { needsDisplay = true } }
    private var tracking = false { didSet { needsDisplay = true } }
    private var dragStartPoint = CGPoint.zero
    private var dragStartMouse = NSPoint.zero
    private var lastMouse = NSPoint.zero
    private var dragMoved = false
    private var lockedAxis: Axis?
    private enum Axis { case x, y }

    var isFinal: Bool { !tracking }
    var isDefault: Bool { abs(point.x - defaultPoint.x) < 0.001 && abs(point.y - defaultPoint.y) < 0.001 }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var intrinsicContentSize: NSSize { NSSize(width: 72, height: 72) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }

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

    // MARK: geometry

    private var padRect: NSRect { bounds.insetBy(dx: 6, dy: 6) }

    private func screenPoint(for pt: CGPoint) -> NSPoint {
        let r = padRect
        let fx = (Double(pt.x) - xRange.lowerBound) / max(1e-6, xRange.upperBound - xRange.lowerBound)
        let fy = (Double(pt.y) - yRange.lowerBound) / max(1e-6, yRange.upperBound - yRange.lowerBound)
        return NSPoint(x: r.minX + CGFloat(fx) * r.width, y: r.minY + CGFloat(fy) * r.height)
    }

    private func valuePoint(for p: NSPoint) -> CGPoint {
        let r = padRect
        let fx = min(1, max(0, Double((p.x - r.minX) / max(1, r.width))))
        let fy = min(1, max(0, Double((p.y - r.minY) / max(1, r.height))))
        return CGPoint(
            x: xRange.lowerBound + fx * (xRange.upperBound - xRange.lowerBound),
            y: yRange.lowerBound + fy * (yRange.upperBound - yRange.lowerBound)
        )
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.45
        let box = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        Theme.ground.withAlphaComponent(alpha).setFill()
        box.fill()

        let border = ControlDraw.isFocused(self) || tracking ? Theme.you : hovered && isEnabled ? Theme.quiet : Theme.line
        border.withAlphaComponent(alpha).setStroke()
        let strokeBox = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 7.5, yRadius: 7.5)
        strokeBox.lineWidth = tracking || ControlDraw.isFocused(self) ? 1.5 : 1
        strokeBox.stroke()

        // Inner canvas silhouette (representing 0...1 in the range)
        let cTopLeft = screenPoint(for: CGPoint(x: 0, y: 0))
        let cBotRight = screenPoint(for: CGPoint(x: 1, y: 1))
        let canvasBox = NSRect(x: cTopLeft.x, y: cTopLeft.y, width: cBotRight.x - cTopLeft.x, height: cBotRight.y - cTopLeft.y).intersection(bounds.insetBy(dx: 2, dy: 2))
        if canvasBox.width > 6 && canvasBox.height > 6 {
            // Adjust canvas silhouette visually to match aspect ratio inside the 0...1 box
            let fitW = min(canvasBox.width, canvasBox.height * aspectRatio)
            let fitH = fitW / max(0.2, aspectRatio)
            let guide = NSRect(x: canvasBox.midX - fitW / 2, y: canvasBox.midY - fitH / 2, width: fitW, height: fitH)
            Theme.raised.withAlphaComponent(0.7 * alpha).setFill()
            NSBezierPath(roundedRect: guide, xRadius: 2, yRadius: 2).fill()
            Theme.line.withAlphaComponent(alpha).setStroke()
            NSBezierPath(roundedRect: guide, xRadius: 2, yRadius: 2).stroke()
        }

        // Crosshair through defaultPoint
        let mid = screenPoint(for: defaultPoint)
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: bounds.minX + 4, y: mid.y)); cross.line(to: NSPoint(x: bounds.maxX - 4, y: mid.y))
        cross.move(to: NSPoint(x: mid.x, y: bounds.minY + 4)); cross.line(to: NSPoint(x: mid.x, y: bounds.maxY - 4))
        Theme.line.withAlphaComponent(alpha).setStroke()
        cross.lineWidth = 1
        cross.stroke()

        // Line from center to puck when offset
        let puck = screenPoint(for: point)
        if hypot(puck.x - mid.x, puck.y - mid.y) > 2 {
            let tether = NSBezierPath()
            tether.move(to: mid); tether.line(to: puck)
            Theme.you.withAlphaComponent(0.55 * alpha).setStroke()
            tether.lineWidth = 1
            tether.stroke()
        }

        // Puck
        let d: CGFloat = tracking || (hovered && isEnabled) ? 10 : 8
        let puckRect = NSRect(x: puck.x - d / 2, y: puck.y - d / 2, width: d, height: d)
        NSColor.black.withAlphaComponent(0.45).setFill()
        NSBezierPath(ovalIn: puckRect.insetBy(dx: -1.5, dy: -1.5)).fill()
        (isEnabled ? (isDefault ? Theme.text : Theme.you) : Theme.faint).setFill()
        NSBezierPath(ovalIn: puckRect).fill()
        Theme.ground.setStroke()
        let inner = NSBezierPath(ovalIn: puckRect.insetBy(dx: 0.5, dy: 0.5))
        inner.lineWidth = 1
        inner.stroke()
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2 {
            tracking = false
            point = defaultPoint
            sendAction(action, to: target)
            onReset?()
            return
        }
        tracking = true
        dragStartPoint = point
        dragStartMouse = convert(e.locationInWindow, from: nil)
        lastMouse = dragStartMouse
        lockedAxis = nil
        dragMoved = false
        updateFromEvent(e)
        dragMoved = point != dragStartPoint
    }

    override func mouseDragged(with e: NSEvent) {
        guard tracking else { return }
        dragMoved = true
        updateFromEvent(e)
    }

    override func mouseUp(with e: NSEvent) {
        guard tracking else { return }
        if dragMoved { updateFromEvent(e) }
        tracking = false
        lockedAxis = nil
        if dragMoved || point != dragStartPoint {
            sendAction(action, to: target)
        }
    }

    private func updateFromEvent(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let mods = e.modifierFlags
        var next: CGPoint
        if mods.contains(.option) {
            let r = padRect
            let dx = Double((p.x - lastMouse.x) / max(1, r.width)) * (xRange.upperBound - xRange.lowerBound) * 0.1
            let dy = Double((p.y - lastMouse.y) / max(1, r.height)) * (yRange.upperBound - yRange.lowerBound) * 0.1
            next = CGPoint(x: Double(point.x) + dx, y: Double(point.y) + dy)
        } else {
            next = valuePoint(for: p)
        }
        lastMouse = p

        if mods.contains(.shift) {
            if lockedAxis == nil {
                let ddx = abs(p.x - dragStartMouse.x), ddy = abs(p.y - dragStartMouse.y)
                if max(ddx, ddy) > 3 { lockedAxis = ddx >= ddy ? .x : .y }
            }
            if lockedAxis == .x { next.y = dragStartPoint.y }
            if lockedAxis == .y { next.x = dragStartPoint.x }
        } else {
            lockedAxis = nil
        }

        if !mods.contains(.command), !mods.contains(.option) {
            let defScreen = screenPoint(for: defaultPoint)
            let curScreen = screenPoint(for: next)
            if abs(curScreen.x - defScreen.x) < 5 { next.x = defaultPoint.x }
            if abs(curScreen.y - defScreen.y) < 5 { next.y = defaultPoint.y }
        }

        next.x = CGFloat((Double(next.x) * 1000).rounded() / 1000)
        next.y = CGFloat((Double(next.y) * 1000).rounded() / 1000)
        if next != point {
            point = next
            sendAction(action, to: target)
        }
    }

    // MARK: keyboard

    override func keyDown(with e: NSEvent) {
        guard isEnabled else { super.keyDown(with: e); return }
        let mods = e.modifierFlags
        let step: CGFloat = mods.contains(.shift) ? 0.05 : mods.contains(.option) ? 0.002 : 0.01
        switch e.keyCode {
        case 123: point.x -= step; sendAction(action, to: target)
        case 124: point.x += step; sendAction(action, to: target)
        case 126: point.y -= step; sendAction(action, to: target)
        case 125: point.y += step; sendAction(action, to: target)
        default: super.keyDown(with: e)
        }
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? "Position" }
    override func accessibilityValue() -> Any? {
        "X \(Int((point.x * 100).rounded()))%, Y \(Int((point.y * 100).rounded()))%"
    }
}
