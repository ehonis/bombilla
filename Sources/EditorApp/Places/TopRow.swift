import AppKit

/// Over every place: the project and its versions, what an agent did, and at
/// the right what belongs to the place. The empty parts of it move the window.
@MainActor
final class TopRow: NSView {
    let project = ProjectButton()
    private let versions: NSView
    private let places = NSStackView()

    init(versions: NSView, agent: NSView) {
        self.versions = versions
        super.init(frame: .zero)
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        places.spacing = 8
        let row = NSStackView(views: [project, versions, space, agent, places])
        row.spacing = 12
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        // The name is over the headings under it: 24 less the button's own room.
        cover(row, insets: .init(top: 0, left: 16, bottom: 0, right: 12))
        heightAnchor.constraint(equalToConstant: Theme.topRow).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(project name: String?) {
        project.name = name ?? "No project"
        versions.isHidden = name == nil
    }

    func show(actions: [NSView]) {
        guard places.arrangedSubviews != actions else { return }
        places.setViews(actions, in: .leading)
        places.isHidden = !offers || actions.isEmpty
    }

    /// What a place does to a project is not offered without one.
    var offers = true { didSet { places.isHidden = !offers || places.arrangedSubviews.isEmpty } }

    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) }
    }
}

/// The project's name, which opens what can be done with the project.
final class ProjectButton: NSButton, Hovering {
    var hovered = false { didSet { needsDisplay = true } }
    var name = "" { didSet { if name != oldValue { setAccessibilityLabel("Project: \(name)"); invalidateIntrinsicContentSize(); needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        toolTip = "The project: its name, picture and file"
        setContentCompressionResistancePriority(.init(400), for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill() }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    private var written: NSAttributedString { NSAttributedString(string: name, attributes: [.font: Theme.heading, .foregroundColor: Theme.text]) }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(written.size().width) + 34, height: 30) }

    override func draw(_ dirty: NSRect) {
        if hovered || isHighlighted {
            (isHighlighted ? Theme.controlHover : Theme.control).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill()
        }
        let s = written, h = s.size().height
        s.draw(with: NSRect(x: 8, y: ((bounds.height - h) / 2).rounded(), width: bounds.width - 32, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        guard let c = Theme.symbol("chevron.down", 9, Theme.quiet, .semibold) else { return }
        c.draw(in: NSRect(x: bounds.width - 10 - c.size.width, y: ((bounds.height - c.size.height) / 2 + 0.5).rounded(), width: c.size.width, height: c.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
