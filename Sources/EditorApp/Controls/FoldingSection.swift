import AppKit
import EditorKit

/// A part of an inspector that folds. Which are open is kept in the user's
/// settings. An amber dot marks one that holds changes, and then its reset
/// shows under the mouse.
@MainActor
final class FoldingSection: NSView {
    /// Where the open sections are kept; the app sets it before any panel is built.
    static var settings: UserSettingsStore?

    let storageKey: String
    let body = NSStackView()
    private let header: FoldingHeaderView
    private let divider = NSView()

    var isOpen: Bool {
        didSet {
            guard isOpen != oldValue else { return }
            try? Self.settings?.update { $0.openSections[storageKey] = isOpen }
            applyOpenState(animated: true)
            onToggle?(isOpen)
        }
    }

    var isDirty: Bool = false {
        didSet { header.isDirty = isDirty }
    }

    var onReset: (() -> Void)? {
        didSet { header.onReset = onReset }
    }

    var onToggle: ((Bool) -> Void)?

    init(key: String, title: String, symbol: String? = nil, defaultOpen: Bool = true, showDivider: Bool = true,
         trailing: NSView? = nil, onReset: (() -> Void)? = nil) {
        self.storageKey = key
        self.isOpen = Self.settings?.current.openSections[key] ?? defaultOpen
        self.header = FoldingHeaderView(title: title, symbol: symbol, trailing: trailing)
        self.onReset = onReset
        super.init(frame: .zero)

        divider.wantsLayer = true
        divider.layer?.backgroundColor = Theme.line.cgColor
        divider.isHidden = !showDivider

        header.identifier = .init("section." + key)
        header.isOpen = isOpen
        header.onReset = onReset
        header.onToggle = { [weak self] in self?.isOpen.toggle() }

        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        body.isHidden = !isOpen

        let stack = NSStackView(views: [divider, header, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(showDivider ? 6 : 0, after: divider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.heightAnchor.constraint(equalToConstant: showDivider ? 1 : 0),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ view: NSView) {
        body.addArrangedSubview(view)
    }

    /// Adds `view` as wide as the section.
    func addFull(_ view: NSView) {
        body.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    }

    private func applyOpenState(animated: Bool) {
        header.isOpen = isOpen
        let reduce = Accessibility.reduceMotion
        if animated && !reduce && window != nil {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.allowsImplicitAnimation = true
                body.animator().isHidden = !isOpen
            }
        } else {
            body.isHidden = !isOpen
        }
    }
}

/// Interactive disclosure header row for `FoldingSection`.
@MainActor
private final class FoldingHeaderView: NSView, Hovering, TakesKeys {
    private let titleText: String
    private let symbolName: String?
    private let resetButton: SoftButton

    var isOpen = true { didSet { needsDisplay = true; updateAccessibility() } }
    var isDirty = false { didSet { updateResetVisibility(); updateAccessibility(); needsDisplay = true } }
    var hovered = false { didSet { updateResetVisibility(); needsDisplay = true } }
    var onToggle: (() -> Void)?
    var onReset: (() -> Void)? { didSet { updateResetVisibility() } }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 26) }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    init(title: String, symbol: String?, trailing: NSView?) {
        self.titleText = title
        self.symbolName = symbol
        resetButton = SoftButton(image: Theme.symbol("arrow.counterclockwise", 10, .semibold, "Reset \(title)") ?? NSImage(), target: nil, action: nil)
        super.init(frame: .zero)
        resetButton.look = .bare
        resetButton.side = 20
        resetButton.toolTip = "Reset \(title.lowercased())"
        resetButton.target = self
        resetButton.action = #selector(resetPressed)
        resetButton.isHidden = true

        var rightViews: [NSView] = [resetButton]
        if let trailing { rightViews.append(trailing) }
        let right = NSStackView(views: rightViews)
        right.spacing = 6
        right.alignment = .centerY
        right.translatesAutoresizingMaskIntoConstraints = false
        addSubview(right)
        if trailing != nil {
            // Reserve the disclosure, title and changed dot even while Reset is hidden.
            let icon = symbol.flatMap { Theme.symbol($0, 12, Theme.quiet, .medium) }.map { $0.size.width + 6 } ?? 0
            let words = NSAttributedString(string: title, attributes: [.font: Theme.section])
            right.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16 + icon + ceil(words.size().width) + 14).isActive = true
            resetButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        NSLayoutConstraint.activate([
            right.trailingAnchor.constraint(equalTo: trailingAnchor),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 26),
        ])
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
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

    private func updateResetVisibility() {
        resetButton.isHidden = !(isDirty && onReset != nil && hovered)
    }

    private func updateAccessibility() {
        setAccessibilityLabel(titleText + (isDirty ? ", changed" : ""))
        setAccessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }

    override func draw(_ dirty: NSRect) {
        if hovered {
            Theme.raised.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }

        var x: CGFloat = 2
        if let chev = Theme.symbol(isOpen ? "chevron.down" : "chevron.right", 9, Theme.quiet, .semibold) {
            chev.draw(in: NSRect(x: x, y: (bounds.midY - chev.size.height / 2).rounded(), width: chev.size.width, height: chev.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 14
        }
        if let sym = symbolName, let img = Theme.symbol(sym, 12, Theme.quiet, .medium) {
            img.draw(in: NSRect(x: x, y: (bounds.midY - img.size.height / 2).rounded(), width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += img.size.width + 6
        }
        let s = NSAttributedString(string: titleText, attributes: [.font: Theme.section, .foregroundColor: Theme.text])
        let sz = s.size()
        s.draw(at: NSPoint(x: x, y: (bounds.midY - sz.height / 2).rounded()))
        x += ceil(sz.width) + 6

        if isDirty {
            Theme.you.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: bounds.midY - 2, width: 4, height: 4)).fill()
        }

        if ControlDraw.isFocused(self) {
            ControlDraw.focusRing(in: bounds, radius: 5)
        }
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        // Let clicks on trailing views or reset button pass through cleanly.
        for sub in subviews where sub.frame.contains(p) { return }
        window?.makeFirstResponder(self)
        onToggle?()
    }

    func takes(_ key: String) -> Bool { key == "space" || key == "return" }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 49 || e.keyCode == 36 { // Space or Return
            onToggle?()
            return
        }
        super.keyDown(with: e)
    }

    @objc private func resetPressed() { onReset?() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .disclosureTriangle }
    override func accessibilityPerformPress() -> Bool { onToggle?(); return true }
}
