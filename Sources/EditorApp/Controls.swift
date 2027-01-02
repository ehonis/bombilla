import AppKit

/// Follows the mouse over a control, so it can answer before it is pressed.
@MainActor
protocol Hovering: NSView {
    var hovered: Bool { get set }
}

extension Hovering {
    func trackHover() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
}

/// Its edge is set on its layer, so drawing it again is not enough when Increase Contrast is switched.
@MainActor
protocol EdgeInLayer: NSView { func restyle() }

/// A button. Its look says how much it matters: `.main` for the one thing a
/// place is for, `.plain` for the rest, `.bare` for icons in a bar, `.onLit`
/// for one on a row that is lit.
class SoftButton: NSButton, Hovering {
    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.momentaryPushIn)
    }

    required init?(coder: NSCoder) { fatalError() }

    enum Look { case main, plain, bare, onLit }
    var allowsTab = false
    override var acceptsFirstResponder: Bool { allowsTab ? isEnabled : super.acceptsFirstResponder }
    override var canBecomeKeyView: Bool { allowsTab ? isEnabled && !isHiddenOrHasHiddenAncestor : super.canBecomeKeyView }
    var look = Look.plain { didSet { restyle() } }
    /// 0…1 while the thing it started runs: the button fills.
    var progress: Double? { didSet { if progress != oldValue { needsDisplay = true } } }
    var hovered = false { didSet { needsDisplay = true } }
    /// The size of an icon button; nil fits the title.
    var side: CGFloat? { didSet { invalidateIntrinsicContentSize() } }

    private func restyle() { invalidateIntrinsicContentSize(); needsDisplay = true }

    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    // AppKit advances state even on a momentary click. Only a button
    // whose cell displays that state should stay lit.
    var color: NSColor {
        let latched = state == .on && (cell as? NSButtonCell)?.showsStateBy.isEmpty == false
        let c: NSColor = look == .main ? Theme.onMain : contentTintColor ?? (latched && look == .bare ? Theme.you : look == .bare ? (hovered ? Theme.text : Theme.quiet) : Theme.text)
        return isEnabled ? c : look == .main ? Theme.faint : c.withAlphaComponent(0.35)
    }

    private var written: NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: Theme.font(12, look == .main ? .semibold : .medium), .foregroundColor: color])
    }

    private var hasImage: Bool { image != nil && imagePosition != .noImage }
    /// A button made from an image alone keeps the system's stock title, while a text-only square button still draws its title.
    private var words: String { imagePosition == .imageOnly || (hasImage && side != nil) ? "" : title }

    override var intrinsicContentSize: NSSize {
        if let side { return NSSize(width: side, height: side) }
        let w = ceil(written.size().width), i = hasImage ? (image?.size.width ?? 0) + (words.isEmpty ? 0 : 6) : 0
        return NSSize(width: w + i + (words.isEmpty ? 14 : look == .main ? 28 : 22), height: look == .main ? 28 : 26)
    }

    override func draw(_ dirty: NSRect) {
        let radius = side.map { min($0 / 2, Theme.controlRadius) } ?? Theme.controlRadius
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let back: NSColor = switch look {
        case .main: isHighlighted ? Theme.main.blended(withFraction: 0.25, of: .black)! : hovered ? .white : Theme.main
        case .plain: isHighlighted ? Theme.raised : hovered ? Theme.controlHover : Theme.control
        case .bare: isHighlighted ? Theme.controlHover : hovered ? Theme.control : .clear
        case .onLit: isHighlighted ? Theme.controlHover : hovered ? Theme.onLitHover : Theme.onLit
        }
        // Off, the main button is quieter than the plain one beside it, and still reads.
        (isEnabled ? back : look == .main ? Theme.raised : back.withAlphaComponent(look == .bare ? 0 : 0.5)).setFill()
        shape.fill()
        if look == .plain { Accessibility.strokeControl(shape) }
        if let progress {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            Theme.onMain.withAlphaComponent(0.35).setFill()
            NSRect(x: bounds.width * progress, y: 0, width: bounds.width * (1 - progress), height: bounds.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        let s = written, size = s.size(), icon = hasImage ? image : nil
        let iw = icon?.size.width ?? 0, space: CGFloat = icon != nil && !words.isEmpty ? 6 : 0
        // A title too long for its place is cut, never drawn over the edge.
        let pad: CGFloat = side != nil ? 2 : 8
        let room = max(0, bounds.width - iw - space - pad), tw = min(ceil(size.width), room)
        var x = ((bounds.width - iw - space - tw) / 2).rounded()
        if let icon {
            let r = NSRect(x: imagePosition == .imageTrailing ? x + tw + space : x, y: ((bounds.height - icon.size.height) / 2).rounded(), width: iw, height: icon.size.height)
            let c = color
            NSImage(size: icon.size, flipped: false) { b in icon.draw(in: b); c.set(); b.fill(using: .sourceAtop); return true }
                .draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if imagePosition != .imageTrailing { x += iw + space }
        }
        s.draw(with: NSRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: tw, height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        FocusRing.draw(on: self, radius: radius, onAccent: look == .main)
    }
}

/// A switch with its words after it.
final class Toggle: NSButton, Hovering {
    var hovered = false { didSet { needsDisplay = true } }
    private let track = NSSize(width: 28, height: 16)

    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    private var place: NSRect { NSRect(x: 0, y: (bounds.height - track.height) / 2, width: track.width, height: track.height) }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    private var written: NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: Theme.body, .foregroundColor: isEnabled ? Theme.text : Theme.faint])
    }

    override var intrinsicContentSize: NSSize { NSSize(width: track.width + (title.isEmpty ? 0 : 8 + ceil(written.size().width)), height: 22) }

    override func draw(_ dirty: NSRect) {
        let on = state == .on, r = place
        var back = on ? Theme.you : hovered ? Theme.controlHover : Theme.control
        if !isEnabled { back = back.withAlphaComponent(0.4) }
        back.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        let d = r.height - 4
        (on ? Theme.onMain : isEnabled ? Theme.text : Theme.faint).setFill()
        NSBezierPath(ovalIn: NSRect(x: on ? r.maxX - d - 2 : r.minX + 2, y: r.minY + 2, width: d, height: d)).fill()
        let s = written, h = s.size().height
        s.draw(with: NSRect(x: r.maxX + 8, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - r.maxX - 8), height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        FocusRing.draw(on: self, in: r, radius: r.height / 2)
    }
}

