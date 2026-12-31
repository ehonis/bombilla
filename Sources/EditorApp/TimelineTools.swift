import AppKit
import EditorCore
import EditorKit

/// Placing files and layers from the library, and the settings of a drag.
extension MainWindowController {
    var timelineSettings: UserSettings.TimelineSettings { runtime.editor.settings.current.timeline }

    /// The tools behind the switch and the snapping button on the timeline's bar.
    func timelineTools() -> [Tool] {
        let w = AppBox(value: self)
        return [
            Tool("ui.landing", .manage, "What happens when the person drops a clip on others: makeRoom (they move aside) or overwrite (it cuts away what is under it). The switch on the timeline's bar. Without mode it changes to the other one. For your own edits use mode on clip.add and clip.move.", [
                Parameter("mode", .oneOf(Landing.Mode.allCases.map(\.rawValue)), "makeRoom or overwrite"),
            ]) { editor, args in
                let word = try args.string("mode"), mode = word.flatMap(Landing.Mode.init)
                if word != nil, mode == nil { throw EditorError.invalid("mode is makeRoom or overwrite", parameter: "mode") }
                try editor.settings.update { $0.timeline.landing = mode ?? $0.timeline.landing.other }
                return try await MainActor.run { w.value.dragSettingsChanged(); return try JSONValue(encoding: w.value.timelineSettings) }
            },
            Tool("ui.snap", .manage, "Turn snapping on the timeline on or off, as the button on the timeline's bar does: dragged clips and edges catch on other edges, markers and the playhead.", [
                Parameter("on", .boolean, "Omit to switch it"),
            ]) { editor, args in
                let on = try args.bool("on")
                try editor.settings.update { $0.timeline.snapping = on ?? !$0.timeline.snapping }
                return try await MainActor.run { w.value.dragSettingsChanged(); return try JSONValue(encoding: w.value.timelineSettings) }
            },
        ]
    }

    /// The bar shows what a drag does now, the other mode too while ⌘ is held in one.
    func dragSettingsChanged(updating: Bool = true) {
        if updating { timeline.settingsChanged() }
        timelineBar.show(timeline.isCarrying ? timeline.way.mode : timelineSettings.landing, snapping: timelineSettings.snapping, keys: (key(of: "ui.landing"), key(of: "ui.snap")))
    }

    /// " (G)": the key of a tool as the keymap has it now, for a tooltip.
    private func key(of tool: String) -> String {
        runtime.keymap.current.bindings.first { $0.tool == tool && ($0.args ?? .object([:])) == .object([:]) }.map { " (\(AppDelegate.glyphs($0.key)))" } ?? ""
    }

    /// Imports files and puts them on the timeline, the way a person expects:
    /// footage at the end of the main track, pictures and sound on a free
    /// track at the playhead. One undo step.
    func importAndAppend(_ urls: [URL]) async {
        guard let session = openSession, let p = project else { return show("Open or create a project first") }
        let files = Incoming(urls: urls, layers: [], in: p, prober: runtime.editor.prober) {}
        await files.reading?.value
        await place(files, in: session, footageAtEnd: true)
        timeline.zoomToFit()
    }

    /// Puts files and layers of the library at the playhead.
    func addAtPlayhead(_ assets: [MediaAsset]) async {
        guard let session = openSession, let p = project else { return }
        let urls = assets.filter { $0.layer == nil }.map { URL(fileURLWithPath: $0.path) }
        await place(Incoming(urls: urls, layers: assets.filter { $0.layer != nil }.map(\.id), in: p, prober: runtime.editor.prober) {}, in: session, footageAtEnd: false)
    }

    private func place(_ files: Incoming, in session: EditorSession, footageAtEnd: Bool) async {
        let playhead = timeline.pendingSeek ?? runtime.player.currentTime, mode = timelineSettings.landing, ids = Landing.IDs()
        guard await perform(in: session, { p in
            let end = p.tracks.first { $0.kind == .main }?.end
            return files.commands(in: p) { Landing.addAtPlayhead($0, playhead, mode, footageAt: footageAtEnd ? end : nil, ids: ids, in: p) }
        }) else { return }
        if let p = project, let trouble = files.trouble(in: p) { show(trouble) }
        let clips = Set(files.items.map(\.clip)).filter { (try? project?.locate(clip: $0)) != nil }
        guard !clips.isEmpty else { return }
        timeline.select(clips.sorted())
        timeline.reveal(clips)
    }
}

