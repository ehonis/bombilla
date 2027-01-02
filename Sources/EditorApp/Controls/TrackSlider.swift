import AppKit
import EditorCore

/// The slider of the inspector: tracks that show what a value does (color
/// ramps, a checkerboard, an audio fader, doublings around 1×), soft snaps,
/// ⌥ for a fine drag, ⇧ for whole steps, arrows, and one change per drag.
@MainActor
final class TrackSlider: NSSlider, InspectorControl, TakesKeys {
    enum TrackStyle: Equatable {
        /// Bipolar fill from `neutral` in amber, with a neutral tick mark.
        case neutral
        /// Fill from `minValue` to current value in amber.
        case unipolar
        /// Full-track color gradient (temperature, tint, hue, saturation, luminance).
        case gradient([NSColor])
        /// Transparency checkerboard blending into `to` (opacity).
        case checkerboard(to: NSColor)
        /// Audio fader with 0 dB tick and green→amber headroom cue.
        case taper(VolumeFader)
        /// Logarithmic mapping around `center` (e.g. speed 0.1…4× or scale 0.1…4×).
        case log2(center: Double)
    }

    var style: TrackStyle = .neutral { didSet { needsDisplay = true } }
    /// The value the bar fills from (and resets to on double-click).
    var origin: Double? { didSet { needsDisplay = true } }
    var defaultValue: Double {
        get { neutral }
        set { origin = newValue }
    }
    /// Values a drag settles on when it comes very close. Any wider and the
    /// values beside them could not be reached.
    var detents: [Double] = [] { didSet { needsDisplay = true } }
    /// Off: it still snaps to them, without a mark for each.
    var showsDetents = true { didSet { needsDisplay = true } }
    private static let snap: CGFloat = 1.25
    var fineStep: Double = 1
    var coarseStep: Double = 10
    /// Optional formatter for VoiceOver value readouts.
    var valueFormatter: ((Double) -> String)?
    var onReset: (() -> Void)?

    /// It changes how something is looked at, not the film: nothing on it is amber.
    var isView = false { didSet { needsDisplay = true } }

    /// The clips it is about have different values.
    var isMixed = false { didSet { if isMixed != oldValue { needsDisplay = true } } }

    private var tracking = false
    private var arrow: UInt16?
    private var dragStartValue: Double = 0
    private var dragMoved = false
    /// A click beside the knob waits to be set until it cannot be the first
    /// half of a double-click, so a reset is one undo step.
    private var clickWaits: Timer?
    private var grab: CGFloat?
    private var lastDragX: CGFloat = 0
    private var anchorX: CGFloat = 0
    private var anchorFraction: Double = 0
    private var modifiers: NSEvent.ModifierFlags = []
    private var usedFine = false
    private(set) var fineDrag = false
    private var hovered = false { didSet { needsDisplay = true } }

    var isFinal: Bool { !tracking }
    /// False when nobody said what its default is (a control of a layer's own
    /// code): then nothing counts as changed and a double-click resets nothing.
    var hasDefault = true
    var isDefault: Bool { !hasDefault || abs(doubleValue - neutral) <= max((maxValue - minValue) * 1e-4, 1e-6) }
    var lively: Bool { hovered || tracking }

    var neutral: Double {
        if let origin { return origin }
        if case .log2(let center) = style { return center }
        if case .taper(let fader) = style { return fader.position(of: 0) }
        return minValue < 0 && maxValue > 0 ? 0 : minValue
    }

    /// The value as stored, also when it lies past an end of the track: an
    /// agent may scale a clip to 600%. `NSSlider` would keep only 400.
    private var stored: Double?
    override var doubleValue: Double {
        get { stored ?? super.doubleValue }
        set {
            stored = newValue
            isMixed = false
            super.doubleValue = newValue
            needsDisplay = true
        }
    }

