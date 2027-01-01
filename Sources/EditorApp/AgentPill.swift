import AppKit
import EditorKit

/// The strip next to the clock while an agent's edits are the latest thing
/// that happened: who, what, how much, and a button that takes all of it back.
/// While the run is in flight it is the label of the agent's playhead
/// (`AgentPresence`): it names the last change, and a click goes there.
@MainActor
final class AgentPill: NSView {
    var onUndo: (() -> Void)?
    var onClose: (() -> Void)?
    /// A click on the text: bring the clips into view.
    var onShow: (() -> Void)?
    /// A click on the text while the run is in flight: true when it went to
    /// the agent's playhead, so the clips are not looked for as well.
    var onShowLive: (() -> Bool)?
    /// The last change of a run in flight, in the words History uses.
    private(set) var doing: String?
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
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        let row = NSStackView(views: [text, undo, close])
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ run: AgentRun?) {
        self.run = run
        isHidden = run == nil
        guard let run else { return }
        // The last change is the news: it stands out, the rest of the line stays as it was.
        let line = NSMutableAttributedString(string: "✦ " + (run.agent ?? "Agent"), attributes: [
            .foregroundColor: Theme.agent, .font: Theme.font(12, .medium)])
        if let doing {
            line.append(NSAttributedString(string: "  ·  " + doing, attributes: [.foregroundColor: Theme.agent, .font: Theme.font(12, .semibold)]))
        }
        let rest = Self.describe(run).dropFirst((run.agent ?? "Agent").count)
        let quieter = doing == nil ? Theme.agent : Theme.agent.withAlphaComponent(0.7)
        line.append(NSAttributedString(string: String(rest), attributes: [.foregroundColor: quieter, .font: Theme.font(12, .medium)]))
        text.attributedTitle = line
        text.toolTip = doing == nil ? "Show the clips on the timeline" : "Show where it is working on the timeline"
    }

    /// Names the last change while the run is in flight; nil when it is over.
    func live(_ doing: String?) {
        guard doing != self.doing else { return }
        self.doing = doing
        show(run)
    }

    /// The words on it, as a person reads them.
    var said: String { text.attributedTitle.string }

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
    var width: CGFloat { ceil(text.attributedTitle.size().width) + undo.intrinsicContentSize.width + close.intrinsicContentSize.width + 50 }

    @objc private func shown() { onShow?() }
    @objc private func undone() { onUndo?() }
    @objc private func closed() { onClose?() }
}
