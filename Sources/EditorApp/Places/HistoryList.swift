import AppKit
import EditorCore
import EditorKit

/// Every change since the project was opened, newest first, yours and the
/// agent's. "Go back to here" undoes changes until the project is as it was
/// then (history.revertTo); redo still brings them back.
@MainActor
final class HistoryList: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let size = NSSize(width: 380, height: 520)
    struct Row: Equatable { var revision: Int, op: String, at: String, agent: String?, what: String }

    private unowned let owner: MainWindowController
    private let table = KeyTable()
    private let empty = NSTextField(wrappingLabelWithString: "Everything you and your agent change shows here, and you can go back to any of it.")
    private(set) var rows: [Row] = []

    init(_ owner: MainWindowController) {
        self.owner = owner
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        table.addTableColumn(NSTableColumn(identifier: .init("change")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 46
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Changes")
        table.onReturn = { [weak self] in
            guard let self, table.selectedRow > 0, rows.indices.contains(table.selectedRow) else { return }
            let r = rows[table.selectedRow].revision
            Task { await self.revert(to: r) }
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        let title = NSTextField(labelWithString: "History")
        (title.font, title.textColor) = (Theme.heading, Theme.text)
        let note = NSTextField(labelWithString: "Redo (⇧⌘Z) brings back what was undone.")
        for l in [note, empty] { (l.font, l.textColor) = (Theme.small, Theme.quiet) }
        for v in [title, scroll, note, empty] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 14), title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10), scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), scroll.bottomAnchor.constraint(equalTo: note.topAnchor, constant: -8),
            note.leadingAnchor.constraint(equalTo: title.leadingAnchor), note.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            empty.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12), empty.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            widthAnchor.constraint(equalToConstant: Self.size.width), heightAnchor.constraint(equalToConstant: Self.size.height),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let read = ISO8601DateFormatter()
    private static let clock: DateFormatter = { let d = DateFormatter(); d.timeStyle = .short; return d }()

    /// Itself, with what changed since it was last open on its way.
    func open() -> NSView {
        Task { await reload() }
        return self
    }

    /// The arrow keys go through the changes as soon as it is open.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeKey()
            window.makeFirstResponder(table)
        }
    }

    /// Called when it opens and on every change while it is open.
    func reload() async {
        guard owner.project != nil, let r = await owner.callTool("history.list", .object(["limit": .number(500)])) else {
            rows = []
            empty.isHidden = false
            return table.reloadData()
        }
        let new = (r["changes"]?.arrayValue ?? []).reversed().map { c in
            let op = c["op"]?.stringValue ?? "", commands = (c["commands"]?.arrayValue ?? []).compactMap(\.stringValue)
            let said = Self.words(commands, { owner.runtime.tool($0)?.summary }).full
            let what = c["title"]?.stringValue.map { said.isEmpty ? $0 : "\($0): \(said)" } ?? said
            return Row(revision: Int(c["revision"]?.doubleValue ?? 0), op: op,
                       at: c["at"]?.stringValue.flatMap { Self.read.date(from: $0) }.map { Self.clock.string(from: $0) } ?? "",
                       agent: c["by"]?.stringValue == "agent" ? c["agent"]?.stringValue ?? "Agent" : nil,
                       what: op == "apply" ? what : op.capitalizedFirst + (what.isEmpty ? "" : ": \(what)"))
        }
        empty.isHidden = !new.isEmpty
        guard new != rows else { return }
        rows = new
        table.reloadData()
    }

    struct Words: Equatable { let short: String, full: String }

    /// Keep the command's own description for History and the spoken label.
    /// The pill has room for a verb or a short name.
    private static let actions = [
        "clip.add": "Place", "clip.move": "Move", "clip.trim": "Trim", "clip.slip": "Slip", "clip.slide": "Slide", "clip.remove": "Remove",
        "clip.replaceMedia": "Replace", "clip.duplicate": "Duplicate", "clip.copyTo": "Copy", "clip.paste": "Paste", "clip.nudge": "Nudge",
        "clip.reorder": "Reorder", "clip.detachAudio": "Detach audio", "clip.freezeFrame": "Freeze",
        "clip.setSpeed": "Speed", "clip.setAudio": "Audio", "clip.setTransform": "Transform", "clip.setMask": "Mask",
        "clip.setAnchor": "Anchor", "clip.setKeyframes": "Keyframes", "clip.removeKeyframes": "Keyframes",
        "timeline.split": "Split", "timeline.deleteToEdge": "Delete", "timeline.deleteRange": "Delete",
        "timeline.closeGaps": "Close gaps", "timeline.setJoinFades": "Fades",
        "project.setAccent": "Accent", "project.setSettings": "Settings",
        "media.add": "Media", "media.setPath": "Relink", "media.setMatte": "Matte", "media.remove": "Media",
        "media.setCredit": "Credit", "media.putInput": "Color", "media.mark": "Mark",
        "track.add": "Track", "track.remove": "Track", "track.reorder": "Track", "track.set": "Track",
        "marker.add": "Marker", "marker.remove": "Marker", "marker.set": "Marker",
        "layer.put": "Layer", "layer.setParams": "Layer", "layer.linkParam": "Layer",
        "cover.put": "Cover", "cover.add": "Cover", "cover.pin": "Cover", "cover.unpin": "Cover",
        "cover.update": "Cover", "cover.remove": "Cover", "cover.show": "Cover",
        "plan.add": "Plan", "plan.update": "Plan", "plan.move": "Plan", "plan.remove": "Plan",
        "plan.attach": "Plan", "plan.detach": "Plan", "plan.accept": "Plan", "plan.target": "Plan",
        "comment.add": "Comment", "comment.reply": "Reply", "comment.update": "Comment", "comment.remove": "Comment",
        "version.add": "Version", "version.switch": "Version", "version.rename": "Version", "version.remove": "Version",
        "transcript.add": "Transcript", "transcript.remove": "Transcript",
        "look.create": "Grade", "look.update": "Grade", "look.put": "Grade", "look.putLUT": "Grade",
        "look.assign": "Grade", "look.remove": "Grade", "look.addPickedColor": "Grade",
        "look.updatePickedColor": "Grade", "look.removePickedColor": "Grade",
        "effect.put": "Effect", "effect.remove": "Effect", "effect.reorder": "Effect",
    ]
    static func words(_ commands: [String], _ summary: (String) -> String?) -> Words {
        var said: [(text: String, count: Int)] = []
        for c in commands {
            let description = summary(c) ?? CommandRegistry.type(named: c)?.spec.summary ?? "Edit"
            let text = description.prefix { !".:;,(".contains($0) }.trimmingCharacters(in: .whitespaces)
            if let i = said.firstIndex(where: { $0.text == text }) { said[i].count += 1 } else { said.append((text, 1)) }
        }
        let full = said.map { $0.count > 1 ? "\($0.text) (\($0.count))" : $0.text }.joined(separator: ", ")
        let verb = commands.first.flatMap { actions[$0] } ?? "Edit"
        return Words(short: said.count > 1 ? "Batch" : verb, full: full)
    }

    func words(_ r: HistoryRecord) -> Words {
        let words = Self.words((r.commands ?? []).map(\.name)) { owner.runtime.tool($0)?.summary }
        guard r.op != .apply else { return words }
        let op = r.op.rawValue.capitalizedFirst
        let what = [r.title, words.full].compactMap { $0 }.filter { !$0.isEmpty }
        return Words(short: op, full: ([op] + what).joined(separator: ": "))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        // The newest one is how the project is now.
        let v = HistoryRow(rows[row], isNow: row == 0) { [weak self] r in Task { await self?.revert(to: r) } }
        v.picked = row == tableView.selectedRow
        return v
    }
    func tableViewSelectionDidChange(_ n: Notification) {
        table.enumerateAvailableRowViews { v, i in (v.view(atColumn: 0) as? HistoryRow)?.picked = i == table.selectedRow }
    }

    /// Goes back to a revision (the self-test, and the button).
    func revert(to revision: Int) async {
        await owner.runTool("history.revertTo", .object(["revision": .number(Double(revision))]))
        await reload()
    }
}

