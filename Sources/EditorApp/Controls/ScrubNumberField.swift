import AppKit

/// A number you can drag left or right, click to type, or step with ↑ and ↓.
/// It always shows the value as stored, also one an agent set far outside what
/// a drag reaches, and it has its own way to set it: `onValueChange`, or the
/// slider it follows. Its target and action are its own; leave them alone.
@MainActor
final class ScrubNumberField: SoftField, InspectorControl, NSTextFieldDelegate {
    /// What a drag and the arrow keys reach.
    var range: ClosedRange<Double> = -Double.infinity...Double.infinity
    /// What can be typed. A number past it becomes its nearest end.
    var limits: ClosedRange<Double> = -Double.infinity...Double.infinity
    var step: Double = 1
    var fineStep: Double = 0.1
    var coarseStep: Double = 10
    var defaultValue: Double?
    /// Shown after the number: `"%"`, `"°"`, `" dB"`, `" s"`.
    var unit: String = "" { didSet { if !isEditingText { syncDisplay() } } }
    var parseValue: (String) -> Double? = { ValueField.number($0) }
    var formatValue: ((Double) -> String)? { didSet { if !isEditingText { syncDisplay() } } }
    /// Called while dragging (`isFinal == false`) and once when a value is set.
    /// A drag always ends with a final call, also back where it began, so the
    /// live preview can end.
    var onValueChange: ((_ value: Double, _ isFinal: Bool) -> Void)?
    var onReset: (() -> Void)?
    /// Its number at rest: quiet beside a slider, plain where it is the setting itself.
    var ink = Theme.quiet { didSet { restyle() } }

    /// The clips it is about have different values: shows a dash until one is set.
    var isMixed = false { didSet { if isMixed != oldValue, !isEditingText { syncDisplay() } } }

    /// The slider it follows, whose action sets the value for both.
    private weak var slider: TrackSlider?
    var followsSlider: Bool { slider != nil }
    private var toSlider: (Double) -> Double = { $0 }
    /// What names it in its panel: its own identifier or its slider's.
    var key: String? { identifier?.rawValue ?? slider?.identifier.map { $0.rawValue + ".value" } }

    private var scrubbing = false { didSet { restyle() } }
    private var pressed = false
    private var dragStart: CGFloat = 0
    private var dragStartValue: Double = 0
    private var lastX: CGFloat = 0
    private var anchor: Double = 0
    private var modifiers: NSEvent.ModifierFlags = []
    /// What the field showed when typing began.
    private(set) var editBefore = ""

    var value: Double = 0 {
        didSet {
            isMixed = false
            guard isEditingText, let editor = currentEditor() else { syncDisplay(); return }
            // In focus with nothing typed yet: goes along with an agent or an undo.
            guard editor.string == editBefore else { return }
            editBefore = formatted(value)
            editor.string = editBefore
            editor.selectAll(nil)
        }
    }

    var isFinal: Bool { !scrubbing }
    var isHeld: Bool { pressed || scrubbing }
    var isDefault: Bool {
        guard let d = defaultValue else { return true }
        return abs(value - d) <= max(fineStep * 0.25, 1e-6)
    }

    convenience init(value: Double = 0, range: ClosedRange<Double>? = nil, limits: ClosedRange<Double>? = nil,
                     step: Double = 1, unit: String = "", width: CGFloat = 56) {
        self.init(frame: .zero)
        if let range { self.range = range }
        if let limits { self.limits = limits }
        setStep(step)
        self.unit = unit
        self.value = value
        setUp(width: width)
        syncDisplay()
    }

    private func setStep(_ s: Double) {
        step = s
        fineStep = s / 10
        coarseStep = s * 10
    }

