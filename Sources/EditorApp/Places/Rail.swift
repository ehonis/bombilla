import AppKit

/// Down the left edge of the window: the five places, and at its foot what
/// runs now, the agent, the history and the settings.
@MainActor
final class Rail: NSView {
    private let items: [RailItem]
    let foot = RailFoot()
    var onPick: ((PlaceName) -> Void)?
    private(set) var selected: PlaceName?
    private var hasProject = true
    private var cursor = PlaceName.plan

    func show(project: Bool, selected: PlaceName?) {
        guard hasProject != project || self.selected != selected else { return }
        hasProject = project
        self.selected = selected
        cursor = selected ?? .plan
        for v in items {
            v.on = v.place == selected
            v.enabled = project || v.place != .color
            v.ringed = focused && v.place == cursor
            v.updateTip()
        }
    }
    /// The arrow keys move through the places while it has the keyboard.
    private var focused = false { didSet { for v in items { v.ringed = focused && v.place == cursor } } }

    init() {
        items = PlaceName.allCases.map(RailItem.init)
        super.init(frame: .zero)
        let stack = NSStackView(views: items)
        stack.orientation = .vertical
        stack.spacing = 4
        for v in [stack, foot] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        for v in items { v.press = { [weak self] in self?.onPick?(v.place) } }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Theme.rail),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Theme.topRow), stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            foot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10), foot.centerXAnchor.constraint(equalTo: centerXAnchor),
            foot.topAnchor.constraint(greaterThanOrEqualTo: stack.bottomAnchor, constant: 8),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Places")
        setAccessibilityChildren(items + [foot])
        show(project: false, selected: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Beside a place's icon: cards without footage, posts that failed.
    func badge(_ p: PlaceName, _ n: Int, wrong: Bool = false) {
        guard let v = items.first(where: { $0.place == p }) else { return }
        (v.count, v.wrong) = (n, wrong)
    }

    /// The shortcuts as the menu has them now.
    func tips(_ key: (PlaceName) -> String) { for v in items { v.shortcut = key(v.place); v.updateTip() } }

    // MARK: keyboard

    // Reached with Tab. A click picks a place and leaves the keys with the timeline.
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func becomeFirstResponder() -> Bool { focused = true; return true }
    override func resignFirstResponder() -> Bool { focused = false; return true }

    /// Whether it took the key, asked before the shortcuts are.
    func take(_ key: String) -> Bool {
        let all = items.filter(\.enabled).map(\.place)
        let i = all.firstIndex(of: cursor) ?? 0
        switch key {
        case "up", "left": cursor = all[max(0, i - 1)]
        case "down", "right": cursor = all[min(all.count - 1, i + 1)]
        case "home": cursor = all[0]
        case "end": cursor = all[all.count - 1]
        case "return" where !hasProject, "space" where !hasProject: onPick?(cursor)
        default: return false
        }
        if hasProject { onPick?(cursor) }
        focused = true
        return true
    }

    override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
}

final class RailItem: NSView, Hovering {
    let place: PlaceName
    var press: () -> Void = {}
    var enabled = true { didSet { needsDisplay = true; setAccessibilityEnabled(enabled) } }
    var shortcut = ""
    func updateTip() {
        toolTip = enabled ? place.title + shortcut : "Open or start a film to use Color."
        setAccessibilityHelp(toolTip)
    }
    var on = false { didSet { if on != oldValue { needsDisplay = true; setAccessibilityValue(on) } } }
    var ringed = false { didSet { if ringed != oldValue { needsDisplay = true } } }
    var count = 0 { didSet { if count != oldValue { needsDisplay = true; name() } } }
    var wrong = false { didSet { if wrong != oldValue { needsDisplay = true } } }
    var hovered = false { didSet { needsDisplay = true } }

    init(_ p: PlaceName) {
        place = p
        super.init(frame: .zero)
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 52), widthAnchor.constraint(equalToConstant: Theme.rail - 8)])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(false)
        name()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func name() { setAccessibilityLabel(place.title + (count > 0 ? ", \(count)" : "")) }

    override var isFlipped: Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func mouseDown(with e: NSEvent) { if enabled { press() } }
    override func accessibilityPerformPress() -> Bool { guard enabled else { return false }; press(); return true }

    override func draw(_ dirty: NSRect) {
        let square = NSRect(x: (bounds.width - 48) / 2, y: 2, width: 48, height: 48), shape = NSBezierPath(roundedRect: square, xRadius: 10, yRadius: 10)
        if on || hovered && enabled {
            (on ? Theme.control : Theme.pane).setFill()
            shape.fill()
        }
        if ringed, window?.isKeyWindow == true {
            FocusRing.color.setStroke()
            shape.lineWidth = FocusRing.width
            shape.stroke()
        }
        let ink = !enabled ? Theme.faint : on || hovered ? Theme.text : Theme.quiet
        if let i = Theme.symbol(place.symbol, 17, ink) {
            i.draw(in: NSRect(x: ((bounds.width - i.size.width) / 2).rounded(), y: (20 - i.size.height / 2).rounded(), width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let s = NSAttributedString(string: place.title, attributes: [.font: Theme.font(10, .medium), .foregroundColor: ink])
        s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: 33))
        guard count > 0 else { return }
        let n = NSAttributedString(string: "\(count)", attributes: [.font: Theme.digits(10, .semibold), .foregroundColor: wrong ? Theme.onMain : Theme.text])
        let w = max(15, n.size().width + 8), r = NSRect(x: square.maxX - w + 3, y: 0, width: w, height: 15), pill = NSBezierPath(roundedRect: r, xRadius: 7.5, yRadius: 7.5)
        (wrong ? Theme.wrong : Theme.controlHover).setFill()
        pill.fill()
        Theme.ground.setStroke()
        pill.lineWidth = 1.5
        pill.stroke()
        n.draw(at: NSPoint(x: r.midX - n.size().width / 2, y: r.midY - n.size().height / 2))
    }
}
