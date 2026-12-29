import AppKit
import EditorKit

/// The strip next to the clock while an agent's edits are the latest thing
/// that happened: who, what, how much, and a button that takes all of it back.
@MainActor
final class AgentPill: NSView {
    var onUndo: (() -> Void)?
    var onClose: (() -> Void)?
    /// A click on the text: bring the clips into view.
    var onShow: (() -> Void)?
    private let text = NSButton(title: "", target: nil, action: nil)
    let undo = NSButton(title: "Undo", target: nil, action: nil)
    let close = NSButton(title: "", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.backgroundColor = TimelineView.agentColor.withAlphaComponent(0.18).cgColor
        text.isBordered = false
        text.lineBreakMode = .byTruncatingTail
        text.toolTip = "Show the clips on the timeline"
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        undo.isBordered = false
        undo.toolTip = "Take back everything it did in one go (⌘Z)"
        undo.attributedTitle = NSAttributedString(string: "Undo", attributes: [
            .foregroundColor: TimelineView.agentColor, .font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
        close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hide the marks")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        close.contentTintColor = .secondaryLabelColor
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
            heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ run: AgentRun?) {
        isHidden = run == nil
        guard let run else { return }
        text.attributedTitle = NSAttributedString(string: "✦ " + Self.describe(run), attributes: [
            .foregroundColor: TimelineView.agentColor, .font: NSFont.systemFont(ofSize: 11, weight: .medium)])
    }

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

    @objc private func shown() { onShow?() }
    @objc private func undone() { onUndo?() }
    @objc private func closed() { onClose?() }
}