    private func setUp(width: CGFloat) {
        shy = true
        alignment = .right
        font = Theme.digits(12)
        textColor = Theme.quiet
        toolTip = "Drag left or right to change, click to type"
        target = self
        action = #selector(typed)
        delegate = self
        cell?.sendsActionOnEndEditing = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// Ties it to `slider`: dragging and typing go through the slider's action.
    /// `toSlider` and `fromSlider` turn the number shown into the slider's value and back.
    func follow(_ slider: TrackSlider, unit: String = "", step: Double = 1,
                format: ((Double) -> String)? = nil, limits: ClosedRange<Double>? = nil,
                toSlider: @escaping (Double) -> Double = { $0 },
                fromSlider: @escaping (Double) -> Double = { $0 }) {
        self.slider = slider
        self.toSlider = toSlider
        setStep(step)
        if let limits { self.limits = limits }
        self.unit = unit
        formatValue = format
        let a = fromSlider(slider.minValue), b = fromSlider(slider.maxValue)
        range = min(a, b)...max(a, b)
        defaultValue = fromSlider(slider.neutral)
        value = fromSlider(slider.doubleValue)
    }

    func formatted(_ v: Double) -> String {
        if let formatValue { return formatValue(v) }
        // One digit more than a step moves, so a stored 12.5 % does not read as 13.
        let decimals = step >= 1 ? 1 : step >= 0.01 ? 2 : 3
        return ControlDraw.format(v, decimals: decimals) + unit
    }

    private func syncDisplay() {
        let s = isMixed ? "–" : formatted(value)
        stringValue = s
        setAccessibilityValue(isMixed ? "Different values" : s)
        restyle()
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
        textColor = isEnabled ? (isEditingText || hovered || scrubbing ? Theme.text : ink) : Theme.faint
    }

    override var isEnabled: Bool { didSet { restyle() } }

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

    // MARK: dragging

    /// A window gives the keyboard to what is pressed before the press arrives, and
    /// a text field with the keyboard is already being typed in. Until it is known
    /// whether this is a click or a drag, a view that never takes it is pressed.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit == nil || isEditingText || !isEnabled ? hit : grip
    }

    private lazy var grip: NSView = {
        let g = Grip()
        addSubview(g)
        return g
    }()

