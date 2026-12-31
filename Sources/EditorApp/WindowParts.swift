import AppKit
import EditorCore
import EditorKit

/// The top of the window: the project, its versions, what an agent did and
/// the way out (Export). It stands where the title bar was, so the empty
/// parts of it move the window.
@MainActor
final class TopBar: NSView {
    let name = NSTextField(labelWithString: "")
    let export = SoftButton(title: "Export", target: nil, action: nil)
    let row = NSStackView()

    init(versions: NSView, agent: NSView) {
        super.init(frame: .zero)
        name.font = Theme.font(13, .semibold)
        name.textColor = Theme.text
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        export.look = .main
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        row.setViews([name, versions, space, agent, export], in: .leading)
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        middle = row.centerYAnchor.constraint(equalTo: topAnchor, constant: 21)
        lead = row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 92)
        NSLayoutConstraint.activate([lead, row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.gap - 2),
                                     middle, heightAnchor.constraint(equalToConstant: 44)])
    }

    required init?(coder: NSCoder) { fatalError() }

    private var lead: NSLayoutConstraint!
    private var middle: NSLayoutConstraint!

    /// The height of the system's title bar, whose buttons share this line.
    var titleBar: CGFloat = 42 { didSet { middle.constant = min(22, max(18, titleBar / 2)) } }

    /// Full screen has no window buttons to leave room for.
    var fullScreen = false { didSet { lead.constant = fullScreen ? 18 : 92 } }

    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) }
    }
}

/// The panels down the right edge: an icon and a word each.
@MainActor
final class Rail: NSView {
    static let width: CGFloat = 64
    private var items: [RailItem] = []
    var onPick: ((Int) -> Void)?
    var selected = -1 { didSet { for (i, v) in items.enumerated() { v.on = i == selected } } }

    init(_ parts: [(title: String, symbol: String)]) {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 4
        for (i, p) in parts.enumerated() {
            let v = RailItem(p.title, p.symbol) { [weak self] in self?.onPick?(i) }
            items.append(v)
            stack.addArrangedSubview(v)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: topAnchor), stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                                     stack.trailingAnchor.constraint(equalTo: trailingAnchor), widthAnchor.constraint(equalToConstant: Self.width)])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A count on a panel's icon: comments waiting, cards missing.
    func badge(_ i: Int, _ n: Int) { if items.indices.contains(i) { items[i].count = n } }
}

private final class RailItem: NSView, Hovering {
    let title: String, symbol: String, press: () -> Void
    var on = false { didSet { if on != oldValue { needsDisplay = true; setAccessibilityValue(on) } } }
    var count = 0 { didSet { if count != oldValue { needsDisplay = true } } }
    var hovered = false { didSet { needsDisplay = true } }

    init(_ title: String, _ symbol: String, _ press: @escaping () -> Void) {
        (self.title, self.symbol, self.press) = (title, symbol, press)
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 54).isActive = true
        widthAnchor.constraint(equalToConstant: Rail.width - 4).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func mouseDown(with e: NSEvent) { press() }
    override func accessibilityPerformPress() -> Bool { press(); return true }

    override func draw(_ dirty: NSRect) {
        if on || hovered {
            (on ? Theme.control : Theme.pane).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        }
        let ink = on ? Theme.you : hovered ? Theme.text : Theme.quiet
        if let i = Theme.symbol(symbol, 17, ink) {
            i.draw(in: NSRect(x: ((bounds.width - i.size.width) / 2).rounded(), y: (20 - i.size.height / 2).rounded(), width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let s = NSAttributedString(string: title, attributes: [.font: Theme.font(11, .medium), .foregroundColor: on ? Theme.text : ink])
        s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: 34))
        guard count > 0 else { return }
        let n = NSAttributedString(string: "\(count)", attributes: [.font: Theme.digits(10, .bold), .foregroundColor: Theme.onYou])
        let w = max(16, n.size().width + 8), r = NSRect(x: bounds.midX + 6, y: 4, width: w, height: 16)
        Theme.you.setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        n.draw(at: NSPoint(x: r.midX - n.size().width / 2, y: r.midY - n.size().height / 2))
    }
}

/// Play: the one round amber thing in the window.
@MainActor
final class PlayButton: NSButton, Hovering {
    var hovered = false { didSet { needsDisplay = true } }
    var playing = false { didSet { if playing != oldValue { needsDisplay = true; setAccessibilityLabel(playing ? "Pause" : "Play") } } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var intrinsicContentSize: NSSize { NSSize(width: 42, height: 42) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: isHighlighted ? 2.5 : hovered ? 0 : 1, dy: isHighlighted ? 2.5 : hovered ? 0 : 1)
        (hovered ? Theme.you.blended(withFraction: 0.18, of: .white)! : Theme.you).setFill()
        NSBezierPath(ovalIn: r).fill()
        guard let i = Theme.symbol(playing ? "pause.fill" : "play.fill", 17, Theme.onYou, .bold) else { return }
        // A triangle looks centered a little to the right of its box.
        i.draw(in: NSRect(x: bounds.midX - i.size.width / 2 + (playing ? 0 : 1.5), y: bounds.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// What just happened, over the picture for a moment.
@MainActor
final class Toast: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.ground.withAlphaComponent(0.92).cgColor
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        label.font = Theme.font(12, .medium)
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 3
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                                     label.topAnchor.constraint(equalTo: topAnchor, constant: 8), label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)])
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks go through to the picture.
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            if !text.isEmpty { label.stringValue = text.capitalizedFirst }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.18; animator().alphaValue = text.isEmpty ? 0 : 1 }
        }
    }
}