/// A menu of choices, or (pulled down) of things to do.
class SoftPopUp: NSPopUpButton, Hovering {
    /// Words alone until the mouse is over it, for a line of quiet text.
    var isBare = false { didSet { needsDisplay = true } }
    var hovered = false { didSet { needsDisplay = true } }

    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    /// Pulled down, the first item is its title and never a choice.
    private var item: NSMenuItem? { pullsDown ? itemArray.first : selectedItem }
    private var shown: (String, NSImage?) { (words, item?.image) }
    /// What is written on it.
    var words: String { item?.title ?? "" }

    private func written(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: Theme.font(12, .medium), .foregroundColor: contentTintColor ?? (isEnabled ? Theme.text : Theme.faint)])
    }

    override var intrinsicContentSize: NSSize {
        // Room for the longest choice, so the control does not jump when one is picked.
        let titles = pullsDown ? [shown.0] : itemTitles
        let w = titles.map { ceil(written($0).size().width) }.max() ?? 0
        return NSSize(width: min(300, w + (shown.1.map { $0.size.width } ?? 0) + 32), height: 26)
    }

    override func draw(_ dirty: NSRect) {
        (isBare ? (hovered ? Theme.control : .clear) : !isEnabled ? Theme.control.withAlphaComponent(0.5) : hovered ? Theme.controlHover : Theme.control).setFill()
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius)
        shape.fill()
        if !isBare { Accessibility.strokeControl(shape) }
        let (title, image) = shown
        var x: CGFloat = 10
        if let image {
            let tint = contentTintColor ?? Theme.quiet
            NSImage(size: image.size, flipped: false) { b in image.draw(in: b); tint.set(); b.fill(using: .sourceAtop); return true }
                .draw(in: NSRect(x: x, y: ((bounds.height - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += image.size.width + (title.isEmpty ? 0 : 6)
        }
        let s = written(title), h = s.size().height
        s.draw(with: NSRect(x: x, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - x - 20), height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let c = Theme.symbol(pullsDown ? "chevron.down" : "chevron.up.chevron.down", 8, isEnabled ? Theme.quiet : Theme.faint, .semibold) {
            c.draw(in: NSRect(x: bounds.width - 10 - c.size.width / 2 - 3, y: ((bounds.height - c.size.height) / 2).rounded(), width: c.size.width, height: c.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        FocusRing.draw(on: self, radius: Theme.controlRadius)
    }
}

/// A few choices side by side.
final class SoftTabs: NSSegmentedControl, TakesKeys {
    /// What the parts lie in. On the window's own ground it is a pane's color, so it shows there too.
    var tray = Theme.ground.withAlphaComponent(0.7) { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override var selectedSegment: Int { didSet { needsDisplay = true } }

    func takes(_ key: String) -> Bool { isEnabled && segmentCount > 1 && (key == "left" || key == "right") }
    override func keyDown(with e: NSEvent) {
        let key = Self.normalizedKey(e)
        guard takes(key) else { return super.keyDown(with: e) }
        let next = min(segmentCount - 1, max(0, selectedSegment + (key == "left" ? -1 : 1)))
        guard next != selectedSegment else { return }
        selectedSegment = next
        sendAction(action, to: target)
    }

    private func written(_ i: Int) -> NSAttributedString {
        NSAttributedString(string: label(forSegment: i) ?? "", attributes: [
            .font: Theme.font(12, .medium), .foregroundColor: !isEnabled ? Theme.faint : i == selectedSegment ? Theme.text : Theme.quiet])
    }

    /// What tabs with these words need.
    static func width(_ words: [String]) -> CGFloat { words.reduce(4) { $0 + ceil(NSAttributedString(string: $1, attributes: [.font: Theme.font(12, .medium)]).size().width) + 20 } }

    override var intrinsicContentSize: NSSize {
        NSSize(width: (0..<segmentCount).reduce(4) { $0 + ceil(written($1).size().width) + 20 }, height: 28)
    }

    /// Each as wide as its words need; what is left over is shared.
    var places: [NSRect] {
        let need = (0..<segmentCount).map { ceil(written($0).size().width) + 20 }
        let extra = segmentCount == 0 ? 0 : (bounds.width - 4 - need.reduce(0, +)) / CGFloat(segmentCount)
        var x: CGFloat = 2
        return need.map { w in
            defer { x += w + extra }
            return NSRect(x: x, y: 2, width: w + extra, height: bounds.height - 4)
        }
    }

    /// The key of each part, said where the mouse rests on it.
    private(set) var keys: [String?] = []
    func label(_ keys: [String?]) {
        guard keys != self.keys else { return }
        self.keys = keys
        updateTrackingAreas()
    }

    func tip(_ i: Int) -> String? { keys.indices.contains(i) ? keys[i].map { "\(label(forSegment: i) ?? "") (\($0))" } : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeAllToolTips()
        for (i, r) in places.enumerated() where tip(i) != nil { addToolTip(r, owner: self, userData: nil) }
    }

    @objc func view(_ v: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        places.firstIndex { $0.contains(point) }.flatMap(tip) ?? ""
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard isEnabled, let i = places.firstIndex(where: { p.x < $0.maxX }), i != selectedSegment else { return }
        selectedSegment = i
        sendAction(action, to: target)
    }

    override func draw(_ dirty: NSRect) {
        tray.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius + 1, yRadius: Theme.controlRadius + 1).fill()
        for (i, r) in places.enumerated() {
            if i == selectedSegment {
                (isEnabled ? Theme.controlHover : Theme.control).setFill()
                NSBezierPath(roundedRect: r, xRadius: Theme.controlRadius - 1, yRadius: Theme.controlRadius - 1).fill()
            }
            let s = written(i), size = s.size()
            s.draw(with: NSRect(x: r.minX + max(2, (r.width - size.width) / 2), y: ((bounds.height - size.height) / 2).rounded(), width: r.width - 4, height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        if places.indices.contains(selectedSegment) { FocusRing.draw(on: self, in: places[selectedSegment], radius: Theme.controlRadius - 1) }
    }
}

/// The room around the text of a field.
private final class FieldCell: NSTextFieldCell {
    private func inner(_ r: NSRect) -> NSRect {
        let h = wraps ? r.height - 8 : min(r.height, ceil((font ?? Theme.body).boundingRectForFont.height) + 1)
        return NSRect(x: r.minX + 6, y: wraps ? r.minY + 4 : r.minY + ((r.height - h) / 2).rounded(.up) + 0.5, width: r.width - 12, height: h)
    }

    override func drawingRect(forBounds r: NSRect) -> NSRect { super.drawingRect(forBounds: inner(r)) }
    override func edit(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: inner(r), in: v, editor: editor, delegate: delegate, event: event)
    }
    override func select(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: inner(r), in: v, editor: editor, delegate: delegate, start: start, length: length)
    }
    override func cellSize(forBounds r: NSRect) -> NSSize {
        let s = super.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(0, r.width - 12), height: 10_000))
        return NSSize(width: s.width + 12, height: wraps ? s.height + 8 : 26)
    }
}

/// A text field: dark, round, amber while it is typed in.
class SoftField: NSTextField, Hovering, EdgeInLayer {
    var hovered = false { didSet { restyle() } }
    /// Looks like plain text until the mouse is over it.
    var shy = false { didSet { restyle() } }
    var isEditingText = false { didSet { restyle() } }

    override class var cellClass: AnyClass? {
        get { FieldCell.self }
        set {}
    }

    override init(frame: NSRect) { super.init(frame: frame); setUp() }
    required init?(coder: NSCoder) { fatalError() }

    private func setUp() {
        wantsLayer = true
        isBezeled = false
        isBordered = false
        isEditable = true
        isSelectable = true
        drawsBackground = false
        focusRingType = .none
        font = Theme.body
        textColor = Theme.text
        cell?.isScrollable = true
        cell?.usesSingleLineMode = true
        layer?.cornerRadius = Theme.controlRadius - 1
        layer?.cornerCurve = .continuous
        restyle()
    }

    @objc func restyle() {
        let lit = FocusRing.isLit(self, typing: isEditingText), shy = shy && !isEditingText
        layer?.backgroundColor = (lit ? Theme.ground : hovered && isEnabled ? Theme.controlHover : shy ? .clear : Theme.control).cgColor
        layer?.borderWidth = lit ? FocusRing.width : (shy ? 0 : Accessibility.hairlineWidth)
        layer?.borderColor = (lit ? Theme.you : Accessibility.hairline).cgColor
    }

    override var isEnabled: Bool { didSet { restyle() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); FocusRing.follow(self, #selector(restyle)); restyle() }

    override var intrinsicContentSize: NSSize {
        let s = super.intrinsicContentSize
        return NSSize(width: s.width, height: max(26, s.height))
    }

    /// So a label beside it sits on the same line as the first line of its text.
    override var firstBaselineOffsetFromTop: CGFloat { (cell?.wraps == true ? 4 : 5) + (font ?? Theme.body).ascender }

    /// `NSTextField(string:)` puts the system's box back after it is made.
    override func viewWillMove(toSuperview v: NSView?) {
        super.viewWillMove(toSuperview: v)
        (isBezeled, isBordered, drawsBackground) = (false, false, false)
        cell?.font = font
    }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            isEditingText = true
            (currentEditor() as? NSTextView)?.insertionPointColor = Theme.you
        }
        return ok
    }
    /// AppKit ends editing when a field gets another size and starts it again:
    /// a panel laid out while someone types would set the half of a number.
    private(set) var isResizing = false
    override func setFrameSize(_ size: NSSize) {
        guard isEditingText, size != frame.size, let editor = currentEditor() else { return super.setFrameSize(size) }
        let text = editor.string, range = editor.selectedRange
        isResizing = true
        super.setFrameSize(size)
        isResizing = false
        guard let now = currentEditor() else { return }
        isEditingText = true
        now.string = text
        now.selectedRange = range
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        isResizing ? false : super.sendAction(action, to: target)
    }

    /// Return ends editing and starts it again at once, with the text selected.
    override func textDidEndEditing(_ n: Notification) { super.textDidEndEditing(n); isEditingText = currentEditor() != nil }

    /// What is typed cannot be read as the kind of value it holds.
    var refusesTyped: Bool { false }

    /// Return and Escape in it are done with typing, and the timeline has the keyboard again.
    var takesReturn: Bool { cell?.sendsActionOnEndEditing == true }

    /// Escape while typing.
    func giveUp() { abandon() }

    /// Stops typing without setting what was typed.
    func abandon() {
        abortEditing()
        isEditingText = false
    }
}

/// The value beside a slider. Click it to type one.
final class ValueField: SoftField {
    /// The slider it belongs to.
    private weak var slider: NSSlider?
    /// What typed text means as the slider's value.
    private var read: (String) -> Double? = { _ in nil }

    /// Ties it to `slider`: a typed value moves the slider and is set at once.
    func follow(_ slider: NSSlider, _ read: @escaping (String) -> Double? = ValueField.number) {
        self.slider = slider
        self.read = read
        shy = true
        alignment = .right
        font = Theme.digits(12)
        textColor = Theme.quiet
        toolTip = "Click to type a value"
        target = self
        action = #selector(typed)
        cell?.sendsActionOnEndEditing = true
        widthAnchor.constraint(equalToConstant: Theme.rowValue).isActive = true
    }

    /// The number at the start of what was typed, whatever unit follows it.
    nonisolated static func number(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-").trimmingCharacters(in: .whitespaces)
        return Double(t.prefix { "+-.0123456789".contains($0) })
    }

    override var refusesTyped: Bool { currentEditor().map { $0.string != before && read($0.string) == nil } ?? false }

    private var before = ""
    override func becomeFirstResponder() -> Bool {
        before = stringValue
        return super.becomeFirstResponder()
    }

    @objc private func typed() {
        guard let slider, stringValue != before else { return }
        guard let v = read(stringValue) else { stringValue = before; return }
        before = stringValue
        slider.doubleValue = min(slider.maxValue, max(slider.minValue, v))
        slider.sendAction(slider.action, to: slider.target)
    }
}