/// Two choices with an icon and a word each: what a dropped clip does with
/// the ones already there.
@MainActor
final class LandingSwitch: NSView {
    var onPick: ((Landing.Mode) -> Void)?
    var mode = Landing.Mode.makeRoom {
        didSet {
            guard mode != oldValue else { return }
            for (m, b) in buttons { b.state = m == mode ? .on : .off }
            needsDisplay = true
        }
    }
    private var buttons: [(Landing.Mode, Part)] = [], tips: [String] = []
    /// The key that switches it, for the tooltips.
    var key: String? {
        didSet {
            guard let key, key != oldValue else { return }
            for ((_, b), tip) in zip(buttons, tips) { b.toolTip = String(format: tip, key) }
        }
    }

    /// One half of it.
    private final class Part: NSButton, Hovering {
        var hovered = false { didSet { needsDisplay = true } }
        override var state: NSControl.StateValue { didSet { needsDisplay = true } }
        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { false }
        override var alignmentRectInsets: NSEdgeInsets { .init() }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius - 1, yRadius: Theme.controlRadius - 1).fill() }
        override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
        override func mouseEntered(with e: NSEvent) { hovered = true }
        override func mouseExited(with e: NSEvent) { hovered = false }

        var symbol = ""
        private var color: NSColor { state == .on || hovered ? Theme.text : Theme.quiet }
        private var written: NSAttributedString { NSAttributedString(string: title, attributes: [.font: Theme.font(12, .medium), .foregroundColor: color]) }
        private var icon: NSImage? { Theme.symbol(symbol, 11, color) }
        override var intrinsicContentSize: NSSize { NSSize(width: ceil(written.size().width) + (icon?.size.width ?? 0) + 26, height: 24) }

        override func draw(_ dirty: NSRect) {
            if state == .on || isHighlighted {
                Theme.controlHover.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius - 1, yRadius: Theme.controlRadius - 1).fill()
            }
            let s = written, h = s.size().height
            var x: CGFloat = 10
            if let icon {
                icon.draw(in: NSRect(x: x, y: ((bounds.height - icon.size.height) / 2).rounded(), width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += icon.size.width + 6
            }
            s.draw(at: NSPoint(x: x, y: ((bounds.height - h) / 2).rounded()))
        }
    }

    init() {
        super.init(frame: .zero)
        for (m, title, symbol, tip) in [
            (Landing.Mode.makeRoom, "Make room", "arrow.left.and.line.vertical.and.arrow.right", "Clips move aside for one you drop%@.\nHold ⌘ while dragging to overwrite, ⌥ to cut in exactly at the mouse"),
            (.overwrite, "Overwrite", "square.filled.on.square", "A clip you drop cuts away what is under it, and nothing moves%@.\nHold ⌘ while dragging to make room"),
        ] {
            let b = Part(title: title, target: self, action: #selector(pressed(_:)))
            b.setButtonType(.toggle)
            b.isBordered = false
            b.symbol = symbol
            tips.append(tip)
            b.setAccessibilityRole(.radioButton)
            b.state = m == mode ? .on : .off
            buttons.append((m, b))
        }
        let row = NSStackView(views: buttons.map(\.1))
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                                     row.topAnchor.constraint(equalTo: topAnchor, constant: 2), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)])
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("What a dropped clip does")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        Theme.ground.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius + 1, yRadius: Theme.controlRadius + 1).fill()
    }

    @objc private func pressed(_ b: NSButton) {
        guard let m = buttons.first(where: { $0.1 === b })?.0 else { return }
        for (k, other) in buttons { other.state = k == m ? .on : .off }
        onPick?(m)
    }
}
