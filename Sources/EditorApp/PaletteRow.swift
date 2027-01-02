import AppKit

final class PaletteRow: NSButton, Hovering {
    private var choice: Palette.Choice?
    // AppKit tracks a press across refreshes that can reuse this row.
    private var pressed: (Palette.Choice, String)?
    var clickedChoice: Palette.Choice? {
        guard let (original, title) = pressed else { return choice }
        return original.title == title ? original : nil
    }

    override func mouseDown(with event: NSEvent) {
        pressed = choice.map { ($0, $0.title) }
        defer { pressed = nil }
        super.mouseDown(with: event)
    }

    private var selected = false
    var hovered = false { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    func show(_ choice: Palette.Choice, _ selected: Bool) {
        let words = [choice.title, choice.why ?? choice.group, choice.key].joined(separator: " ")
        if self.choice === choice, self.selected == selected, toolTip == words { return }
        self.choice = choice
        self.selected = selected
        isBordered = false
        setAccessibilityLabel(words)
        setAccessibilitySelected(selected)
        setAccessibilityEnabled(choice.why == nil)
        toolTip = words
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        guard let choice else { return }
        if selected || hovered {
            (selected ? Theme.control : Theme.raised).setFill()
            let path = NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius)
            path.fill()
            Accessibility.strokeControl(path)
        }
        let ink = choice.why != nil ? Theme.quiet : selected ? Theme.you : Theme.text
        func label(_ text: String, _ font: NSFont, _ color: NSColor, _ rect: CGRect) {
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
                .draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        let w = bounds.width, name = choice.title
        let key = NSAttributedString(string: choice.key, attributes: [.font: Theme.digits(13), .foregroundColor: ink])
        let k = min(124, ceil(key.size().width))
        let detail = choice.why ?? choice.group
        let detailWidth = min(232, ceil((detail as NSString).size(withAttributes: [.font: Theme.font(12)]).width) + 3)
        let x = w - 32 - max(65, k) - detailWidth
        label(name, Theme.font(14, .medium), ink, NSRect(x: 14, y: 13, width: x - 23, height: 19))
        label(detail, Theme.font(12), Theme.quiet, NSRect(x: x, y: 15, width: detailWidth, height: 16))
        key.draw(in: NSRect(x: w - 14 - k, y: 14, width: k, height: 18))
    }
}
