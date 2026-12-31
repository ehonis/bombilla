import AppKit
import EditorCore

/// Evolves `CommitSlider` into a domain-aware slider: color ramps, unipolar
/// bars, opacity checkerboards, log2 scale around a center, audio-fader taper,
/// magnetic detents, ⌥ fine drag, ⇧ coarse snap, keyboard nudging, hover and
/// focus feedback, and single-undo `isFinal` commit semantics.
@MainActor
final class TrackSlider: NSSlider, InspectorControl {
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
    /// Values with a magnetic 6 pt dead-zone while dragging.
    var detents: [Double] = [] { didSet { needsDisplay = true } }
    var detentRadiusPt: CGFloat = 6
    var fineStep: Double = 1
    var coarseStep: Double = 10
    /// Optional formatter for VoiceOver value readouts.
    var valueFormatter: ((Double) -> String)?
    var onReset: (() -> Void)?

    private var tracking = false
    private var dragStartValue: Double = 0
    private var dragMoved = false
    private var grab: CGFloat = 0
    private var lastDragX: CGFloat = 0
    private var fineAnchorFraction: Double?
    private var hovered = false { didSet { needsDisplay = true } }

    var isFinal: Bool { !tracking }
    var isDefault: Bool { abs(doubleValue - neutral) <= max((maxValue - minValue) * 1e-4, 1e-6) }
    var lively: Bool { hovered || tracking }

    var neutral: Double {
        if let origin { return origin }
        if case .log2(let center) = style { return center }
        if case .taper(let fader) = style { return fader.position(of: 0) }
        return minValue < 0 && maxValue > 0 ? 0 : minValue
    }

