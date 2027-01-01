import AppKit
import EditorCore

/// Two choices side by side with an icon each, and a word where there is room
/// for one. The one that is on is lit.
@MainActor
class ChoiceSwitch: NSView {
    struct Choice {
        var value: String
        /// Read out when it is not written.
        var title: String
        var symbol: String
        /// `%@` is where its key goes.
        var tip: String
        var written = true
    }

    var onChoose: ((String) -> Void)?
    var value: String {
        didSet {
            guard value != oldValue else { return }
            for (c, b) in zip(choices, buttons) { b.state = c.value == value ? .on : .off }
        }
    }
    /// The key of each, for the tooltips: " (G)", or nothing.
    var keys: [String] = [] {
        didSet {
            guard keys != oldValue else { return }
            for ((c, b), key) in zip(zip(choices, buttons), keys) { b.toolTip = String(format: c.tip, key) }
        }
    }
    private let choices: [Choice]
    private var buttons: [Part] = []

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
        private var icon: NSImage? { Theme.symbol(symbol, title.isEmpty ? 12 : 11, color) }
        override var intrinsicContentSize: NSSize {
            title.isEmpty ? NSSize(width: 30, height: 24) : NSSize(width: ceil(written.size().width) + (icon?.size.width ?? 0) + 26, height: 24)
        }

        override func draw(_ dirty: NSRect) {
            if state == .on || isHighlighted {
                Theme.controlHover.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius - 1, yRadius: Theme.controlRadius - 1).fill()
            }
            let s = written, h = s.size().height
            var x: CGFloat = 10
            if let icon {
                if title.isEmpty { x = (bounds.width - icon.size.width) / 2 }
                icon.draw(in: NSRect(x: x, y: ((bounds.height - icon.size.height) / 2).rounded(), width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += icon.size.width + 6
            }
            s.draw(at: NSPoint(x: x, y: ((bounds.height - h) / 2).rounded()))
        }
    }

    init(_ choices: [Choice], label: String) {
        (self.choices, value) = (choices, choices[0].value)
        super.init(frame: .zero)
        for c in choices {
            let b = Part(title: c.written ? c.title : "", target: self, action: #selector(pressed(_:)))
            b.setButtonType(.toggle)
            b.isBordered = false
            b.symbol = c.symbol
            b.toolTip = String(format: c.tip, "")
            b.setAccessibilityRole(.radioButton)
            b.setAccessibilityLabel(c.title)
            b.state = c.value == value ? .on : .off
            buttons.append(b)
        }
        let row = NSStackView(views: buttons)
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                                     row.topAnchor.constraint(equalTo: topAnchor, constant: 2), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)])
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        Theme.ground.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius + 1, yRadius: Theme.controlRadius + 1).fill()
    }

    @objc private func pressed(_ b: NSButton) {
        guard let i = buttons.firstIndex(where: { $0 === b }) else { return }
        for (k, other) in buttons.enumerated() { other.state = k == i ? .on : .off }
        onChoose?(choices[i].value)
    }
}

/// What a dropped clip does with the ones already there.
final class LandingSwitch: ChoiceSwitch {
    var mode: Landing.Mode {
        get { Landing.Mode(rawValue: value) ?? .makeRoom }
        set { value = newValue.rawValue }
    }

    init() {
        super.init([
            .init(value: Landing.Mode.makeRoom.rawValue, title: "Make room", symbol: "arrow.left.and.line.vertical.and.arrow.right",
                  tip: "Clips move aside for one you drop%@.\nWhile dragging: ⌘ overwrites, ⌥ cuts in exactly at the mouse.\nStart with ⌥ to drag a copy"),
            .init(value: Landing.Mode.overwrite.rawValue, title: "Overwrite", symbol: "square.filled.on.square",
                  tip: "A clip you drop cuts away what is under it, and nothing moves%@.\nWhile dragging: ⌘ makes room.\nStart with ⌥ to drag a copy"),
        ], label: "What a dropped clip does")
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// What the mouse does on the timeline.
final class ToolSwitch: ChoiceSwitch {
    init() {
        super.init([
            .init(value: HandTool.select.rawValue, title: "Pointer", symbol: "cursorarrow", tip: "Pick up, trim and select clips%@.\n⌥⌘-drag slips the footage under a clip, ⇧⌘-drag slides the clip between its neighbors", written: false),
            .init(value: HandTool.blade.rawValue, title: "Blade", symbol: "scissors", tip: "Cut a clip where you click it%@.\nHold ⇧ to cut every track. Hold the key to cut once", written: false),
        ], label: "What the mouse does on the timeline")
    }

    required init?(coder: NSCoder) { fatalError() }
}
