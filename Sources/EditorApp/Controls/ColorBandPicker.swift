import AppKit
import EditorCore

/// Replaces the HSL text popup with 8 colored dots (Red through Magenta),
/// dots beneath modified bands, user-picked color chips with hover delete,
/// and an inline eyedropper button.
@MainActor
final class ColorBandPicker: NSControl, TakesKeys {
    enum Selection: Equatable {
        case band(HSLBand)
        case picked(EntityID)
    }

    var selection: Selection = .band(.red) { didSet { if selection != oldValue { needsDisplay = true } } }
    var modifiedBands: Set<HSLBand> = [] { didSet { if modifiedBands != oldValue { needsDisplay = true } } }
    var pickedColors: [PickedColor] = [] {
        didSet {
            if pickedColors != oldValue {
                if case .picked(let id) = selection, !pickedColors.contains(where: { $0.id == id }) {
                    selection = .band(.red)
                }
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
        }
    }

    var onSelect: ((Selection) -> Void)?
    var onPickFromScreen: (() -> Void)?
    var onRemovePicked: ((EntityID) -> Void)?

    private enum HitItem: Equatable {
        case band(HSLBand)
        case picked(EntityID)
        case removePicked(EntityID)
        case eyedropper
    }

    private var hovered: HitItem? { didSet { if hovered != oldValue { needsDisplay = true } } }

    private let dotSize: CGFloat = 20
    private let dotGap: CGFloat = 8
    private let rowHeight: CGFloat = 30

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    override var intrinsicContentSize: NSSize {
        let h = pickedColors.isEmpty ? rowHeight : rowHeight * 2 + 4
        return NSSize(width: NSView.noIntrinsicMetric, height: h)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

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

    // MARK: layout

    private func bandRect(index: Int) -> NSRect {
        let count = CGFloat(HSLBand.allCases.count)
        let extra = pickedColors.isEmpty ? CGFloat(1) : 0
        let totalItems = count + extra
        let avail = max(bounds.width, totalItems * dotSize + (totalItems - 1) * 4)
        let gap = min(10, max(4, (avail - totalItems * dotSize - 8) / max(1, totalItems - 1)))
        let x = 4 + CGFloat(index) * (dotSize + gap)
        return NSRect(x: x, y: 2, width: dotSize, height: dotSize)
    }

    private func pickedRect(index: Int) -> NSRect {
        NSRect(x: 4 + CGFloat(index) * (dotSize + 10), y: rowHeight + 4, width: dotSize, height: dotSize)
    }

    private func removeRect(for chip: NSRect) -> NSRect {
        NSRect(x: chip.maxX - 7, y: chip.minY - 4, width: 12, height: 12)
    }

    private func dropperRect() -> NSRect {
        if pickedColors.isEmpty {
            let last = bandRect(index: HSLBand.allCases.count - 1)
            return NSRect(x: min(bounds.width - 24, last.maxX + 10), y: 1, width: 22, height: 22)
        } else {
            let last = pickedRect(index: pickedColors.count - 1)
            return NSRect(x: last.maxX + 10, y: rowHeight + 3, width: 22, height: 22)
        }
    }

    private func hitTestItem(_ p: NSPoint) -> HitItem? {
        for (i, pc) in pickedColors.enumerated() {
            let r = pickedRect(index: i)
            if removeRect(for: r).insetBy(dx: -2, dy: -2).contains(p),
               (hovered == .picked(pc.id) || hovered == .removePicked(pc.id) || selection == .picked(pc.id)) {
                return .removePicked(pc.id)
            }
            if r.insetBy(dx: -2, dy: -2).contains(p) { return .picked(pc.id) }
        }
        if dropperRect().insetBy(dx: -2, dy: -2).contains(p) { return .eyedropper }
        for (i, band) in HSLBand.allCases.enumerated() {
            if bandRect(index: i).insetBy(dx: -2, dy: -2).contains(p) { return .band(band) }
        }
        return nil
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.4

        for (i, band) in HSLBand.allCases.enumerated() {
            let r = bandRect(index: i)
            let isSel = selection == .band(band)
            let isHov = hovered == .band(band) && isEnabled
            let color = ControlDraw.hueColor(band.hue, saturation: 0.88, brightness: 0.92)
            drawDot(color: color, in: r, selected: isSel, hovered: isHov, modified: modifiedBands.contains(band), alpha: alpha)
        }

        for (i, pc) in pickedColors.enumerated() {
            let r = pickedRect(index: i)
            let isSel = selection == .picked(pc.id)
            let isHov = (hovered == .picked(pc.id) || hovered == .removePicked(pc.id)) && isEnabled
            let rgb = pc.rgb ?? (0.8, 0.8, 0.8)
            let color = NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
            drawDot(color: color, in: r, selected: isSel, hovered: isHov, modified: !pc.adjust.isZero, alpha: alpha)

            if isHov || isSel {
                let xRect = removeRect(for: r)
                (hovered == .removePicked(pc.id) ? Theme.wrong : Theme.raised).setFill()
                NSBezierPath(ovalIn: xRect).fill()
                Theme.ground.setStroke()
                let ring = NSBezierPath(ovalIn: xRect)
                ring.lineWidth = 1
                ring.stroke()
                if let sym = Theme.symbol("xmark", 7, Theme.text, .bold) {
                    sym.draw(in: NSRect(x: xRect.midX - sym.size.width / 2, y: xRect.midY - sym.size.height / 2, width: sym.size.width, height: sym.size.height),
                             from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
                }
            }
        }

        // Eyedropper button
        let dr = dropperRect()
        let dropHov = hovered == .eyedropper && isEnabled
        (dropHov ? Theme.controlHover : Theme.control).withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: dr).fill()
        if let sym = Theme.symbol("eyedropper", 10, dropHov ? Theme.text : Theme.quiet, .medium) {
            sym.draw(in: NSRect(x: dr.midX - sym.size.width / 2, y: dr.midY - sym.size.height / 2, width: sym.size.width, height: sym.size.height),
                     from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        }

        if ControlDraw.isFocused(self) {
            ControlDraw.focusRing(in: bounds, radius: 6)
        }
    }

    private func drawDot(color: NSColor, in r: NSRect, selected: Bool, hovered: Bool, modified: Bool, alpha: CGFloat) {
        let inset: CGFloat = selected ? 2.5 : 1.5
        color.withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: inset, dy: inset)).fill()

        if selected {
            Theme.text.withAlphaComponent(alpha).setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 2
            ring.stroke()
        } else if hovered {
            Theme.quiet.withAlphaComponent(0.9 * alpha).setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
        }

        if modified {
            Theme.you.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - 2, y: r.maxY + 2.5, width: 4, height: 4)).fill()
        }
    }

    // MARK: mouse & keyboard

    override func mouseMoved(with e: NSEvent) {
        let item = hitTestItem(convert(e.locationInWindow, from: nil))
        hovered = item
        switch item {
        case .band(let b): toolTip = b.rawValue.capitalized
        case .picked(let id): toolTip = pickedColors.first(where: { $0.id == id }).map { "Picked \($0.color)" }
        case .removePicked: toolTip = "Remove picked color"
        case .eyedropper: toolTip = "Pick a color from the picture"
        case nil: toolTip = nil
        }
    }

    override func mouseExited(with e: NSEvent) { hovered = nil }

    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        if let item = hitTestItem(convert(e.locationInWindow, from: nil)) { press(item) }
    }

    private func press(_ item: HitItem) {
        switch item {
        case .band(let b): choose(.band(b))
        case .picked(let id): choose(.picked(id))
        case .removePicked(let id): onRemovePicked?(id)
        case .eyedropper: onPickFromScreen?()
        }
    }

    private func choose(_ s: Selection) {
        selection = s
        onSelect?(s)
    }

    private var allSelections: [Selection] {
        HSLBand.allCases.map(Selection.band) + pickedColors.map { .picked($0.id) }
    }

    private var pickedID: EntityID? { if case .picked(let id) = selection { id } else { nil } }

    func takes(_ key: String) -> Bool {
        isEnabled && (ControlKeys.isArrow(key, ["left", "right"]) || (key == "delete" || key == "forwarddelete") && pickedID != nil)
    }

    override func keyDown(with e: NSEvent) {
        guard isEnabled else { super.keyDown(with: e); return }
        switch e.keyCode {
        case 123: step(-1)
        case 124: step(1)
        case 51, 117:
            if let id = pickedID { onRemovePicked?(id) } else { super.keyDown(with: e) }
        default: super.keyDown(with: e)
        }
    }

    private func step(_ by: Int) {
        let items = allSelections
        guard let i = items.firstIndex(of: selection), items.indices.contains(i + by) else { return }
        choose(items[i + by])
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
    override func accessibilityLabel() -> String? { "Color band" }
    override func accessibilityChildren() -> [Any]? {
        func element(_ item: HitItem, _ name: String, _ r: NSRect, on: Bool? = nil) -> ChoiceElement {
            ChoiceElement.make(name, role: on == nil ? .button : .radioButton, selected: on == true, enabled: isEnabled, frame: r, in: self) { [weak self] in self?.press(item) }
        }
        var all = HSLBand.allCases.enumerated().map { i, b in
            element(.band(b), b.rawValue.capitalized + (modifiedBands.contains(b) ? ", changed" : ""), bandRect(index: i), on: selection == .band(b))
        }
        for (i, c) in pickedColors.enumerated() {
            all.append(element(.picked(c.id), "Picked \(c.color)", pickedRect(index: i), on: selection == .picked(c.id)))
            all.append(element(.removePicked(c.id), "Remove picked \(c.color)", removeRect(for: pickedRect(index: i))))
        }
        return all + [element(.eyedropper, "Pick a color from the picture", dropperRect())]
    }
    override func accessibilityPerformIncrement() -> Bool { guard isEnabled else { return false }; step(1); return true }
    override func accessibilityPerformDecrement() -> Bool { guard isEnabled else { return false }; step(-1); return true }
    override func accessibilityValue() -> Any? {
        switch selection {
        case .band(let b): return b.rawValue.capitalized
        case .picked(let id): return pickedColors.first(where: { $0.id == id }).map { "Picked \($0.color)" } ?? "Picked color"
        }
    }
}
