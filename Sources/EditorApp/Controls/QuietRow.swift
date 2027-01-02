import AppKit

/// A row picked in a list: a shade lighter, no system color. While the list has
/// the keyboard it has the ring that every control with the keyboard has.
final class QuietRow: NSTableRowView {
    override func drawSelection(in dirty: NSRect) {
        let box = bounds.insetBy(dx: 0, dy: 1), radius = Theme.controlRadius
        let shape = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        Theme.control.setFill()
        shape.fill()
        if isEmphasized { ControlDraw.focusRing(in: box, radius: radius - 1) } else { Accessibility.strokeControl(shape) }
    }

    /// A key's badge has the shade of this row: it turns dark to keep its shape.
    override var isSelected: Bool { didSet { caps() } }
    override func didAddSubview(_ v: NSView) { super.didAddSubview(v); caps() }
    private func caps() { for case let k as Keycap in allSubviews { k.isOnPicked = isSelected } }

    /// Its words keep their own colors.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}
