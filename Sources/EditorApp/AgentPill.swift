import AppKit
import EditorKit

/// The strip in the top row while an agent's edits are the latest thing
/// that happened: who, what, how much, and a button that takes all of it back.
/// While the run is in flight it is the label of the agent's playhead
/// (`AgentPresence`): it names the last change, and a click goes there.
@MainActor
final class AgentPill: NSView {
    var onUndo: (() -> Void)?
    var onClose: (() -> Void)?
    /// A click on the text: bring the clips into view.
    var onShow: (() -> Void)?
    /// The last change of a run in flight, in the words History uses.
    private(set) var doing: HistoryList.Words?
    private var run: AgentRun?
    private let text = NSButton(title: "", target: nil, action: nil)
    let undo = NSButton(title: "Undo", target: nil, action: nil)
    let close = NSButton(title: "", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = Theme.agent.withAlphaComponent(0.14).cgColor
        text.isBordered = false
        text.lineBreakMode = .byTruncatingTail
        text.toolTip = "Show the clips on the timeline"
        text.alignment = .left
        undo.isBordered = false
        undo.toolTip = "Take back everything it did in one go (⌘Z)"
        undo.attributedTitle = NSAttributedString(string: "Undo", attributes: [
            .foregroundColor: Theme.agent, .font: Theme.font(12, .semibold)])
        close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hide the marks")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        close.contentTintColor = Theme.agent
        close.toolTip = "Hide the marks and keep the edits"
        for (b, action) in [(text, #selector(shown)), (undo, #selector(undone)), (close, #selector(closed))] {
            b.target = self
            b.action = action
        }
        for button in [text, undo, close] { addSubview(button) }
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    override func layout() {
        super.layout()
        close.frame = NSRect(x: bounds.width - 26, y: 0, width: 24, height: bounds.height)
        let right = close.frame.minX - 4
        undo.frame = NSRect(x: right - 40, y: 0, width: 40, height: bounds.height)
        text.frame = NSRect(x: 12, y: 0, width: max(0, (undo.isHidden ? right : undo.frame.minX) - 18), height: bounds.height)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ run: AgentRun?, history: HistoryRecord? = nil, words: HistoryList.Words? = nil) {
        self.run = run
        needsLayout = true
        undo.isHidden = run == nil
        isHidden = run == nil && history == nil
        if let history, let words {
            let name = history.agent ?? "Agent"
            label(words.short, [history.title ?? name], "\(name) · \(words.full)", "Open History")
        } else if let run {
            let n = run.clips.count + run.removed
            let count = n == 0 ? "\(run.steps) edit\(run.steps == 1 ? "" : "s")" : "\(n) clip\(n == 1 ? "" : "s")"
            let first = [count, doing?.short].compactMap { $0 }.joined(separator: " · ")
            let full = [Self.describe(run), doing?.full].compactMap { $0 }.joined(separator: " · ")
            label(first, [run.agent ?? "Agent", run.title].compactMap { $0 }, full, "Show on the timeline")
        }
    }

    private func label(_ first: String, _ rest: [String], _ full: String, _ action: String) {
        let line = NSMutableAttributedString(string: first, attributes: [.foregroundColor: Theme.agent, .font: Theme.font(12, .semibold)])
        line.append(NSAttributedString(string: " · " + rest.joined(separator: " · "), attributes: [
            .foregroundColor: Theme.agent.withAlphaComponent(0.85), .font: Theme.font(12, .medium)]))
        text.attributedTitle = line
        text.toolTip = full + "\n" + action
        text.setAccessibilityLabel(full)
        text.setAccessibilityHelp(action)
    }

    func live(_ doing: HistoryList.Words?) {
        guard doing != self.doing else { return }
        self.doing = doing
        show(run)
    }

    /// The words on it, as a person reads them.
    var said: String { text.attributedTitle.string }
    var full: String { text.toolTip ?? "" }

    /// A click on the words, as a person's (the self-test).
    func clickWords() { text.performClick(nil) }

    static func describe(_ run: AgentRun) -> String {
        var parts = [run.agent ?? "Agent"]
        if let t = run.title { parts.append(t) }
        var what: [String] = []
        if !run.clips.isEmpty { what.append("\(run.clips.count) clip\(run.clips.count == 1 ? "" : "s") changed") }
        if run.removed > 0 { what.append("\(run.removed) removed") }
        if what.isEmpty { what.append("\(run.steps) edit\(run.steps == 1 ? "" : "s")") }
        parts.append(what.joined(separator: ", "))
        return parts.joined(separator: "  ·  ")
    }

    /// With all its words.
    var width: CGFloat { ceil(text.attributedTitle.size().width) + (undo.isHidden ? 50 : 90) }

    @objc private func shown() { onShow?() }
    @objc private func undone() { onUndo?() }
    @objc private func closed() { onClose?() }
}
