import AppKit

/// A numeric field you can scrub horizontally by dragging, click once to type
/// an exact value, or nudge with ↑ / ↓ arrows. Units live on the field itself
/// so dragging never drops them, and Esc reverts while typing.
@MainActor
final class ScrubNumberField: SoftField, InspectorControl, NSTextFieldDelegate {
    var range: ClosedRange<Double> = -100...100
    var step: Double = 1
    var fineStep: Double = 0.1
    var coarseStep: Double = 10
    var defaultValue: Double?
    /// Display suffix (e.g. `"%"`, `"°"`, `"×"`, `" dB"`, `" s"`, `" px"`).
    var unit: String = "" { didSet { if !isEditingText && !scrubbing { syncDisplay() } } }
    /// Optional custom display formatter; defaults to clean number + `unit`.
    var formatValue: ((Double) -> String)?
    /// Optional custom parser; defaults to `ValueField.number`.
    var parser: ((String) -> Double?)?
    /// Called during scrub (`isFinal == false`) and on commit (`isFinal == true`).
    var onValueChange: ((_ value: Double, _ isFinal: Bool) -> Void)?
    var onReset: (() -> Void)?

    /// Optional paired slider; scrubbing or typing updates it in lockstep.
    private weak var pairedSlider: TrackSlider?
    /// Converts between displayed value and slider's `doubleValue` (e.g. dB ↔ fader position or % ↔ 0…1).
    private var toSlider: (Double) -> Double = { $0 }
    private var fromSlider: (Double) -> Double = { $0 }

    private var scrubbing = false { didSet { restyle() } }
    private var dragStart: NSPoint = .zero
    private var dragStartValue: Double = 0
    private var dragMoved = false
    private var editBefore = ""

    var value: Double = 0 {
        didSet {
            let clamped = min(range.upperBound, max(range.lowerBound, value))
            if clamped != value { value = clamped; return }
            if !isEditingText { syncDisplay() }
        }
    }

    var isFinal: Bool { !scrubbing }
    var isDefault: Bool {
        guard let d = defaultValue else { return true }
        return abs(value - d) <= max(fineStep * 0.25, 1e-6)
    }

    /// Drives `ScrubNumberField` with a clean initial value, unit and range.
    convenience init(value: Double = 0, range: ClosedRange<Double> = -100...100, step: Double = 1, unit: String = "", width: CGFloat = 56) {
        self.init(frame: .zero)
        self.range = range
        self.step = step
        self.fineStep = max(step / 10, 0.01)
        self.coarseStep = step * 10
        self.unit = unit
        self.value = min(range.upperBound, max(range.lowerBound, value))
        configureLook(width: width)
        syncDisplay()
    }

    private func configureLook(width: CGFloat) {
        shy = true
        alignment = .right
        font = Theme.digits(12)
        textColor = Theme.quiet
        toolTip = "Drag left or right to scrub, click to type"
        target = self
        action = #selector(committedText)
        delegate = self
        cell?.sendsActionOnEndEditing = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// Ties this field to `slider` so scrubbing or typing updates it cleanly.
    func follow(_ slider: TrackSlider, unit: String = "", step: Double = 1,
                format: ((Double) -> String)? = nil,
                toSlider: @escaping (Double) -> Double = { $0 },
                fromSlider: @escaping (Double) -> Double = { $0 },
                parse: ((String) -> Double?)? = nil,
                width: CGFloat = 54) {
        pairedSlider = slider
        self.toSlider = toSlider
        self.fromSlider = fromSlider
        self.unit = unit
        self.step = step
        self.fineStep = max(step / 10, 0.01)
        self.coarseStep = step * 10
        self.formatValue = format
        self.parser = parse
        let lo = fromSlider(slider.minValue), hi = fromSlider(slider.maxValue)
        self.range = min(lo, hi)...max(lo, hi)
        self.defaultValue = fromSlider(slider.neutral)
        self.value = fromSlider(slider.doubleValue)
        configureLook(width: width)
        syncDisplay()
    }

    /// Refreshes the displayed value from its paired slider without firing callbacks.
    func syncFromSlider() {
        guard let slider = pairedSlider, !isEditingText else { return }
        value = fromSlider(slider.doubleValue)
    }

    func formatted(_ v: Double) -> String {
        if let formatValue { return formatValue(v) }
        let decimals = step < 0.1 ? 2 : step < 1 ? 1 : 0
        return ControlDraw.format(v, decimals: decimals) + unit
    }

    private func syncDisplay() {
        let s = formatted(value)
        stringValue = s
        setAccessibilityValue(s)
        textColor = isEnabled ? (hovered || scrubbing ? Theme.text : Theme.quiet) : Theme.faint
    }

    override var doubleValue: Double {
        get { value }
        set { value = newValue }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: max(48, super.intrinsicContentSize.width), height: 24) }

    override func restyle() {
        super.restyle()
        if scrubbing {
            layer?.backgroundColor = Theme.controlHover.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = Theme.you.withAlphaComponent(0.75).cgColor
        } else if !isEditingText && hovered && isEnabled {
            layer?.backgroundColor = Theme.control.cgColor
        }
        textColor = isEnabled ? (isEditingText || hovered || scrubbing ? Theme.text : Theme.quiet) : Theme.faint
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled && !isEditingText { addCursorRect(bounds, cursor: .resizeLeftRight) }
    }

