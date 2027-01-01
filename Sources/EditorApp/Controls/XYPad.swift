import AppKit

/// A place on the canvas, for a clip or a mask. The inner frame is the canvas:
/// what is drawn and how far a drag goes use one mapping. A drag from anywhere
/// takes the dot along by as much, so a click never moves the clip; ⇧ keeps one
/// axis, ⌥ is fine, a double-click resets.
@MainActor
final class XYPad: NSControl, InspectorControl, Hovering, TakesKeys {
    var xRange: ClosedRange<Double> = -0.5...1.5
    var yRange: ClosedRange<Double> = -0.5...1.5
    var defaultPoint = CGPoint(x: 0.5, y: 0.5) { didSet { needsDisplay = true } }
    /// Canvas aspect ratio (width / height) for the inner guide rectangle.
    var aspectRatio: CGFloat = 9 / 16 { didSet { needsDisplay = true } }
    var onReset: (() -> Void)?

    /// The place as stored, also when it lies outside what the pad shows.
    var point = CGPoint(x: 0.5, y: 0.5) { didSet { isMixed = false; needsDisplay = true } }
    /// The clips it is about are in different places.
    var isMixed = false { didSet { if isMixed != oldValue { needsDisplay = true } } }

    var hovered = false { didSet { needsDisplay = true } }
    private var tracking = false { didSet { needsDisplay = true } }
    private var dragStartPoint = CGPoint.zero
    private var dragStartMouse = NSPoint.zero
    private var lastMouse = NSPoint.zero
    private var anchor = CGPoint.zero
    private var modifiers: NSEvent.ModifierFlags = []
    private var usedFine = false
    private var absolute = false
    private var dragged = false
    private var lockedAxis: Axis?
    /// The drag set out from clips in different places: it goes where the pointer is.
    private var fromMixed = false
    /// The axes the edit is about. The other one keeps what each clip has.
    private(set) var moves = (x: true, y: true)
    private enum Axis { case x, y }
    private static let snap: CGFloat = 0.9

    var isFinal: Bool { !tracking }
    var isDefault: Bool { abs(point.x - defaultPoint.x) < 0.001 && abs(point.y - defaultPoint.y) < 0.001 }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var intrinsicContentSize: NSSize { NSSize(width: 72, height: 72) }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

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

    /// Points for the whole width and height of the canvas, the same scale both ways.
    private var canvas: NSRect {
        let r = bounds.insetBy(dx: 6, dy: 6)
        let spanX = CGFloat(xRange.upperBound - xRange.lowerBound), spanY = CGFloat(yRange.upperBound - yRange.lowerBound)
        let aspect = max(0.1, aspectRatio)
        let h = min(r.height / max(0.01, spanY), r.width / max(0.01, spanX * aspect)), w = h * aspect
        let midX = CGFloat(xRange.lowerBound + xRange.upperBound) / 2, midY = CGFloat(yRange.lowerBound + yRange.upperBound) / 2
        return NSRect(x: r.midX - midX * w, y: r.midY - midY * h, width: w, height: h)
    }

    /// Where a place is drawn; one outside the pad sits at its edge.
    private func screenPoint(for pt: CGPoint) -> NSPoint {
        let c = canvas, r = bounds.insetBy(dx: 6, dy: 6)
        return NSPoint(x: min(r.maxX, max(r.minX, c.minX + pt.x * c.width)), y: min(r.maxY, max(r.minY, c.minY + pt.y * c.height)))
    }