    override class var cellClass: AnyClass? {
        get { TrackSliderCell.self }
        set {}
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var intrinsicContentSize: NSSize { NSSize(width: 80, height: 22) }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        settleNow()
        let ok = super.resignFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    // MARK: linear & log2 mapping

    /// Maps a domain value in `minValue...maxValue` to visual track fraction `0...1`.
    func fraction(for value: Double) -> Double {
        let clamped = min(maxValue, max(minValue, value))
        guard maxValue > minValue else { return 0 }
        if case .log2(let center) = style, minValue > 0, maxValue > center, center > minValue {
            if clamped <= center {
                let lo = log2(minValue), mid = log2(center)
                return 0.5 * (log2(clamped) - lo) / max(1e-6, mid - lo)
            } else {
                let mid = log2(center), hi = log2(maxValue)
                return 0.5 + 0.5 * (log2(clamped) - mid) / max(1e-6, hi - mid)
            }
        }
        return (clamped - minValue) / (maxValue - minValue)
    }

    /// Maps a visual track fraction `0...1` back to a domain value in `minValue...maxValue`.
    func value(for fraction: Double) -> Double {
        let f = min(1, max(0, fraction))
        guard maxValue > minValue else { return minValue }
        if case .log2(let center) = style, minValue > 0, maxValue > center, center > minValue {
            if f <= 0.5 {
                let lo = log2(minValue), mid = log2(center)
                return pow(2, lo + (f / 0.5) * (mid - lo))
            } else {
                let mid = log2(center), hi = log2(maxValue)
                return pow(2, mid + ((f - 0.5) / 0.5) * (hi - mid))
            }
        }
        return minValue + f * (maxValue - minValue)
    }

    /// The number beside it was dragged or typed: both set the value the same way.
    func applyExternalValue(_ v: Double, isFinal final: Bool) {
        dropClick()
        if !final, !tracking { dragStartValue = doubleValue }
        tracking = !final
        doubleValue = v
        sendAction(action, to: target)
    }

    private func settle() {
        arrow = nil
        dropClick()
        tracking = false
        needsDisplay = true
        sendAction(action, to: target)
        fineDrag = false
    }

    private func dropClick() {
        clickWaits?.invalidate()
        clickWaits = nil
    }

    func letGo() {
        arrow = nil
        guard tracking else { return }
        dropClick()
        tracking = false
        fineDrag = false
        doubleValue = dragStartValue
    }

    func showAgain() {
        if tracking, dragMoved || doubleValue != dragStartValue { sendAction(action, to: target) }
    }

    /// A click waits for a second one.
    func settleNow() { if clickWaits != nil || arrow != nil { settle() } }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { leave() } }
    override func viewDidHide() { super.viewDidHide(); leave() }