/// What people do most on the timeline, as buttons over it, and its zoom.
@MainActor
final class TimelineBar: NSView {
    weak var owner: MainWindowController?
    let zoom = CommitSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    let landing = LandingSwitch(), magnet = SoftButton()
    private var tools: [ObjectIdentifier: (String, JSONValue?)] = [:]
    /// Snapping as the button shows it.
    private var caught: Bool?

    init() {
        super.init(frame: .zero)
        func b(_ symbol: String, _ tip: String, _ tool: String, _ args: [String: JSONValue]? = nil) -> SoftButton {
            let b = SoftButton(image: Theme.symbol(symbol, 14, .medium, tip)!, target: self, action: #selector(pressed(_:)))
            b.look = .bare
            b.side = 30
            b.toolTip = tip
            tools[ObjectIdentifier(b)] = (tool, args.map { .object($0) })
            return b
        }
        func space(_ w: CGFloat) -> NSView {
            let v = NSView()
            v.widthAnchor.constraint(equalToConstant: w).isActive = true
            return v
        }
        let head = JSONValue.string("$playhead"), picked = JSONValue.string("$selection")
        zoom.target = self
        zoom.action = #selector(zoomed)
        zoom.widthAnchor.constraint(equalToConstant: 110).isActive = true
        zoom.toolTip = "How close the timeline is"
        let stretch = NSView()
        stretch.setContentHuggingPriority(.init(1), for: .horizontal)
        landing.onPick = { [weak self] m in self?.owner?.runBinding(tool: "ui.landing", args: .object(["mode": .string(m.rawValue)])) }
        magnet.look = .bare
        magnet.side = 30
        magnet.setButtonType(.pushOnPushOff)
        magnet.target = self
        magnet.action = #selector(magnetPressed)
        let row = NSStackView(views: [
            b("arrow.uturn.backward", "Undo (⌘Z)", "history.undo", ["whole": .bool(true)]), b("arrow.uturn.forward", "Redo (⇧⌘Z)", "history.redo", ["whole": .bool(true)]), space(10),
            b("scissors", "Split at the playhead (⌘B)", "timeline.split", ["time": head, "tracks": .string("$selectedTracks")]),
            b("arrow.left.to.line", "Cut away what is before the playhead (Q)", "timeline.deleteToEdge", ["time": head, "side": .string("left")]),
            b("arrow.right.to.line", "Cut away what is after the playhead (W)", "timeline.deleteToEdge", ["time": head, "side": .string("right")]),
            b("trash", "Delete the selected clips (⌫)", "clip.remove", ["ids": picked]), space(10),
            b("bookmark", "Marker at the playhead (M)", "marker.add", ["time": head]), b("text.bubble", "Comment at the playhead (⇧M)", "ui.comment"),
            b("mic", "Record your voice at the playhead (R)", "audio.record", ["action": .string("toggle")]),
            stretch, landing, space(4), magnet, space(10),
            b("minus.magnifyingglass", "Zoom out (⌘−)", "ui.zoom", ["to": .string("out")]), zoom, b("plus.magnifyingglass", "Zoom in (⌘=)", "ui.zoom", ["to": .string("in")]),
            b("arrow.left.and.right", "Show the whole film (⇧Z)", "ui.zoom", ["to": .string("fit")])])
        row.spacing = 2
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                                     row.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: 40)])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed(_ b: NSButton) {
        guard let (tool, args) = tools[ObjectIdentifier(b)] else { return }
        owner?.runBinding(tool: tool, args: args)
    }

    @objc private func magnetPressed() { owner?.runBinding(tool: "ui.snap", args: .object(["on": .bool(magnet.state == .on)])) }

    /// What a drag does now, and the keys that change it.
    func show(_ mode: Landing.Mode, snapping: Bool, keys: (landing: String, snap: String)) {
        landing.mode = mode
        landing.key = keys.landing
        let tip = (snapping ? "Clips catch on edges, markers and the playhead" : "Clips do not catch on edges") + "\(keys.snap).\nHold ⌃ while dragging to move freely"
        if magnet.toolTip != tip { magnet.toolTip = tip }
        guard caught != snapping else { return }
        caught = snapping
        magnet.state = snapping ? .on : .off
        // On, two ends meet at a line and the button is lit; off, they are apart.
        magnet.image = Theme.symbol(snapping ? "arrowtriangle.right.and.line.vertical.and.arrowtriangle.left" : "arrowtriangle.left.and.line.vertical.and.arrowtriangle.right", 13, .medium, "Snapping")
        magnet.look = snapping ? .plain : .bare
        magnet.contentTintColor = snapping ? Theme.you : nil
    }

    // Each step of the slider zooms by the same factor.
    private static let near = log(Double(TimelineView.maxPPS) / 4), far = log(0.5)

    @objc private func zoomed() {
        owner?.timeline.pixelsPerSecond = CGFloat(exp(Self.far + zoom.doubleValue * (Self.near - Self.far)))
    }

    func show(_ pps: CGFloat) {
        guard zoom.isFinal else { return }
        let v = min(1, max(0, (log(Double(pps)) - Self.far) / (Self.near - Self.far)))
        if abs(zoom.doubleValue - v) > 0.001 { zoom.doubleValue = v; zoom.needsDisplay = true }
    }
}

