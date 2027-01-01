import AppKit

/// Over every place: the project and its versions, what an agent did, and at
/// the right what belongs to the place. The empty parts of it move the window.
@MainActor
final class TopRow: NSView {
    let project = ProjectButton()
    let search = SoftButton()
    private let versions: VersionTabs, agent: AgentPill
    private let places = NSStackView()
    private var nameWidth: NSLayoutConstraint!, agentWidth: NSLayoutConstraint!

    init(versions: VersionTabs, agent: AgentPill) {
        (self.versions, self.agent) = (versions, agent)
        super.init(frame: .zero)
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        places.spacing = 8
        search.image = Theme.symbol("magnifyingglass", 15, .medium, "Command palette")
        search.side = 28
        search.look = .bare
        search.allowsTab = true
        search.setAccessibilityLabel("Command palette")
        search.target = NSApp.delegate
        search.action = #selector(AppDelegate.showPalette(_:))
        let row = NSStackView(views: [project, versions, space, agent, search, places])
        row.spacing = 12
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        // The name is over the headings under it: 24 less the button's own room.
        cover(row, insets: .init(top: 0, left: 16, bottom: 0, right: 12))
        heightAnchor.constraint(equalToConstant: Theme.topRow).isActive = true
        agentWidth = agent.widthAnchor.constraint(equalToConstant: 0)
        agentWidth.priority = .init(496)
        agentWidth.isActive = true
        nameWidth = project.widthAnchor.constraint(equalToConstant: 0)
        nameWidth.priority = .init(495)
        nameWidth.isActive = true
    }

    /// How the room is shared: the name in full where the versions leave it, at least `leastName`
    /// of it where they do not; then the versions that fit, the current one always.
    static func share(_ room: CGFloat, name: CGFloat, versions: CGFloat, least: CGFloat) -> (name: CGFloat, versions: CGFloat) {
        if name + versions <= room { return (name, versions) }
        // Half for a long name, more when the versions need less.
        let forName = max(min(name, leastName), min(name, max(room / 2, room - versions)))
        let forVersions = max(least, room - forName)
        return (max(min(name, leastName), min(name, room - forVersions)), forVersions)
    }
    static let leastName: CGFloat = 120

    override func layout() {
        let own = project.intrinsicContentSize.width
        var room = bounds.width - 28 - 12 - search.intrinsicContentSize.width - 12
        for v in [agent, places] as [NSView] where !v.isHidden {
            // The agent's words are cut before the name is.
            let w = v === agent ? min(agent.width, max(240, bounds.width * 0.32)) : v.fittingSize.width
            if v === agent, agentWidth.constant != w { agentWidth.constant = w }
            room -= w + 12
        }
        if !versions.isHidden { room -= 12 }
        let s = Self.share(room, name: own, versions: versions.isHidden ? 0 : versions.width, least: versions.isHidden ? 0 : versions.leastWidth)
        if !versions.isHidden { versions.fit(s.versions) }
        if nameWidth.constant != s.name { nameWidth.constant = s.name }
        super.layout()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(project name: String?) {
        project.name = name ?? "No project"
        project.toolTip = name.map { $0 + ": the project's name, picture and file" } ?? "Open or make a project"
        needsLayout = true
        versions.isHidden = name == nil
    }

    func show(actions: [NSView]) {
        guard places.arrangedSubviews != actions else { return }
        places.setViews(actions, in: .leading)
        places.isHidden = !offers || actions.isEmpty
        needsLayout = true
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
        // The row says how wide it is.
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        setContentHuggingPriority(.init(1), for: .horizontal)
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
        // Cut in the middle: what tells two long names apart is often at their end.
        let s = NSMutableAttributedString(attributedString: written), h = s.size().height, cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingMiddle
        s.addAttribute(.paragraphStyle, value: cut, range: NSRange(location: 0, length: s.length))
        s.draw(in: NSRect(x: 8, y: ((bounds.height - h) / 2).rounded(), width: bounds.width - 32, height: h))
        guard let c = Theme.symbol("chevron.down", 9, Theme.quiet, .semibold) else { return }
        c.draw(in: NSRect(x: bounds.width - 10 - c.size.width, y: ((bounds.height - c.size.height) / 2 + 0.5).rounded(), width: c.size.width, height: c.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