    // MARK: mouse tracking (plain events so AVPlayer redraws live)

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2, hasDefault {
            doubleValue = neutral
            settle()
            onReset?()
            return
        }
        if clickWaits != nil || arrow != nil { settle() }
        tracking = true
        dragStartValue = doubleValue
        dragMoved = false
        grab = knobGrab(e)
        lastDragX = convert(e.locationInWindow, from: nil).x
        modifiers = e.modifierFlags.intersection([.option, .shift])
        usedFine = false
        fineDrag = false
        anchorX = lastDragX
        anchorFraction = fraction(for: doubleValue)
        // Beside the knob: it comes to the pointer.
        if grab == nil { follow(e) }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard tracking, clickWaits == nil else { return }
        dragMoved = true
        follow(e)
    }

    override func mouseUp(with e: NSEvent) {
        guard tracking, clickWaits == nil else { return }
        if dragMoved { settle(); return }
        guard doubleValue != dragStartValue else { tracking = false; fineDrag = false; needsDisplay = true; return }
        clickWaits = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    /// How far from the knob's middle it was taken, or nil beside it.
    private func knobGrab(_ e: NSEvent) -> CGFloat? {
        guard let cell = cell as? TrackSliderCell else { return nil }
        let p = convert(e.locationInWindow, from: nil)
        let knob = cell.knobRect(flipped: isFlipped)
        return knob.insetBy(dx: -3, dy: -5).contains(p) ? p.x - knob.midX : nil
    }

    private func set(from e: NSEvent) {
        guard let cell = cell as? TrackSliderCell, maxValue > minValue else { return }
        let p = convert(e.locationInWindow, from: nil)
        let knob = cell.knobRect(flipped: isFlipped)
        let track = cell.barRect(flipped: isFlipped)
        let inset = knob.width / 2
        let travel = max(1, track.width - 2 * inset)
        let mods = e.modifierFlags.intersection([.option, .shift])
        // Letting go of Option can move the hand slightly before mouse-up.
        if fineDrag, !mods.contains(.option), abs(p.x - lastDragX) <= 3 { return }
        if mods != modifiers {
            anchorX = lastDragX
            anchorFraction = fraction(for: doubleValue)
            modifiers = mods
            grab = lastDragX - knob.midX
        }
        if e.type == .leftMouseDragged, p.x == lastDragX { return }
        fineDrag = mods.contains(.option)
        if fineDrag { usedFine = true }
        let position = fineDrag ? anchorFraction + Double((p.x - anchorX) / travel) * 0.1
            : Double((p.x - (grab ?? 0) - track.minX - inset) / travel)
        let f = min(1, max(0, position))
        lastDragX = p.x
        var candidate = value(for: f)
        if mods.contains(.shift), coarseStep > 0 {
            candidate = (candidate / coarseStep).rounded() * coarseStep
        } else if !usedFine, !e.modifierFlags.contains(.command) {
            var allDetents = detents
            if !allDetents.contains(where: { abs($0 - neutral) < 1e-6 }) { allDetents.append(neutral) }
            let threshold = Double(Self.snap / travel)
            if let hit = allDetents.min(by: { abs(fraction(for: $0) - f) < abs(fraction(for: $1) - f) }),
               abs(fraction(for: hit) - f) <= threshold {
                candidate = hit
            }
        }
        doubleValue = min(maxValue, max(minValue, candidate))
    }

    private func follow(_ e: NSEvent) {
        let before = doubleValue
        set(from: e)
        if doubleValue != before {
            needsDisplay = true
            sendAction(action, to: target)
        }
    }

    // MARK: keyboard

    func takes(_ key: String) -> Bool {
        isEnabled && (ControlKeys.isArrow(key) || key == "home" || key == "end")
    }

    override func keyDown(with e: NSEvent) {
        guard isEnabled else { super.keyDown(with: e); return }
        if e.keyCode == 115 || e.keyCode == 119 {
            let value = e.keyCode == 115 ? minValue : maxValue
            if doubleValue != value { doubleValue = value; settle() }
            return
        }
        guard (123...126).contains(e.keyCode) else { return super.keyDown(with: e) }
        if e.isARepeat && arrow != e.keyCode { return }
        if arrow != e.keyCode {
            settleNow()
            guard !tracking else { return }
            arrow = e.keyCode
            dragStartValue = doubleValue
            tracking = true
        }
        switch e.keyCode {
        case 123, 125: nudge(-1, e.modifierFlags)
        case 124, 126: nudge(1, e.modifierFlags)
        default: super.keyDown(with: e)
        }
    }

    override func keyUp(with e: NSEvent) {
        guard arrow == e.keyCode else { return super.keyUp(with: e) }
        settle()
    }

    private func nudge(_ direction: Double, _ mods: NSEvent.ModifierFlags) {
        let by = mods.contains(.shift) ? coarseStep : mods.contains(.option) ? max(fineStep * 0.1, 0.01) : fineStep
        let from = doubleValue
        // Past an end of the track it can come back step by step, not go further.
        let next = min(max(maxValue, from), max(min(minValue, from), ScrubNumberField.clean(from + direction * by)))
        doubleValue = next
        if arrow == nil { settle() } else { sendAction(action, to: target) }
    }

    // MARK: accessibility

    override func accessibilityValue() -> Any? {
        if isMixed { return "Different values" }
        if let valueFormatter { return valueFormatter(doubleValue) }
        return ControlDraw.format(doubleValue, decimals: fineStep < 1 ? 2 : 0)
    }

    override func accessibilityPerformIncrement() -> Bool { guard isEnabled else { return false }; nudge(1, []); return true }
    override func accessibilityPerformDecrement() -> Bool { guard isEnabled else { return false }; nudge(-1, []); return true }

    /// Steps through `values` as a drag would (used by `ui.selfTest`), then lets go.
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
        (sender as? TrackSlider)?.isFinal ?? true
    }
}

