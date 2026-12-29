import AppKit

/// A slider that says when its value is final. While the mouse drags it its
/// action runs with `isFinal` false (to show the value); when the drag or
/// click ends the action runs once more with `isFinal` true, so the change
/// is applied once and is one undo step. A change that does not come from a
/// drag (keys, accessibility, scripts) is final at once. NSSlider's own last
/// action comes with the last drag event, not with the release, so the
/// release cannot be read from the current event.
///
/// Its bar fills from the neutral value (`origin`: 0 when the range holds
/// 0, else its minimum, or 1 for a speed or scale), not from the left end,
/// so a glance says what was set and which way.
final class CommitSlider: NSSlider {
    private var tracking = false

    var isFinal: Bool { !tracking }

    /// The value the bar fills from; nil uses 0 when the range holds it,
    /// else the minimum.
    var origin: Double? { didSet { needsDisplay = true } }

    var neutral: Double {
        if let origin { return origin }
        return minValue < 0 && maxValue > 0 ? 0 : minValue
    }

    private var hovered = false { didSet { needsDisplay = true } }
    /// Under the mouse or held: the knob answers.
    var lively: Bool { hovered || tracking }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 22) }
    override var alignmentRectInsets: NSEdgeInsets { .init() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    override class var cellClass: AnyClass? {
        get { FromZeroSliderCell.self }
        set {}
    }

    // The drag is followed through plain mouse events instead of NSSlider's
    // own tracking loop: that loop holds the run loop in tracking mode, and
    // there the player does not draw a new frame, so the picture would only
    // change on release. A click on the bar puts the knob there; a double
    // click puts it back to the neutral value.
    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2 {
            tracking = false
            doubleValue = neutral
            sendAction(action, to: target)
            return
        }
        tracking = true
        grab = knobGrab(e)
        follow(e)
    }

    override func mouseDragged(with e: NSEvent) {
        guard tracking else { return }
        follow(e)
    }

    override func mouseUp(with e: NSEvent) {
        guard tracking else { return }
        let before = doubleValue
        set(from: e)
        tracking = false
        needsDisplay = true
        sendAction(action, to: target)
    }

    /// Where on the knob it was taken, so taking it does not make it jump.
    private var grab: CGFloat = 0

    private func knobGrab(_ e: NSEvent) -> CGFloat {
        guard let cell = cell as? NSSliderCell else { return 0 }
        let p = convert(e.locationInWindow, from: nil)
        let knob = cell.knobRect(flipped: isFlipped)
        return knob.insetBy(dx: -2, dy: -4).contains(p) ? p.x - knob.midX : 0
    }

    private func set(from e: NSEvent) {
        guard let cell = cell as? NSSliderCell, maxValue > minValue else { return }
        let p = convert(e.locationInWindow, from: nil)
        let knob = cell.knobRect(flipped: isFlipped)
        let track = cell.barRect(flipped: isFlipped)
        let inset = knob.width / 2
        let f = (p.x - grab - track.minX - inset) / max(1, track.width - 2 * inset)
        doubleValue = minValue + Double(min(1, max(0, f))) * (maxValue - minValue)
    }

    private func follow(_ e: NSEvent) {
        let before = doubleValue
        set(from: e)
        if doubleValue != before || !isFinal {
            needsDisplay = true
            sendAction(action, to: target)
        }
    }

    /// Steps through `values` as a drag would (the self-test), then lets go.
    func simulateDrag(_ values: [Double]) async {
        tracking = true
        for v in values {
            doubleValue = v
            sendAction(action, to: target)
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        tracking = false
        sendAction(action, to: target)
    }

    /// True when `sender` is not a slider in the middle of a drag.
    static func isFinal(_ sender: Any?) -> Bool {
        (sender as? CommitSlider)?.isFinal ?? true
    }
}

/// Draws a CommitSlider: a dim track, a mark at the neutral value, the part
/// between it and the knob in amber, and a small round knob.
final class FromZeroSliderCell: NSSliderCell {
    private static let knob: CGFloat = 14

    override func barRect(flipped: Bool) -> NSRect {
        guard let v = controlView else { return super.barRect(flipped: flipped) }
        return NSRect(x: 0, y: v.bounds.midY - 2, width: v.bounds.width, height: 4)
    }

    override func knobRect(flipped: Bool) -> NSRect {
        guard let v = controlView, maxValue > minValue else { return super.knobRect(flipped: flipped) }
        let f = (min(max(doubleValue, minValue), maxValue) - minValue) / (maxValue - minValue)
        return NSRect(x: CGFloat(f) * (v.bounds.width - Self.knob), y: v.bounds.midY - Self.knob / 2, width: Self.knob, height: Self.knob)
    }

    override func drawKnob(_ r: NSRect) {
        let v = controlView as? CommitSlider, on = v?.isEnabled ?? true, d: CGFloat = v?.lively == true && on ? 14 : 12
        NSColor.black.withAlphaComponent(0.35).setFill()
        NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2 - 1.5, y: r.midY - d / 2 - 1.5, width: d + 3, height: d + 3)).fill()
        (on ? Theme.text : Theme.faint).setFill()
        NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)).fill()
    }

    // The bar and the knob, and nothing of the system's around them.
    override func draw(withFrame f: NSRect, in v: NSView) {
        drawBar(inside: barRect(flipped: v.isFlipped), flipped: v.isFlipped)
        drawKnob(knobRect(flipped: v.isFlipped))
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let bar = NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
        Theme.controlHover.withAlphaComponent((controlView as? NSSlider)?.isEnabled == false ? 0.5 : 1).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        guard maxValue > minValue else { return }
        let neutral = (controlView as? CommitSlider)?.neutral ?? minValue
        // Where a value sits along the bar: the knob's center travels between
        // half a knob in from each end.
        let knob = knobRect(flipped: flipped)
        let inset = knob.width / 2
        func x(_ v: Double) -> CGFloat {
            let f = (min(max(v, minValue), maxValue) - minValue) / (maxValue - minValue)
            return rect.minX + inset + CGFloat(f) * (rect.width - 2 * inset)
        }
        let x0 = x(neutral), x1 = knob.midX
        if neutral > minValue {
            // A mark at the neutral value, so zero is visible when nothing is set.
            Theme.faint.setFill()
            NSBezierPath(roundedRect: NSRect(x: x0 - 1, y: rect.midY - 5, width: 2, height: 10), xRadius: 1, yRadius: 1).fill()
        }
        guard abs(x1 - x0) > 0.5 else { return }
        Theme.you.setFill()
        NSBezierPath(roundedRect: NSRect(x: min(x0, x1), y: bar.minY, width: abs(x1 - x0), height: bar.height), xRadius: 2, yRadius: 2).fill()
    }
}