/// What the window shows before there is a project.
@MainActor
final class Welcome: NSView {
    var onNew: (() -> Void)?, onOpen: (() -> Void)?, onPick: ((String) -> Void)?
    private let list = NSStackView()
    private let recentTitle = NSTextField(labelWithString: "Recent")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.ground.cgColor
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true
        let title = NSTextField(labelWithString: "What are we cutting?")
        title.font = Theme.font(26, .semibold)
        title.textColor = Theme.text
        let new = SoftButton(title: "New project", target: self, action: #selector(newPressed)), open = SoftButton(title: "Open…", target: self, action: #selector(openPressed))
        new.look = .main
        let row = NSStackView(views: [new, open])
        row.spacing = 8
        recentTitle.font = Theme.font(12, .medium)
        recentTitle.textColor = Theme.faint
        list.orientation = .vertical
        list.spacing = 2
        let all = NSStackView(views: [icon, title, row, recentTitle, list])
        all.orientation = .vertical
        all.spacing = 10
        all.setCustomSpacing(20, after: title)
        all.setCustomSpacing(34, after: row)
        all.translatesAutoresizingMaskIntoConstraints = false
        addSubview(all)
        NSLayoutConstraint.activate([all.centerXAnchor.constraint(equalTo: centerXAnchor), all.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20)])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ recent: [String]) {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for p in recent.prefix(5) {
            let b = SoftButton(title: ((p as NSString).lastPathComponent as NSString).deletingPathExtension, target: self, action: #selector(picked(_:)))
            b.look = .bare
            b.contentTintColor = Theme.text
            b.identifier = .init(p)
            b.toolTip = p
            b.widthAnchor.constraint(equalToConstant: 280).isActive = true
            list.addArrangedSubview(b)
        }
        recentTitle.isHidden = recent.isEmpty
    }

    /// It covers the editor behind it, and drags the window.
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden ? nil : super.hitTest(point) ?? (frame.contains(point) ? self : nil) }
    override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }

    @objc private func newPressed() { onNew?() }
    @objc private func openPressed() { onOpen?() }
    @objc private func picked(_ b: NSButton) { onPick?(b.identifier?.rawValue ?? "") }
}
