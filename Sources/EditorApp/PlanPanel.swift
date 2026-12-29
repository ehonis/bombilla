import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// The Plan panel: the cards of the plan, one open at a time to fill in, and
/// the comments pinned to the cut.
@MainActor
final class PlanPanel: ControlPanel {
    enum Side: Int { case cards, comments }

    private(set) var side = Side.cards
    private(set) var open: EntityID?
    private var comment: EntityID?
    private var resolvedToo = false
    private(set) var plan = PlanComparison()
    private let width: CGFloat = 340
    /// A card just made: its text is ready to be typed over.
    private var fresh: EntityID?

    override var subject: EntityID? { side == .cards ? open : nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        content.spacing = 8
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(project p: Project?, plan c: PlanComparison) {
        guard p?.plan != project?.plan || p?.comments != project?.comments || p?.tracks != project?.tracks || p?.id != project?.id || p?.media != project?.media || c != plan else { project = p; return }
        project = p
        plan = c
        if let open, p?.plan.contains(where: { $0.id == open }) != true { self.open = nil }
        refresh()
    }

    func show(card: EntityID?) {
        side = .cards
        if let card { open = card }
        owner?.planStrip.selected = open
        refresh()
        if let open, let row = controls["card.\(open)"] { DispatchQueue.main.async { row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -60)) } }
    }

    func show(comment id: EntityID?) {
        side = .comments
        comment = id
        if let id, project?.comments.first(where: { $0.id == id })?.resolved == true { resolvedToo = true }
        refresh()
    }

    // MARK: building

    override func build() {
        guard let p = project else { return content.addArrangedSubview(note("Open or create a project.")) }
        let waiting = p.comments.filter { !$0.resolved }.count
        let tabs = NSSegmentedControl(labels: ["Cards", waiting > 0 ? "Comments (\(waiting))" : "Comments"], trackingMode: .selectOne, target: nil, action: nil)
        tabs.selectedSegment = side.rawValue
        register(tabs, "plan.side") { [weak self] c in
            self?.side = Side(rawValue: (c as? NSSegmentedControl)?.selectedSegment ?? 0) ?? .cards
            self?.refresh()
        }
        content.addArrangedSubview(tabs)
        if side == .cards { buildCards(p) } else { buildComments(p) }
    }

    private func buildCards(_ p: Project) {
        content.addArrangedSubview(NSStackView(views: [
            action("plan.add", "Add card") { [weak self] _ in self?.addCard() },
            action("plan.checklist", "Checklist…") { [weak self] _ in self?.saveChecklist() },
        ]))
        guard !plan.rows.isEmpty else {
            return content.addArrangedSubview(wide("A plan is a row of cards, one for each shot the film needs. Start it before there is any footage, by hand or by asking your agent. Cards without footage stay marked until they have some."))
        }
        content.addArrangedSubview(wide(plan.summary))
        for (i, r) in plan.rows.enumerated() { content.addArrangedSubview(cardView(i, r, p)) }
    }

    private func wide(_ s: String) -> NSTextField {
        let l = note(s)
        l.preferredMaxLayoutWidth = width
        return l
    }

    private func cardView(_ i: Int, _ r: PlanComparison.Row, _ p: Project) -> NSView {
        let c = r.card, isOpen = c.id == open
        let color = r.state == .missing ? PlanStrip.missing : r.state == .suggested ? TimelineView.agentColor : PlanStrip.color(i)
        let head = NSButton(title: "", target: nil, action: nil)
        head.isBordered = false
        head.alignment = .left
        head.lineBreakMode = .byTruncatingTail
        head.attributedTitle = NSAttributedString(string: (r.state == .suggested ? "✦  " : "\(i + 1)  ") + (c.what.isEmpty ? "Untitled" : c.what), attributes: [
            .foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        register(head, "card.\(c.id)") { [weak self] _ in
            guard let self else { return }
            open = open == c.id ? nil : c.id
            owner?.planStrip.selected = open
            refresh()
        }
        let state = label(Self.state(r))
        state.font = .systemFont(ofSize: 11, weight: r.state == .missing ? .semibold : .regular)
        state.textColor = r.state == .missing || r.state == .suggested ? color : .secondaryLabelColor
        state.setContentCompressionResistancePriority(.required, for: .horizontal)
        head.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [head, NSView(), state])
        var rows: [NSView] = [top]
        if !isOpen {
            let how = [c.mustHave ? "★ must have" : "", c.shot, c.camera, c.length.map { Self.number(($0.seconds * 10).rounded() / 10) + " s" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            if !how.isEmpty {
                let l = label(how)
                l.font = .systemFont(ofSize: 11)
                l.lineBreakMode = .byTruncatingTail
                l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                rows.append(l)
            }
        } else { rows += fields(c) }
        if let why = c.suggested {
            rows.append(note("\(c.by ?? "Someone") suggests this shot: \(why)"))
            rows.append(NSStackView(views: [
                action("card.take.\(c.id)", "Put in the plan") { [weak self] _ in self?.run("plan.accept", ["id": .string(c.id.raw)]) },
                action("card.drop.\(c.id)", "No") { [weak self] _ in self?.run("plan.remove", ["ids": .array([.string(c.id.raw)])]) }]))
        }
        for t in c.takes where t.suggested != nil && c.suggested == nil {
            rows.append(note("✦ \(t.by ?? "Someone") suggests \(name(t, p)): \(t.suggested!)"))
            rows.append(NSStackView(views: [
                action("take.take.\(t.id)", "Attach") { [weak self] _ in self?.run("plan.accept", ["id": .string(t.id.raw)]) },
                action("take.drop.\(t.id)", "No") { [weak self] _ in self?.run("plan.detach", ["card": .string(c.id.raw), "takes": .array([.string(t.id.raw)])]) }]))
        }
        if isOpen { rows += footage(r, i, p) }

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 10)
        let box = CardBox(color: color, dashed: r.state == .missing || r.state == .suggested, open: isOpen)
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            box.widthAnchor.constraint(equalToConstant: width), top.widthAnchor.constraint(equalToConstant: width - 24),
        ])
        return box
    }

    static func state(_ r: PlanComparison.Row) -> String {
        switch r.state {
        case .missing: "No footage"
        case .footage: "Not in the cut"
        case .suggested: "Suggested"
        case .inCut: Self.number((r.length.seconds * 10).rounded() / 10) + (r.card.length.map { " of \(Self.number(($0.seconds * 10).rounded() / 10)) s" } ?? " s") + (r.moved ? ", moved" : "")
        }
    }

    private func fields(_ c: PlanCard) -> [NSView] {
        let id: JSONValue = .string(c.id.raw)
        func text(_ key: String, _ name: String, _ value: String, lines: Int = 1) -> NSView {
            let f = field("card.\(key)", value, width: 226) { [weak self] s in if s != value { self?.run("plan.update", ["id": id, key: .string(s)]) } }
            if lines > 1 {
                f.usesSingleLineMode = false
                f.cell?.wraps = true
                f.cell?.isScrollable = false
                f.lineBreakMode = .byWordWrapping
                f.preferredMaxLayoutWidth = 226
                f.maximumNumberOfLines = lines
            }
            let row = NSStackView(views: [fixed(label(name), 78), f])
            row.alignment = .firstBaseline
            return row
        }
        let shot = NSComboBox()
        shot.addItems(withObjectValues: ["Wide", "Medium", "Close-up", "Detail", "Over the shoulder", "Overhead", "Point of view", "Talking to camera", "B-roll"])
        shot.stringValue = c.shot
        shot.completes = true
        shot.cell?.sendsActionOnEndEditing = true
        register(shot, "card.shot", width: 226) { [weak self] s in if s.stringValue != c.shot { self?.run("plan.update", ["id": id, "shot": .string(s.stringValue)]) } }
        let length = c.length.map { Self.number($0.seconds) } ?? ""
        let seconds = field("card.length", length, width: 60) { [weak self] s in
            guard s != length else { return }
            guard let n = s.isEmpty ? 0 : Self.number(s), n >= 0 else { self?.refresh(); return }
            self?.run("plan.update", ["id": id, "length": .number(n)])
        }
        seconds.placeholderString = "open"
        let must = NSButton(checkboxWithTitle: "Must have", target: nil, action: nil)
        must.state = c.mustHave ? .on : .off
        register(must, "card.mustHave") { [weak self] b in self?.run("plan.update", ["id": id, "mustHave": .bool((b as? NSButton)?.state == .on)]) }
        defer {
            if fresh == c.id {
                fresh = nil
                DispatchQueue.main.async { [weak self] in if let f = self?.controls["card.what"] as? NSTextField { self?.window?.makeFirstResponder(f) } }
            }
        }
        return [text("what", "What", c.what, lines: 6), NSStackView(views: [fixed(label("Shot"), 78), shot]), text("camera", "Camera", c.camera),
                NSStackView(views: [fixed(label("Length"), 78), seconds, label("s"), must]), text("feel", "Feel", c.feel, lines: 4), text("notes", "Notes", c.notes, lines: 12)]
    }

    private func name(_ t: PlanCard.Take, _ p: Project) -> String {
        guard let a = try? p.asset(t.asset) else { return "a missing file" }
        return a.name + (a.isImage ? "" : " \(MainWindowController.format(t.from))–\(MainWindowController.format(t.to))")
    }

    private func footage(_ r: PlanComparison.Row, _ i: Int, _ p: Project) -> [NSView] {
        let c = r.card, card: JSONValue = .string(c.id.raw)
        var out: [NSView] = []
        for t in c.takes where t.suggested == nil {
            let l = label(name(t, p))
            l.lineBreakMode = .byTruncatingMiddle
            out.append(NSStackView(views: [fixed(l, 230), action("take.off.\(t.id)", "Take off") { [weak self] _ in
                self?.run("plan.detach", ["card": card, "takes": .array([.string(t.id.raw)])])
            }]))
        }
        let files = NSPopUpButton(frame: .zero, pullsDown: true)
        files.addItem(withTitle: "Attach a file")
        let media = p.media.filter { !$0.isHyperFrames }
        for a in media { files.menu?.addItem(NSMenuItem(title: a.name, action: nil, keyEquivalent: "")) }
        files.isEnabled = !media.isEmpty
        register(files, "card.file") { [weak self] b in
            guard let k = (b as? NSPopUpButton)?.indexOfSelectedItem, k > 0 else { return }
            self?.run("plan.attach", ["card": card, "media": .string(media[k - 1].id.raw)])
        }
        out.append(NSStackView(views: [action("card.attach", "Attach selected clips") { [weak self] _ in
            guard let self, let picked = owner?.timeline.selection.sorted(), !picked.isEmpty else { self?.owner?.show("select the clips on the timeline first"); return }
            run("plan.attach", ["card": card, "clips": .array(picked.map { .string($0.raw) })])
        }, files]))
        let up = action("card.up", "Earlier") { [weak self] _ in self?.run("plan.move", ["id": card, "index": .number(Double(i - 1))]) }
        let down = action("card.down", "Later") { [weak self] _ in self?.run("plan.move", ["id": card, "index": .number(Double(i + 1))]) }
        up.isEnabled = i > 0
        down.isEnabled = i + 1 < plan.rows.count
        let go = action("card.go", "Show") { [weak self] _ in self?.owner?.planStrip.goTo(r) }
        go.isEnabled = r.start != nil
        go.toolTip = "Select its clips and go there"
        out.append(NSStackView(views: [go, up, down, action("card.remove", "Remove") { [weak self] _ in self?.run("plan.remove", ["ids": .array([card])]) }]))
        return out
    }

    private func addCard() {
        let id = EntityID.random("card")
        (open, fresh) = (id, id)
        owner?.planStrip.selected = id
        run("plan.add", ["what": .string("New shot"), "id": .string(id.raw)])
    }

    private func saveChecklist() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html, .plainText]
        panel.nameFieldStringValue = (project?.name ?? "Plan") + " checklist.html"
        panel.message = "A page with ticks that opens on a phone without a connection. Name it .txt for plain text."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            guard await owner?.callTool("plan.checklist", .object(["path": .string(url.path)])) != nil else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: comments

    private func buildComments(_ p: Project) {
        let new = field("comment.new", "", width: 230) { [weak self] s in
            guard let self, !s.trimmingCharacters(in: .whitespaces).isEmpty, let owner else { return }
            var args: [String: JSONValue] = ["text": .string(s), "time": .number(owner.timeline.playhead.seconds)]
            if let m = owner.timeline.markedRange { (args["time"], args["to"]) = (.number(m.start.seconds), .number(m.end.seconds)) }
            controls["comment.new"]?.stringValue = ""
            run("comment.add", args)
        }
        new.placeholderString = "Comment at the playhead, then ↩"
        let done = NSButton(checkboxWithTitle: "Resolved", target: nil, action: nil)
        done.state = resolvedToo ? .on : .off
        register(done, "comment.resolvedToo") { [weak self] b in
            self?.resolvedToo = (b as? NSButton)?.state == .on
            self?.refresh()
        }
        content.addArrangedSubview(NSStackView(views: [new, done]))
        let shown = p.comments.filter { resolvedToo || !$0.resolved }.map { ($0, p.place(of: $0)) }.sorted { $0.1.range.start < $1.1.range.start }
        if shown.isEmpty { content.addArrangedSubview(wide("No open comments. Yours and your agent's appear here and on the ruler, and stay on their moment when the cut changes. ⇧M adds one at the playhead.")) }
        for (c, at) in shown { content.addArrangedSubview(commentView(c, at.range, at.there)) }
    }

    private func commentView(_ c: Comment, _ at: TimeRange, _ there: Bool) -> NSView {
        let id: JSONValue = .string(c.id.raw), color = c.by == nil ? TimelineView.commentColor : TimelineView.agentColor
        let when = action("comment.go.\(c.id)", there ? MainWindowController.format(at.start) + (at.isEmpty ? "" : "–" + MainWindowController.format(at.end)) : "cut out") { [weak self] _ in
            self?.run("player.seek", ["time": .number(at.start.seconds)])
        }
        let who = label(c.by ?? "You")
        who.textColor = color
        let resolve = action("comment.resolve.\(c.id)", c.resolved ? "Reopen" : "Resolve") { [weak self] _ in self?.run("comment.update", ["id": id, "resolved": .bool(!c.resolved)]) }
        let remove = action("comment.remove.\(c.id)", "Delete") { [weak self] _ in self?.run("comment.remove", ["ids": .array([id])]) }
        func says(_ s: String) -> NSTextField {
            let l = note(s)
            l.font = .systemFont(ofSize: 12)
            l.textColor = c.resolved ? .tertiaryLabelColor : .labelColor
            l.isSelectable = true
            return l
        }
        let top = NSStackView(views: [when, who, NSView(), resolve, remove])
        var rows: [NSView] = [top, says(c.text)]
        for r in c.replies { rows.append(says("\(r.by ?? "You"): \(r.text)")) }
        let answer = field("comment.reply.\(c.id)", "", width: width - 28) { [weak self] s in
            guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self?.controls["comment.reply.\(c.id)"]?.stringValue = ""
            self?.run("comment.reply", ["id": id, "text": .string(s)])
        }
        answer.placeholderString = "Answer"
        rows.append(answer)
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let box = CardBox(color: color, dashed: !there, open: comment == c.id)
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            box.widthAnchor.constraint(equalToConstant: width), top.widthAnchor.constraint(equalToConstant: width - 24),
        ])
        return box
    }
}

/// The frame of a card: its colour down the left side, dashed while it is empty.
private final class CardBox: NSView {
    let color: NSColor, dashed: Bool, open: Bool

    init(color: NSColor, dashed: Bool, open: Bool) {
        (self.color, self.dashed, self.open) = (color, dashed, open)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 6, yRadius: 6)
        NSColor(white: open ? 0.17 : 0.14, alpha: 1).setFill()
        shape.fill()
        shape.lineWidth = 1
        if dashed { shape.setLineDash([4, 3], count: 2, phase: 0) }
        color.withAlphaComponent(dashed ? 0.9 : 0.35).setStroke()
        shape.stroke()
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 4, y: 7, width: 3, height: bounds.height - 14), xRadius: 1.5, yRadius: 1.5).fill()
    }
}
