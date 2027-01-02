import AppKit
import EditorCore
import EditorKit

/// Play: the one round amber thing in the window.
@MainActor
final class PlayButton: NSButton, Hovering {
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    var hovered = false { didSet { needsDisplay = true } }
    var playing = false { didSet { if playing != oldValue { needsDisplay = true; setAccessibilityLabel(playing ? "Pause" : "Play") } } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var intrinsicContentSize: NSSize { NSSize(width: 42, height: 42) }
    override var focusRingType: NSFocusRingType { get { .none } set {} }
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
        FocusRing.draw(on: self, oval: true, onAccent: true)
    }
}

/// What just happened, over the picture for a moment.
@MainActor
final class Toast: NSView {
    private let label = NSTextField(labelWithString: "")
    private let press = SoftButton(title: "", target: nil, action: nil)
    /// Something to do about it.
    var button: (String, () -> Void)? { didSet { press.title = button?.0 ?? ""; press.isHidden = button == nil; row.edgeInsets.right = button == nil ? 14 : 10 } }
    private let row = NSStackView()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.raised.cgColor
        layer?.cornerRadius = Theme.cardRadius
        layer?.cornerCurve = .continuous
        label.font = Theme.font(12, .medium)
        label.textColor = Theme.text
        label.lineBreakMode = .byTruncatingTail
        // The longest line of `PlainWords` beside a button, in the smallest window.
        label.maximumNumberOfLines = 6
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        press.isHidden = true
        press.target = self
        press.action = #selector(pressed)
        [label, press].forEach(row.addArrangedSubview)
        row.spacing = 12
        row.edgeInsets = .init(top: 8, left: 14, bottom: 8, right: 14)
        cover(row)
        // A row does not keep its padding around what is taller than the button.
        NSLayoutConstraint.activate([label.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8), label.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)])
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    /// All of the text can be read, with room around it.
    var isWhole: Bool {
        let needs = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000)).height ?? 0
        let lines = label.attributedStringValue.boundingRect(with: NSSize(width: label.bounds.width - 4, height: 10_000), options: [.usesLineFragmentOrigin]).height
        return max(needs, lines) <= label.frame.height + 1 && label.frame.minY >= 8 && label.frame.maxY <= bounds.height - 8
    }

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
            if !text.isEmpty {
                label.stringValue = text.capitalizedFirst
                Accessibility.announce(label.stringValue, in: window)
            }
            layer?.borderWidth = Accessibility.hairlineWidth
            layer?.borderColor = Accessibility.hairline.cgColor
            Accessibility.animate(0.18) { _ in self.animator().alphaValue = text.isEmpty ? 0 : 1 }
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
    private let row = NSStackView()
    private var zoomWidth: NSLayoutConstraint?
    let insert = SoftButton()
    let follow = SoftButton()
    /// Titles, sounds and markers go with their shot.
    let along = SoftButton()
    /// Snapping as the button shows it.
    private var caught: Bool?
    private var tipButtons: [(button: SoftButton, label: String, tool: String, args: JSONValue?)] = []
    private(set) var undoButton: SoftButton!
    private(set) var redoButton: SoftButton!

    init() {
        super.init(frame: .zero)
        func b(_ symbol: String, _ label: String, _ tool: String, _ args: [String: JSONValue]? = nil) -> SoftButton {
            let argValue = args.map { JSONValue.object($0) }
            let b = SoftButton(image: Theme.symbol(symbol, 14, .medium, label)!, target: self, action: #selector(pressed(_:)))
            b.look = .bare
            b.side = 30
            b.toolTip = label
            tools[ObjectIdentifier(b)] = (tool, argValue)
            tipButtons.append((b, label, tool, argValue))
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
        let zoomWidth = zoom.widthAnchor.constraint(equalToConstant: 110)
        zoomWidth.priority = .defaultHigh
        zoomWidth.isActive = true
        zoom.widthAnchor.constraint(greaterThanOrEqualToConstant: 62).isActive = true
        self.zoomWidth = zoomWidth
        zoom.toolTip = "How close the timeline is"
        zoom.isView = true
        let stretch = NSView()
        stretch.setContentHuggingPriority(.init(1), for: .horizontal)
        landing.onChoose = { [weak self] m in self?.owner?.runBinding(tool: "ui.landing", args: .object(["mode": .string(m)])) }
        hands.onChoose = { [weak self] t in self?.owner?.runBinding(tool: "ui.tool", args: .object(["tool": .string(t)])) }
        magnet.look = .bare
        magnet.side = 30
        magnet.setButtonType(.pushOnPushOff)
        magnet.target = self
        magnet.action = #selector(magnetPressed)
        along.image = Theme.symbol("link", 14, .medium, "Titles, sounds and markers move with their shot")
        along.side = 30
        along.setButtonType(.pushOnPushOff)
        along.target = self
        along.action = #selector(alongPressed)
        follow.image = Theme.symbol("play.rectangle", 15, .medium, "Follow playhead")
        follow.imagePosition = .imageLeading
        follow.title = "Follow playhead"
        follow.setAccessibilityLabel("Follow playhead")
        follow.side = 30
        follow.setButtonType(.pushOnPushOff)
        follow.target = self
        follow.action = #selector(followPressed)
        tipButtons.append((follow, "Follow playhead: the view goes along while the film plays. Scroll away to pause it", "ui.followPlayhead", nil))
        insert.title = "T⌄"
        insert.side = 28
        insert.look = .bare
        insert.setAccessibilityLabel("Insert text or a shape")
        insert.toolTip = "Insert text or a shape"
        insert.target = self
        insert.action = #selector(insertPressed)
        undoButton = b("arrow.uturn.backward", "Undo", "history.undo", ["whole": .bool(true)])
        redoButton = b("arrow.uturn.forward", "Redo", "history.redo", ["whole": .bool(true)])
        row.setViews([
            undoButton, redoButton, space(8),
            hands, space(8),
            b("square.and.line.vertical.and.square", "Split at the playhead", "ui.split"),
            b("rectangle.righthalf.inset.filled.arrow.right", "Delete the clip's start, up to the playhead", "timeline.deleteToEdge", ["time": head, "side": .string("left")]),
            b("rectangle.lefthalf.inset.filled.arrow.left", "Delete the clip's end, from the playhead", "timeline.deleteToEdge", ["time": head, "side": .string("right")]),
            b("trash", "Delete the selected clips, or the marked range", "clip.remove", ["ids": picked]), insert,
            b("flag", "Marker at the playhead", "marker.add", ["time": head]), b("text.bubble", "Comment at the playhead", "ui.comment"),
            b("mic", "Record your voice at the playhead", "audio.record", ["action": .string("toggle")]),
            stretch, landing, space(4), magnet, along, space(4), follow, space(4),
            b("minus.magnifyingglass", "Zoom out", "ui.zoom", ["to": .string("out")]), zoom, b("plus.magnifyingglass", "Zoom in", "ui.zoom", ["to": .string("in")]),
            b("arrow.left.and.right", "Show the whole film", "ui.zoom", ["to": .string("fit")])], in: .leading)
        row.spacing = 2
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                                     row.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: 40)])
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshTooltips(
        resolve: (String, String, JSONValue?) -> String,
        undo: (title: String, enabled: Bool),
        redo: (title: String, enabled: Bool)
    ) {
        for item in tipButtons {
            if item.button === undoButton {
                item.button.toolTip = resolve(undo.title, item.tool, item.args)
                item.button.isEnabled = undo.enabled
                item.button.setAccessibilityLabel(undo.title)
            } else if item.button === redoButton {
                item.button.toolTip = resolve(redo.title, item.tool, item.args)
                item.button.isEnabled = redo.enabled
                item.button.setAccessibilityLabel(redo.title)
            } else {
                item.button.toolTip = resolve(item.label, item.tool, item.args)
            }
        }
    }

    func insertMenu() -> NSMenu {
        let menu = NSMenu()
        for item in NSApp.mainMenu?.item(withTitle: "Insert")?.submenu?.items ?? [] where item.action == #selector(AppDelegate.insertLayer(_:)) {
            if let copy = item.copy() as? NSMenuItem { menu.addItem(copy) }
        }
        return menu
    }

    @objc private func insertPressed() {
        insertMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: insert.bounds.maxY), in: insert)
    }

    @objc private func pressed(_ b: NSButton) {
        guard let (tool, args) = tools[ObjectIdentifier(b)] else { return }
        owner?.runBinding(tool: tool, args: args)
    }

    @objc private func followPressed() { owner?.runBinding(tool: "ui.followPlayhead", args: .object(["on": .bool(follow.state == .on)])) }

    /// Measure the window itself. The bar's fitting width can hold the
    /// content view wider than the frame until the gaps shrink.
    func fit(windowWidth: CGFloat) {
        let tight = windowWidth < 980
        let spacing: CGFloat = tight ? 0 : 2
        if row.spacing != spacing {
            row.spacing = spacing
            for b in tipButtons.map(\.button) + [magnet, along] where b !== follow { b.side = tight ? 27 : 30 }
            // What it would like to have counts more than the window's size.
            zoomWidth?.constant = tight ? 62 : 110
        }
        // "Follow" alone could also be about titles and their shots: whole words or only the symbol.
        let side: CGFloat? = windowWidth >= 1160 ? nil : tight ? 27 : 30
        if follow.side != side { follow.side = side }
    }

    func showFollow(_ on: Bool) {
        let state: NSControl.StateValue = on ? .on : .off
        if follow.state != state { follow.state = state }
        light(follow, on)
    }

    @objc private func magnetPressed() { owner?.runBinding(tool: "ui.snap", args: .object(["on": .bool(magnet.state == .on)])) }

    @objc private func alongPressed() { owner?.runBinding(tool: "ui.follow", args: .object(["on": .bool(along.state == .on)])) }

    func showAlong(_ on: Bool, key: String) {
        along.state = on ? .on : .off
        light(along, on)
        along.toolTip = (on ? "Move with shots: titles, sounds and markers go with their shot. Music stays" : "Move with shots is off: titles, sounds and markers stay when their shot moves") + key
    }

    /// What is switched on is a filled button, as Make room beside it. Amber is for what is picked.
    private func light(_ b: SoftButton, _ on: Bool) {
        let tint = on ? Theme.text : Theme.quiet
        if b.contentTintColor != tint { (b.look, b.contentTintColor) = (on ? .plain : .bare, tint) }
    }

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
        // On, two ends meet at a line and the button is filled; off, they are apart.
        magnet.image = Theme.symbol(snapping ? "arrowtriangle.right.and.line.vertical.and.arrowtriangle.left" : "arrowtriangle.left.and.line.vertical.and.arrowtriangle.right", 13, .medium, "Snapping")
        light(magnet, snapping)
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