/// Goes along its rows with the arrow keys, and does what a row is for with Return.
private final class KeyTable: NSTableView {
    var onReturn: (() -> Void)?
    override func keyDown(with e: NSEvent) {
        if ["\r", "\u{3}", " "].contains(e.charactersIgnoringModifiers) { onReturn?() } else { super.keyDown(with: e) }
    }
}

/// One change: what, who and when, and the way back to it. An arrow says there is one; the words
/// come with the mouse or the keys.
final class HistoryRow: NSView, Hovering {
    var hovered = false { didSet { restyle() } }
    var picked = false { didSet { restyle() } }
    let back = SoftButton(title: "Go back to here", target: nil, action: nil)
    let what: NSTextField
    private let arrow = NSImageView()
    private var wide: NSLayoutConstraint!, narrow: NSLayoutConstraint!
    private let now: Bool, revision: Int, go: (Int) -> Void

    init(_ r: HistoryList.Row, isNow: Bool, _ go: @escaping (Int) -> Void) {
        (now, revision, self.go) = (isNow, r.revision, go)
        what = NSTextField(labelWithString: r.what)
        super.init(frame: .zero)
        let mark = NSImageView()
        mark.image = Theme.symbol(r.agent == nil ? "person.fill" : "sparkle", 11, .medium)
        mark.contentTintColor = r.agent == nil ? Theme.you : Theme.agent
        arrow.image = Theme.symbol("arrow.uturn.backward", 11, .medium)
        arrow.contentTintColor = Theme.quiet
        arrow.toolTip = "Go back to here"
        let who = NSTextField(labelWithString: (r.agent ?? "You") + " · " + r.at + (isNow ? " · now" : ""))
        (what.font, what.textColor, what.lineBreakMode, what.toolTip) = (Theme.body, Theme.text, .byTruncatingTail, r.what)
        (who.font, who.textColor, who.lineBreakMode) = (Theme.small, Theme.quiet, .byTruncatingTail)
        for l in [what, who] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        // The button is as wide as its words, and the title gets the rest.
        back.look = .onLit
        back.setContentHuggingPriority(.required, for: .horizontal)
        back.setContentCompressionResistancePriority(.required, for: .horizontal)
        back.target = self
        back.action = #selector(pressed)
        for v in [mark, what, who, arrow, back] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        wide = what.trailingAnchor.constraint(equalTo: trailingAnchor, constant: isNow ? -10 : -34)
        narrow = what.trailingAnchor.constraint(equalTo: back.leadingAnchor, constant: -10)
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), mark.centerYAnchor.constraint(equalTo: what.centerYAnchor), mark.widthAnchor.constraint(equalToConstant: 16),
            what.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 8), what.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            who.leadingAnchor.constraint(equalTo: what.leadingAnchor), who.topAnchor.constraint(equalTo: what.bottomAnchor, constant: 2), who.trailingAnchor.constraint(equalTo: what.trailingAnchor),
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), arrow.centerYAnchor.constraint(equalTo: centerYAnchor),
            back.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), back.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(r.what), \(who.stringValue)")
        setAccessibilityHelp("Go back to here")
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func restyle() {
        let on = (hovered || picked) && !now
        (back.isHidden, arrow.isHidden) = (!on, on || now)
        // The off one first: both at once cannot hold.
        (on ? wide : narrow)?.isActive = false
        (on ? narrow : wide)?.isActive = true
        needsDisplay = true
    }

    @objc private func pressed() { go(revision) }
    override func accessibilityPerformPress() -> Bool { if !now { go(revision) }; return !now }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }
    override func draw(_ dirty: NSRect) {
        guard hovered || picked else { return }
        Theme.control.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill()
    }
}