    /// Takes no room; passes the mouse on to its number.
    private final class Grip: NSView {
        override func mouseDown(with e: NSEvent) { superview?.mouseDown(with: e) }
        override func mouseDragged(with e: NSEvent) { superview?.mouseDragged(with: e) }
        override func mouseUp(with e: NSEvent) { superview?.mouseUp(with: e) }
        override func menu(for e: NSEvent) -> NSMenu? { superview?.menu(for: e) }
    }

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        if isEditingText { super.mouseDown(with: e); return }
        pressed = true
        // What is typed elsewhere is done with, as with a press on any other control.
        if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
        dragStart = e.locationInWindow.x
        lastX = dragStart
    }

    override func mouseDragged(with e: NSEvent) {
        guard pressed, isEnabled else { if isEditingText { super.mouseDragged(with: e) }; return }
        let x = e.locationInWindow.x
        if !scrubbing {
            guard abs(x - dragStart) > 3 else { return }
            scrubbing = true
            // Only now: what was typed elsewhere can have changed it since the press.
            dragStartValue = value
            anchor = value
            modifiers = e.modifierFlags.intersection([.option, .shift])
            NSCursor.resizeLeftRight.set()
        }
        let mods = e.modifierFlags.intersection([.option, .shift])
        // As on a slider: letting go of Option can move the hand a little before the mouse is up.
        if modifiers.contains(.option), !mods.contains(.option), abs(x - lastX) <= 3 { return }
        if mods != modifiers {
            anchor = value
            dragStart = lastX
            modifiers = mods
        }
        guard x != lastX else { return }
        let span = range.upperBound - range.lowerBound
        let perPoint: Double, grain: Double
        if mods.contains(.option) {
            (perPoint, grain) = (fineStep * 0.25, fineStep)
        } else if mods.contains(.shift) {
            (perPoint, grain) = (max(coarseStep * 0.15, span.isFinite ? span / 80 : 0), coarseStep)
        } else {
            (perPoint, grain) = (max(step * 0.5, min(span / 180, step * 2)), step)
        }
        // A value stored outside the range can stay there; it only cannot be dragged further out.
        let low = min(range.lowerBound, dragStartValue), high = max(range.upperBound, dragStartValue)
        let reached = min(high, max(low, anchor + Double(x - dragStart) * perPoint))
        lastX = x
        // Round the distance, so half the active step counts and returning
        // to the anchor restores even a value between steps exactly.
        let steps = Self.clean((reached - anchor) / grain).rounded()
        let next: Double
        if reached == low || reached == high { next = reached }
        else if steps == 0 { next = anchor }
        else { next = min(high, max(low, Self.clean(anchor + steps * grain))) }
        guard next != value else { return }
        value = next
        emit(final: false)
    }

    override func mouseUp(with e: NSEvent) {
        guard pressed else { if isEditingText { super.mouseUp(with: e) }; return }
        pressed = false
        guard scrubbing else { type(); return }
        scrubbing = false
        NSCursor.arrow.set()
        emit(final: true)
    }

    func letGo() {
        pressed = false
        guard scrubbing else { return }
        scrubbing = false
        NSCursor.arrow.set()
        value = dragStartValue
        slider?.letGo()
    }

    func showAgain() { if scrubbing, value != dragStartValue { emit(final: false) } }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { leave() } }
    override func viewDidHide() { super.viewDidHide(); leave() }

    // MARK: typing

    /// A click without a drag: type over the number.
    private func type() {
        window?.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
        window?.invalidateCursorRects(for: self)
    }

    override func becomeFirstResponder() -> Bool {
        editBefore = isMixed ? "–" : formatted(value)
        let ok = super.becomeFirstResponder()
        if ok {
            currentEditor()?.selectAll(nil)
            window?.invalidateCursorRects(for: self)
        }
        return ok
    }

    override func textDidEndEditing(_ n: Notification) {
        super.textDidEndEditing(n)
        if isResizing { return }
        window?.invalidateCursorRects(for: self)
        // After Return the field keeps the keyboard, with the number as set selected.
        guard isEditingText, let editor = currentEditor() else { syncDisplay(); return }
        editBefore = isMixed ? "–" : formatted(value)
        editor.string = editBefore
        editor.selectAll(nil)
    }

    override var refusesTyped: Bool {
        guard let raw = currentEditor()?.string.trimmingCharacters(in: .whitespaces), raw != editBefore else { return false }
        return parseValue(raw) == nil
    }

    override func abandon() {
        super.abandon()
        syncDisplay()
    }

    /// Esc takes back what was typed; ↑ and ↓ step the number.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)):
            abandon()
            window?.makeFirstResponder(nil)
            return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
             #selector(NSResponder.moveUpAndModifySelection(_:)), #selector(NSResponder.moveDownAndModifySelection(_:)):
            let up = command == #selector(NSResponder.moveUp(_:)) || command == #selector(NSResponder.moveUpAndModifySelection(_:))
            nudge(up ? 1 : -1, NSApp.currentEvent?.modifierFlags ?? [])
            return true
        default: return false
        }
    }

    private func nudge(_ direction: Double, _ mods: NSEvent.ModifierFlags) {
        // From what is typed, if anything is.
        let from = currentEditor().flatMap { $0.string == editBefore ? nil : parseValue($0.string) } ?? value
        let by = mods.contains(.shift) ? coarseStep : mods.contains(.option) ? fineStep : step
        set(min(max(range.upperBound, from), max(min(range.lowerBound, from), Self.clean(from + direction * by))))
        editBefore = formatted(value)
        currentEditor()?.string = editBefore
        currentEditor()?.selectAll(nil)
    }

    @objc private func typed() {
        let raw = stringValue.trimmingCharacters(in: .whitespaces)
        guard raw != editBefore, let v = parseValue(raw) else { syncDisplay(); return }
        set(v)
    }

    private func set(_ v: Double) {
        let next = min(limits.upperBound, max(limits.lowerBound, v))
        guard next != value || isMixed else { return }
        value = next
        editBefore = formatted(next)
        emit(final: true)
    }

    private func emit(final: Bool) {
        if let slider { slider.applyExternalValue(toSlider(value), isFinal: final) } else { onValueChange?(value, final) }
    }

    /// Without the last digits a sum of steps leaves behind (0.30000000000000004).
    static func clean(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }

    // MARK: accessibility

    override func accessibilityPerformPress() -> Bool { guard isEnabled else { return false }; type(); return true }
    override func accessibilityPerformIncrement() -> Bool { guard isEnabled else { return false }; nudge(1, []); return true }
    override func accessibilityPerformDecrement() -> Bool { guard isEnabled else { return false }; nudge(-1, []); return true }
}
