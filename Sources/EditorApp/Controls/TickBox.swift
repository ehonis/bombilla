import AppKit

/// The box that checks a file for import. Not a `Toggle`: that one turns something on
/// there and then, this one only counts a file in.
final class TickBox: NSButton, Hovering {
    /// The box, and around it the room for its ring, where a click counts too.
    static let box: CGFloat = 14, room: CGFloat = 3, side = box + 2 * room

    var hovered = false { didSet { needsDisplay = true } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    /// AppKit hands a press on a disabled button on to what is behind it: here the tile, which would
    /// select its file or open it.
    override func mouseDown(with e: NSEvent) { if isEnabled { super.mouseDown(with: e) } }

    override func draw(_ dirty: NSRect) {
        let on = state == .on, lit = hovered && isEnabled, r = bounds.insetBy(dx: Self.room, dy: Self.room)
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        let back: NSColor = on ? (isHighlighted ? Theme.you.blended(withFraction: 0.25, of: .black)! : lit ? Theme.you.blended(withFraction: 0.25, of: .white)! : Theme.you)
            : isHighlighted ? Theme.controlHover : lit ? Theme.control : Theme.ground
        back.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: r, xRadius: 3.5, yRadius: 3.5).fill()
        if on {
            if let check = Theme.symbol("checkmark", 9, Theme.onYou, .bold) {
                let size = check.size
                check.draw(in: NSRect(x: r.midX - size.width / 2, y: r.midY - size.height / 2, width: size.width, height: size.height),
                           from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            }
        } else {
            // Always with a line, unlike a button: an empty box has nothing else to show, and the
            // tile behind it gets lighter when it is selected.
            (Accessibility.increaseContrast ? Theme.text : lit ? Theme.quiet : Theme.sliderTrack).withAlphaComponent(alpha).setStroke()
            let line = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            line.lineWidth = 1
            line.stroke()
        }
        FocusRing.draw(on: self, radius: 3.5 + Self.room)
    }
}