    private func valuePoint(for p: NSPoint) -> CGPoint {
        let c = canvas
        return CGPoint(x: min(xRange.upperBound, max(xRange.lowerBound, Double((p.x - c.minX) / max(1, c.width)))),
                       y: min(yRange.upperBound, max(yRange.lowerBound, Double((p.y - c.minY) / max(1, c.height)))))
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

        let guide = NSBezierPath(roundedRect: canvas, xRadius: 2, yRadius: 2)
        Theme.raised.withAlphaComponent(0.7 * alpha).setFill()
        guide.fill()
        Theme.line.withAlphaComponent(alpha).setStroke()
        guide.stroke()

        // Crosshair through defaultPoint
        let mid = screenPoint(for: defaultPoint)
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: bounds.minX + 4, y: mid.y)); cross.line(to: NSPoint(x: bounds.maxX - 4, y: mid.y))
        cross.move(to: NSPoint(x: mid.x, y: bounds.minY + 4)); cross.line(to: NSPoint(x: mid.x, y: bounds.maxY - 4))
        Theme.line.withAlphaComponent(alpha).setStroke()
        cross.lineWidth = 1
        cross.stroke()

        guard !isMixed else { return }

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

    private func settle() {
        tracking = false
        lockedAxis = nil
        sendAction(action, to: target)
    }

    func letGo() {
        guard tracking else { return }
        tracking = false
        lockedAxis = nil
        point = dragStartPoint
    }

    func showAgain() { if tracking, dragged { sendAction(action, to: target) } }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { leave() } }
    override func viewDidHide() { super.viewDidHide(); leave() }

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2 {
            point = defaultPoint
            moves = (true, true)
            settle()
            onReset?()
            return
        }
        tracking = true
        fromMixed = isMixed
        dragStartPoint = point
        dragStartMouse = convert(e.locationInWindow, from: nil)
        anchor = point
        modifiers = e.modifierFlags.intersection([.option, .shift])
        usedFine = false
        absolute = fromMixed && !modifiers.contains(.option)
        lastMouse = dragStartMouse
        lockedAxis = nil
        dragged = false
    }

    override func mouseDragged(with e: NSEvent) {
        guard tracking else { return }
        dragged = true
        updateFromEvent(e)
    }

    override func mouseUp(with e: NSEvent) {
        guard tracking else { return }
        guard dragged || convert(e.locationInWindow, from: nil) != dragStartMouse else { tracking = false; return }
        if !dragged { updateFromEvent(e) }
        settle()
    }

    private func updateFromEvent(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let mods = e.modifierFlags
        let keys = mods.intersection([.option, .shift])
        if usedFine, modifiers.contains(.option), !keys.contains(.option),
           hypot(p.x - lastMouse.x, p.y - lastMouse.y) <= 3 { return }
        if keys != modifiers {
            anchor = point
            dragStartMouse = lastMouse
            modifiers = keys
            lockedAxis = nil
            absolute = false
        }
        guard p != lastMouse else { return }
        if keys.contains(.option) { usedFine = true }
        let c = canvas, factor: CGFloat = mods.contains(.option) ? 0.1 : 1
        func moved(_ v: CGFloat, _ by: CGFloat, _ r: ClosedRange<Double>) -> CGFloat {
            min(max(r.upperBound, v), max(min(r.lowerBound, v), v + by * factor))
        }
        var next = absolute ? valuePoint(for: p)
            : CGPoint(x: moved(anchor.x, (p.x - dragStartMouse.x) / max(1, c.width), xRange),
                      y: moved(anchor.y, (p.y - dragStartMouse.y) / max(1, c.height), yRange))
        lastMouse = p

        if mods.contains(.shift) {
            if lockedAxis == nil {
                let ddx = abs(p.x - dragStartMouse.x), ddy = abs(p.y - dragStartMouse.y)
                if max(ddx, ddy) > 3 { lockedAxis = ddx >= ddy ? .x : .y }
            }
            if lockedAxis == .x { next.y = anchor.y }
            if lockedAxis == .y { next.x = anchor.x }
        } else {
            lockedAxis = nil
        }

        if !usedFine, !mods.contains(.command) {
            if next.x != anchor.x, abs(next.x - defaultPoint.x) * canvas.width < Self.snap { next.x = defaultPoint.x }
            if next.y != anchor.y, abs(next.y - defaultPoint.y) * canvas.height < Self.snap { next.y = defaultPoint.y }
        }

        if next.x != dragStartPoint.x { next.x = CGFloat((Double(next.x) * 1000).rounded() / 1000) }
        if next.y != dragStartPoint.y { next.y = CGFloat((Double(next.y) * 1000).rounded() / 1000) }
        let x = fromMixed || next.x != dragStartPoint.x, y = fromMixed || next.y != dragStartPoint.y
        moves = x || y ? (x, y) : (true, true)
        if next != point {
            point = next
            sendAction(action, to: target)
        }
    }

    // MARK: keyboard

    func takes(_ key: String) -> Bool {
        isEnabled && ControlKeys.isArrow(key)
    }

    override func keyDown(with e: NSEvent) {
        guard isEnabled else { super.keyDown(with: e); return }
        let mods = e.modifierFlags
        let step: CGFloat = mods.contains(.shift) ? 0.05 : mods.contains(.option) ? 0.002 : 0.01
        switch e.keyCode {
        case 123: nudge(-step, 0)
        case 124: nudge(step, 0)
        case 126: nudge(0, -step)
        case 125: nudge(0, step)
        default: super.keyDown(with: e)
        }
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        func moved(_ v: CGFloat, _ by: CGFloat, _ r: ClosedRange<Double>) -> CGFloat {
            CGFloat(ScrubNumberField.clean(min(max(r.upperBound, Double(v)), max(min(r.lowerBound, Double(v)), Double(v + by)))))
        }
        moves = isMixed ? (true, true) : (dx != 0, dy != 0)
        point = CGPoint(x: moved(point.x, dx, xRange), y: moved(point.y, dy, yRange))
        settle()
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? "Position" }
    override func accessibilityValue() -> Any? {
        isMixed ? "Different values" : "X \(Int((point.x * 100).rounded()))%, Y \(Int((point.y * 100).rounded()))%"
    }
    /// Left and right; up and down are the Y field's.
    override func accessibilityPerformIncrement() -> Bool { guard isEnabled else { return false }; nudge(0.01, 0); return true }
    override func accessibilityPerformDecrement() -> Bool { guard isEnabled else { return false }; nudge(-0.01, 0); return true }
}