/// Draws the tracks of `TrackSlider`.
final class TrackSliderCell: NSSliderCell {
    private static let knobDiameter: CGFloat = 14

    private var trackHeight: CGFloat {
        guard let v = controlView as? TrackSlider else { return 4 }
        switch v.style {
        case .gradient, .checkerboard: return 6
        case .taper: return 5
        default: return 4
        }
    }

    override func barRect(flipped: Bool) -> NSRect {
        guard let v = controlView else { return super.barRect(flipped: flipped) }
        let h = trackHeight
        return NSRect(x: 0, y: v.bounds.midY - h / 2, width: v.bounds.width, height: h)
    }

    override func knobRect(flipped: Bool) -> NSRect {
        guard let v = controlView as? TrackSlider, maxValue > minValue else { return super.knobRect(flipped: flipped) }
        let f = v.fraction(for: doubleValue)
        let d = Self.knobDiameter
        return NSRect(x: CGFloat(f) * (v.bounds.width - d), y: v.bounds.midY - d / 2, width: d, height: d)
    }

    override func draw(withFrame f: NSRect, in v: NSView) {
        let flipped = v.isFlipped
        drawBar(inside: barRect(flipped: flipped), flipped: flipped)
        drawKnob(knobRect(flipped: flipped))
        if let ts = v as? TrackSlider, ControlDraw.isFocused(ts) {
            ControlDraw.focusRing(in: v.bounds.insetBy(dx: 0.5, dy: 1), radius: 5)
        }
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        guard let v = controlView as? TrackSlider else { return }
        let enabled = v.isEnabled
        let alpha: CGFloat = enabled ? 1 : 0.45
        let bar = rect
        let r = bar.height / 2
        let knob = knobRect(flipped: flipped)
        // Amber means the person changed it: a value at its default is gray.
        let fill = (v.isView ? Theme.quiet : v.isDefault || v.isMixed ? Theme.faint : Theme.you).withAlphaComponent(alpha)
        let inset = knob.width / 2
        func x(_ val: Double) -> CGFloat {
            bar.minX + inset + CGFloat(v.fraction(for: val)) * max(1, bar.width - 2 * inset)
        }

        let barPath = NSBezierPath(roundedRect: bar, xRadius: r, yRadius: r)

        switch v.style {
        case .gradient(let colors):
            NSGraphicsContext.saveGraphicsState()
            barPath.addClip()
            if let grad = NSGradient(colors: colors.map { $0.withAlphaComponent(alpha) }) {
                grad.draw(in: bar, angle: 0)
            }
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(0.14 * alpha).setStroke()
            barPath.lineWidth = 0.75
            barPath.stroke()
            drawNeutralTick(at: x(v.neutral), midY: bar.midY, alpha: alpha * 0.7)

        case .checkerboard(let toColor):
            NSGraphicsContext.saveGraphicsState()
            barPath.addClip()
            ControlDraw.checkerboard(in: bar, cell: 3)
            if let grad = NSGradient(starting: toColor.withAlphaComponent(0), ending: toColor.withAlphaComponent(0.95 * alpha)) {
                grad.draw(in: bar, angle: 0)
            }
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(0.14 * alpha).setStroke()
            barPath.lineWidth = 0.75
            barPath.stroke()

        case .taper(let fader):
            Theme.sliderTrack.withAlphaComponent(alpha).setFill()
            barPath.fill()
            let x0 = x(fader.position(of: 0)), x1 = knob.midX
            // Unity 0 dB tick + subtle scale ticks
            drawNeutralTick(at: x0, midY: bar.midY, alpha: alpha)
            for db in [-24.0, -12.0, -6.0, 6.0] where db < fader.top && db > fader.floor {
                let tx = x(fader.position(of: db))
                Theme.faint.withAlphaComponent(0.45 * alpha).setFill()
                NSRect(x: tx - 0.5, y: bar.maxY + 2, width: 1, height: 3).fill()
            }
            // Audio fader fill from left to knob: calm teal/green up to 0 dB, warm amber above 0 dB
            let fillEnd = max(bar.minX, x1)
            if fillEnd > bar.minX + 1 {
                NSGraphicsContext.saveGraphicsState()
                barPath.addClip()
                let belowEnd = min(fillEnd, x0)
                if belowEnd > bar.minX {
                    Theme.soundLight.withAlphaComponent(0.85 * alpha).setFill()
                    NSRect(x: bar.minX, y: bar.minY, width: belowEnd - bar.minX, height: bar.height).fill()
                }
                if fillEnd > x0 {
                    Theme.you.withAlphaComponent(alpha).setFill()
                    NSRect(x: x0, y: bar.minY, width: fillEnd - x0, height: bar.height).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
            }

        case .unipolar:
            Theme.sliderTrack.withAlphaComponent(alpha).setFill()
            barPath.fill()
            let x0 = x(minValue), x1 = knob.midX
            if x1 - x0 > 0.5, !v.isMixed {
                fill.setFill()
                NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: max(bar.height, x1 - bar.minX), height: bar.height), xRadius: r, yRadius: r).fill()
            }
            if v.neutral > minValue {
                drawNeutralTick(at: x(v.neutral), midY: bar.midY, alpha: alpha)
            }

        case .neutral, .log2:
            Theme.sliderTrack.withAlphaComponent(alpha).setFill()
            barPath.fill()
            let x0 = x(v.neutral), x1 = knob.midX
            // Subtle detent notches for log2 speed/scale stops
            for d in v.detents where v.showsDetents && abs(d - v.neutral) > 1e-6 && d > minValue && d < maxValue {
                let tx = x(d)
                Theme.faint.withAlphaComponent(0.45 * alpha).setFill()
                NSRect(x: tx - 0.5, y: bar.maxY + 2, width: 1, height: 3).fill()
            }
            if v.neutral > minValue {
                drawNeutralTick(at: x0, midY: bar.midY, alpha: alpha)
            }
            if abs(x1 - x0) > 0.5, !v.isMixed {
                fill.setFill()
                NSBezierPath(roundedRect: NSRect(x: min(x0, x1), y: bar.minY, width: abs(x1 - x0), height: bar.height), xRadius: r, yRadius: r).fill()
            }
        }
    }

    private func drawNeutralTick(at x: CGFloat, midY: CGFloat, alpha: CGFloat) {
        Theme.faint.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: NSRect(x: x - 1, y: midY - 5, width: 2, height: 10), xRadius: 1, yRadius: 1).fill()
    }

    override func drawKnob(_ r: NSRect) {
        let v = controlView as? TrackSlider
        let on = v?.isEnabled ?? true
        let active = v?.lively == true && on
        let d: CGFloat = active ? 14 : 12
        let knobRect = NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
        NSColor.black.withAlphaComponent(0.45).setFill()
        NSBezierPath(ovalIn: knobRect.insetBy(dx: -1.5, dy: -1.5)).fill()
        // Different values have no one place on the track: an empty knob.
        (v?.isMixed == true ? Theme.control : on ? Theme.text : Theme.faint).setFill()
        NSBezierPath(ovalIn: knobRect).fill()
        if v?.isMixed == true {
            Theme.quiet.setStroke()
            let ring = NSBezierPath(ovalIn: knobRect.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
        }
        if active {
            (v?.isView == true ? Theme.quiet : Theme.you).withAlphaComponent(0.75).setStroke()
            let ring = NSBezierPath(ovalIn: knobRect.insetBy(dx: -0.5, dy: -0.5))
            ring.lineWidth = 1.25
            ring.stroke()
        }
    }
}
