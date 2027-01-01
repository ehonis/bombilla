import AppKit
import EditorCore
import EditorKit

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
    private let press = SoftButton(title: "", target: nil, action: nil)
    /// Something to do about it.
    var button: (String, () -> Void)? { didSet { press.title = button?.0 ?? ""; press.isHidden = button == nil } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.raised.cgColor
        layer?.cornerRadius = Theme.cardRadius
        layer?.cornerCurve = .continuous
        label.font = Theme.font(12, .medium)
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 3
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        press.isHidden = true
        press.target = self
        press.action = #selector(pressed)
        let row = NSStackView(views: [label, press])
        row.spacing = 12
        cover(row, insets: .init(top: 8, left: 14, bottom: 8, right: 10))
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks go through to the picture, except on its button.
    override func hitTest(_ p: NSPoint) -> NSView? {
        guard !text.isEmpty, button != nil, let v = super.hitTest(p), v.isDescendant(of: press) else { return nil }
        return v
    }

    @objc private func pressed() {
        let act = button?.1
        text = ""
        act?()
    }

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
final class TimelineBar: NSView, HoldsControls {
    weak var owner: MainWindowController?
    let zoom = CommitSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    let landing = LandingSwitch(), hands = ToolSwitch(), magnet = SoftButton()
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
        landing.onChoose = { [weak self] m in self?.owner?.runBinding(tool: "ui.landing", args: .object(["mode": .string(m)])) }
        hands.onChoose = { [weak self] t in self?.owner?.runBinding(tool: "ui.tool", args: .object(["tool": .string(t)])) }
        magnet.look = .bare
        magnet.side = 30
        magnet.setButtonType(.pushOnPushOff)
        magnet.target = self
        magnet.action = #selector(magnetPressed)
        let row = NSStackView(views: [
            b("arrow.uturn.backward", "Undo (⌘Z)", "history.undo", ["whole": .bool(true)]), b("arrow.uturn.forward", "Redo (⇧⌘Z)", "history.redo", ["whole": .bool(true)]), space(8),
            hands, space(8),
            b("square.and.line.vertical.and.square", "Split at the playhead (⌘B)", "ui.split"),
            b("arrow.left.to.line", "Cut away what is before the playhead (Q)", "timeline.deleteToEdge", ["time": head, "side": .string("left")]),
            b("arrow.right.to.line", "Cut away what is after the playhead (W)", "timeline.deleteToEdge", ["time": head, "side": .string("right")]),
            b("trash", "Delete the selected clips, or the marked range (⌫)", "clip.remove", ["ids": picked]), space(10),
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

    /// What the mouse does, and the keys for it.
    func show(_ tool: HandTool, keys: [String]) {
        hands.value = tool.rawValue
        hands.keys = keys
    }

    /// What a drag does now, and the keys that change it.
    func show(_ mode: Landing.Mode, snapping: Bool, keys: (landing: String, snap: String)) {
        landing.mode = mode
        landing.keys = [keys.landing, keys.landing]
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

    func cancelDrags() { if PanelFocus.dropDrags(in: self) { zoomed() } }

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
