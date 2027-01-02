import AppKit

/// Without the system's box its parts lose their places: the magnifier at the left, the
/// clear button at the right, and the text between them, all on one line.
private final class SearchCell: NSSearchFieldCell {
    private static let side: CGFloat = 26

    override func searchButtonRect(forBounds r: NSRect) -> NSRect { NSRect(x: r.minX, y: r.minY, width: Self.side, height: r.height) }
    override func cancelButtonRect(forBounds r: NSRect) -> NSRect { NSRect(x: r.maxX - Self.side, y: r.minY, width: Self.side, height: r.height) }
    override func searchTextRect(forBounds r: NSRect) -> NSRect {
        let h = min(r.height, ceil((font ?? Theme.body).boundingRectForFont.height) + 1)
        return NSRect(x: r.minX + Self.side, y: r.minY + ((r.height - h) / 2).rounded(.up) + 0.5, width: max(0, r.width - 2 * Self.side), height: h)
    }

    override func drawingRect(forBounds r: NSRect) -> NSRect { searchTextRect(forBounds: r) }
    override func edit(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: searchTextRect(forBounds: r), in: v, editor: editor, delegate: delegate, event: event)
    }
    override func select(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: searchTextRect(forBounds: r), in: v, editor: editor, delegate: delegate, start: start, length: length)
    }
}

/// A field to look for something: shaped like every other field here, amber
/// while it is typed in. It stays an `NSSearchField`, so ⌘F, Escape, the clear
/// button and VoiceOver work as on any Mac.
final class SoftSearchField: NSSearchField, Hovering, EdgeInLayer {
    var hovered = false { didSet { restyle() } }
    private(set) var isEditingText = false { didSet { restyle() } }

    override init(frame: NSRect) { super.init(frame: frame); setUp() }
    required init?(coder: NSCoder) { fatalError() }

    override class var cellClass: AnyClass? {
        get { SearchCell.self }
        set {}
    }

    private func setUp() {
        wantsLayer = true
        isBordered = false
        isBezeled = false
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

    override var placeholderString: String? {
        get { placeholderAttributedString?.string }
        // The system's own gray is too faint on a field this dark.
        set { placeholderAttributedString = newValue.map { NSAttributedString(string: $0, attributes: [.font: Theme.body, .foregroundColor: Theme.quiet]) } }
    }

    @objc func restyle() {
        let lit = FocusRing.isLit(self, typing: isEditingText)
        layer?.backgroundColor = (lit ? Theme.ground : hovered && isEnabled ? Theme.controlHover : Theme.control).cgColor
        layer?.borderWidth = lit ? FocusRing.width : Accessibility.hairlineWidth
        layer?.borderColor = (lit ? Theme.you : Accessibility.hairline).cgColor
    }

    override var isEnabled: Bool { didSet { restyle() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); FocusRing.follow(self, #selector(restyle)); restyle() }

    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width, height: 26) }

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

    /// Return ends editing and starts it again at once.
    override func textDidEndEditing(_ n: Notification) { super.textDidEndEditing(n); isEditingText = currentEditor() != nil }
}
