import AppKit

/// A drop from Finder that waits for an answer: what it does to the film, and
/// the two answers as buttons. Over the timeline rather than drawn in it, so
/// neither a clip nor the playhead runs through it.
@MainActor
final class WaitingLabel: NSView {
    private let words = NSTextField(labelWithString: "")
    let replace = SoftButton(title: "Replace", target: nil, action: nil)
    let cancel = SoftButton(title: "Cancel", target: nil, action: nil)
    private var facts = NSAttributedString(), keys = NSAttributedString()
    var onAnswer: (Bool) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        words.lineBreakMode = .byTruncatingTail
        words.cell?.truncatesLastVisibleLine = true
        replace.look = .main
        (replace.toolTip, cancel.toolTip) = ("Put it there and take away what it covers (Return)", "Leave the film as it was (Escape)")
        for b in [replace, cancel] {
            b.target = self
            b.action = #selector(pressed)
        }
        for v in [words, replace, cancel] { addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Drop waiting for an answer")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// A click beside the buttons is not one on the film under it.
    override func mouseDown(with e: NSEvent) {}
    override func rightMouseDown(with e: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    @objc private func pressed(_ b: NSButton) { onAnswer(b === replace) }

    /// What the label says, as it is read.
    var text: String { words.stringValue }

    func say(_ when: String, _ rest: [String]) {
        let s = NSMutableAttributedString(string: when, attributes: [.foregroundColor: Theme.text, .font: Theme.digits(12, .semibold)])
        for r in rest where !r.isEmpty { s.append(NSAttributedString(string: " · " + r, attributes: [.foregroundColor: Theme.text, .font: Theme.digits(12, .medium)])) }
        facts = s
        keys = NSAttributedString(string: "    Return to apply · Escape to cancel", attributes: [.foregroundColor: Theme.quiet, .font: Theme.digits(12)])
    }

    private static let button: CGFloat = 24, edge: CGFloat = 6

    private var answers: CGFloat { replace.intrinsicContentSize.width + cancel.intrinsicContentSize.width + 6 }

    /// Its size where there is this much room. The keys go first: the buttons say the same.
    func size(within room: CGFloat) -> NSSize {
        let all = NSMutableAttributedString(attributedString: facts), rest = answers + 12 + 14 + Self.edge
        all.append(keys)
        let full = ceil(all.size().width) + 4 + rest <= room
        words.attributedStringValue = full ? all : facts
        return NSSize(width: min(room, ceil(words.attributedStringValue.size().width) + 4 + rest), height: Self.button + Self.edge * 2)
    }

    override func layout() {
        super.layout()
        let c = cancel.intrinsicContentSize.width, r = replace.intrinsicContentSize.width, h = ceil(words.intrinsicContentSize.height)
        cancel.frame = NSRect(x: bounds.maxX - Self.edge - c, y: Self.edge, width: c, height: Self.button)
        replace.frame = NSRect(x: cancel.frame.minX - 6 - r, y: Self.edge, width: r, height: Self.button)
        words.frame = NSRect(x: 12, y: (bounds.height - h) / 2, width: max(0, replace.frame.minX - 14 - 12), height: h)
    }

    override func draw(_ dirty: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        Theme.ground.setFill()
        shape.fill()
        Theme.controlHover.setStroke()
        shape.stroke()
    }
}

extension TimelineView {
    /// Shows the question, beside the track the files land on and always in view.
    func placeWaiting() {
        guard let plan, pendingOverwrite?.ready == true else {
            waiting?.removeFromSuperview()
            waiting = nil
            return
        }
        let w = waiting ?? WaitingLabel(frame: .zero)
        if waiting == nil {
            waiting = w
            w.onAnswer = { [weak self] yes in _ = self?.takeOverwriteKey(yes ? "return" : "escape") }
            addSubview(w)
        }
        w.say(plan.label, [plan.note.replacingOccurrences(of: "  ", with: " · "), plan.cost])
        w.frame = labelBox(w.size(within: visibleRect.width - header - 8), plan)
        w.needsLayout = true
        w.needsDisplay = true
    }

    /// What is let go over the timeline is worked on there next: its keys count
    /// at once, also when it came from Finder, whose window had them.
    func takeKeyboard() {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        if window?.isKeyWindow == false { window?.makeKeyAndOrderFront(nil) }
        window?.makeFirstResponder(self)
    }
}