    override func mouseEntered(with e: NSEvent) {
        super.mouseEntered(with: e)
        if isEnabled && !isEditingText { NSCursor.resizeLeftRight.set() }
    }

    override func mouseExited(with e: NSEvent) {
        super.mouseExited(with: e)
        if !scrubbing { NSCursor.arrow.set() }
    }

    // MARK: scrub vs click-to-type

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        if isEditingText { super.mouseDown(with: e); return }
        if e.clickCount == 2, let d = defaultValue {
            commit(d)
            onReset?()
            return
        }
        dragStart = convert(e.locationInWindow, from: nil)
        dragStartValue = value
        dragMoved = false
        scrubTracking = true
        lastScrubX = dragStart.x
        scrubAccum = dragStartValue
    }

    private var scrubTracking = false
    private var lastScrubX: CGFloat = 0
    private var scrubAccum: Double = 0

    override func mouseDragged(with e: NSEvent) {
        guard scrubTracking, isEnabled else { if isEditingText { super.mouseDragged(with: e) }; return }
        let p = convert(e.locationInWindow, from: nil)
        if !dragMoved {
            guard abs(p.x - dragStart.x) > 3 else { return }
            dragMoved = true
            scrubbing = true
            NSCursor.resizeLeftRight.set()
        }
        let dx = p.x - lastScrubX
        lastScrubX = p.x
        let mods = e.modifierFlags
        let perPt: Double
        let span = range.upperBound - range.lowerBound
        if mods.contains(.option) {
            perPt = fineStep * 0.25
        } else if mods.contains(.shift) {
            perPt = max(coarseStep * 0.15, span / 80)
        } else {
            perPt = max(step * 0.5, min(span / 180, step * 2))
        }
        scrubAccum = min(range.upperBound, max(range.lowerBound, scrubAccum + Double(dx) * perPt))
        let quantized: Double
        if mods.contains(.shift) {
            quantized = (scrubAccum / coarseStep).rounded() * coarseStep
        } else if mods.contains(.option) {
            quantized = (scrubAccum / fineStep).rounded() * fineStep
        } else {
            let s = step >= 1 ? step : fineStep
            quantized = (scrubAccum / s).rounded() * s
        }
        let clamped = min(range.upperBound, max(range.lowerBound, quantized))
        if clamped != value {
            value = clamped
            emit(final: false)
        }
    }

    override func mouseUp(with e: NSEvent) {
        guard scrubTracking else { if isEditingText { super.mouseUp(with: e) }; return }
        scrubTracking = false
        if dragMoved {
            scrubbing = false
            NSCursor.arrow.set()
            if value != dragStartValue { emit(final: true) } else { syncDisplay() }
            return
        }
        // Single click without drag → enter text edit mode with all text selected.
        beginEditingText()
    }

    private func beginEditingText() {
        editBefore = formatted(value)
        stringValue = editBefore
        window?.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
        window?.invalidateCursorRects(for: self)
    }

    override func becomeFirstResponder() -> Bool {
        editBefore = formatted(value)
        let ok = super.becomeFirstResponder()
        if ok {
            currentEditor()?.selectAll(nil)
            window?.invalidateCursorRects(for: self)
        }
        return ok
    }

    override func textDidEndEditing(_ n: Notification) {
        super.textDidEndEditing(n)
        window?.invalidateCursorRects(for: self)
        syncDisplay()
    }

    override func cancelOperation(_ sender: Any?) {
        stringValue = editBefore
        window?.makeFirstResponder(nil)
        syncDisplay()
    }

    /// Handles Esc (revert) and ↑/↓ stepping while the field editor is active.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            stringValue = editBefore
            window?.makeFirstResponder(nil)
            syncDisplay()
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) || commandSelector == #selector(NSResponder.moveDown(_:)) {
            let dir: Double = commandSelector == #selector(NSResponder.moveUp(_:)) ? 1 : -1
            let mods = NSApp.currentEvent?.modifierFlags ?? []
            let delta = mods.contains(.shift) ? coarseStep : mods.contains(.option) ? fineStep : step
            let next = min(range.upperBound, max(range.lowerBound, value + dir * delta))
            commit(next)
            currentEditor()?.string = formatted(value)
            currentEditor()?.selectAll(nil)
            return true
        }
        return false
    }

    @objc private func committedText() {
        let raw = stringValue.trimmingCharacters(in: .whitespaces)
        if raw == editBefore { syncDisplay(); return }
        let parsed = (parser ?? ValueField.number)(raw)
        guard let parsed else { syncDisplay(); return }
        commit(parsed)
    }

    private func commit(_ v: Double) {
        let clamped = min(range.upperBound, max(range.lowerBound, v))
        value = clamped
        editBefore = formatted(clamped)
        emit(final: true)
    }

    private func emit(final: Bool) {
        if let slider = pairedSlider {
            let targetVal = toSlider(value)
            slider.applyExternalValue(targetVal, isFinal: final)
        } else {
            onValueChange?(value, final)
            if final, let action, action != #selector(committedText) { sendAction(action, to: target) }
        }
    }
}