    override class var cellClass: AnyClass? {
        get { TrackSliderCell.self }
        set {}
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 22) }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }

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

    /// Called by a paired `ScrubNumberField` so scrubbing and commits share one path.
    func applyExternalValue(_ v: Double, isFinal final: Bool) {
        tracking = !final
        doubleValue = min(maxValue, max(minValue, v))
        needsDisplay = true
        sendAction(action, to: target)
    }

    // MARK: mouse tracking (plain events so AVPlayer redraws live)

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2 {
            tracking = false
            doubleValue = neutral
            needsDisplay = true
            sendAction(action, to: target)
            onReset?()
            return
        }
        tracking = true
        dragStartValue = doubleValue
        dragMoved = false
        fineAnchorFraction = nil
        grab = knobGrab(e)
        lastDragX = convert(e.locationInWindow, from: nil).x
        if grab == 0 {
            // Clicked directly on the track away from the thumb: jump there.
            follow(e)
            dragMoved = doubleValue != dragStartValue
        } else {
            needsDisplay = true
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard tracking else { return }
        dragMoved = true
        follow(e)
    }

    override func mouseUp(with e: NSEvent) {
        guard tracking else { return }
        if dragMoved { set(from: e) }
        tracking = false
        fineAnchorFraction = nil
        needsDisplay = true
        // Guard against emitting a redundant commit on a zero-movement click.
        if dragMoved || doubleValue != dragStartValue {
            sendAction(action, to: target)
        }
    }

    private func knobGrab(_ e: NSEvent) -> CGFloat {
        guard let cell = cell as? TrackSliderCell else { return 0 }
        let p = convert(e.locationInWindow, from: nil)
        let knob = cell.knobRect(flipped: isFlipped)
        return knob.insetBy(dx: -3, dy: -5).contains(p) ? p.x - knob.midX : 0
    }

    private func set(from e: NSEvent) {
        guard let cell = cell as? TrackSliderCell, maxValue > minValue else { return }
        let p = convert(e.locationInWindow, from: nil)
        let knob = cell.knobRect(flipped: isFlipped)
        let track = cell.barRect(flipped: isFlipped)
        let inset = knob.width / 2
        let travel = max(1, track.width - 2 * inset)
        let mods = e.modifierFlags

        var f: Double
        if mods.contains(.option) {
            // 0.1× incremental fine drag from current position (no jump on press).
            let base = fineAnchorFraction ?? fraction(for: doubleValue)
            let dx = p.x - lastDragX
            f = min(1, max(0, base + Double(dx / travel) * 0.1))
            fineAnchorFraction = f
        } else {
            fineAnchorFraction = nil
            f = Double((p.x - grab - track.minX - inset) / travel)
            f = min(1, max(0, f))
        }
        lastDragX = p.x

        var candidate = value(for: f)

        if mods.contains(.shift), coarseStep > 0 {
            candidate = (candidate / coarseStep).rounded() * coarseStep
        } else if !mods.contains(.option), !mods.contains(.command) {
            // Magnetic detent dead-zone around neutral and configured detents.
            var allDetents = detents
            if !allDetents.contains(where: { abs($0 - neutral) < 1e-6 }) { allDetents.append(neutral) }
            let threshold = Double(detentRadiusPt / travel)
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

    override func keyDown(with e: NSEvent) {
        guard isEnabled else { super.keyDown(with: e); return }
        let mods = e.modifierFlags
        let delta: Double = mods.contains(.shift) ? coarseStep : mods.contains(.option) ? max(fineStep * 0.1, 0.01) : fineStep
        switch e.keyCode {
        case 123: // Left arrow
            doubleValue = min(maxValue, max(minValue, doubleValue - delta))
            needsDisplay = true
            sendAction(action, to: target)
        case 124: // Right arrow
            doubleValue = min(maxValue, max(minValue, doubleValue + delta))
            needsDisplay = true
            sendAction(action, to: target)
        default:
            super.keyDown(with: e)
        }
    }

    // MARK: accessibility

    override func accessibilityValue() -> Any? {
        if let valueFormatter { return valueFormatter(doubleValue) }
        return ControlDraw.format(doubleValue, decimals: fineStep < 1 ? 2 : 0)
    }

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

/// Renders `TrackSlider` for all track styles: neutral/bipolar, unipolar, color
/// gradient ramps, opacity checkerboard, audio fader taper, and log2 scale.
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
            Theme.controlHover.withAlphaComponent(alpha).setFill()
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
            Theme.controlHover.withAlphaComponent(alpha).setFill()
            barPath.fill()
            let x0 = x(minValue), x1 = knob.midX
            if x1 - x0 > 0.5 {
                Theme.you.withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: max(bar.height, x1 - bar.minX), height: bar.height), xRadius: r, yRadius: r).fill()
            }
            if v.neutral > minValue {
                drawNeutralTick(at: x(v.neutral), midY: bar.midY, alpha: alpha)
            }

        case .neutral, .log2:
            Theme.controlHover.withAlphaComponent(alpha).setFill()
            barPath.fill()
            let x0 = x(v.neutral), x1 = knob.midX
            // Subtle detent notches for log2 speed/scale stops
            for d in v.detents where abs(d - v.neutral) > 1e-6 && d > minValue && d < maxValue {
                let tx = x(d)
                Theme.faint.withAlphaComponent(0.45 * alpha).setFill()
                NSRect(x: tx - 0.5, y: bar.maxY + 2, width: 1, height: 3).fill()
            }
            if v.neutral > minValue {
                drawNeutralTick(at: x0, midY: bar.midY, alpha: alpha)
            }
            if abs(x1 - x0) > 0.5 {
                Theme.you.withAlphaComponent(alpha).setFill()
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
        (on ? Theme.text : Theme.faint).setFill()
        NSBezierPath(ovalIn: knobRect).fill()
        if active {
            Theme.you.withAlphaComponent(0.75).setStroke()
            let ring = NSBezierPath(ovalIn: knobRect.insetBy(dx: -0.5, dy: -0.5))
            ring.lineWidth = 1.25
            ring.stroke()
        }
    }
}
