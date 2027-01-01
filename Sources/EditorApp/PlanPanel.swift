import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// The selected shot in Plan, or comments on the cut in Edit.
@MainActor
final class PlanPanel: ControlPanel {
    enum Side: Int { case cards, comments }

    let side: Side
    private(set) var open: EntityID?
    private var comment: EntityID?
    private var resolvedToo = false
    private(set) var plan = PlanComparison()
    /// A card just made: its text is ready to be typed over.
    private var fresh: EntityID?

    override var subject: EntityID? { side == .cards ? open : nil }

    init(_ side: Side) {
        self.side = side
        super.init(frame: .zero)
        content.spacing = 10
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(project p: Project?, plan c: PlanComparison) {
        guard p?.plan != project?.plan || p?.comments != project?.comments || p?.tracks != project?.tracks || p?.id != project?.id || p?.media != project?.media || c != plan else { project = p; return }
        project = p
        plan = c
        if side == .cards {
            if let fresh, c.rows.contains(where: { $0.card.id == fresh }) { open = fresh }
            if !c.rows.contains(where: { $0.card.id == open }) { open = c.rows.first?.card.id }
            owner?.planStrip.selected = open
        }
        refresh()
    }

    func show(card: EntityID?, reveal: Bool = true) {
        if let card, plan.rows.contains(where: { $0.card.id == card }), open != card {
            if window?.firstResponder is NSText { window?.makeFirstResponder(nil) }
            open = card
            owner?.planStrip.selected = open
            refresh()
            content.scrollToVisible(NSRect(x: 0, y: content.isFlipped ? 0 : content.bounds.height - 1, width: 1, height: 1))
        }
        owner?.planPlace.picked(reveal: reveal)
    }

    func show(comment id: EntityID?) {
        comment = id
        if let id, project?.comments.first(where: { $0.id == id })?.resolved == true { resolvedToo = true }
        refresh()
    }

    // MARK: building

    override func build() {
        guard let p = project else { return content.addArrangedSubview(note("Open or create a project.")) }
        if side == .cards { buildCards(p) } else { buildComments(p) }
    }

    private func buildCards(_ p: Project) {
        guard let i = plan.rows.firstIndex(where: { $0.card.id == open }) else {
            full(wide("Choose a card to set its framing, camera and length. Drop a picture on it for reference."))
            return
        }
        let r = plan.rows[i], c = r.card, id = JSONValue.string(c.id.raw)
        let status = r.state == .filmed ? "Filmed · waiting for footage" : PlanBoard.state(r)
        full(NSStackView(views: [title(r.number.map { "Shot \($0)" } ?? "Suggested shot"), NSView(), label(status)]))
        if let why = c.suggested {
            let l = wide("\(c.by ?? "An agent") suggests this shot. \(why)")
            l.textColor = Theme.agent
            full(l)
            content.addArrangedSubview(NSStackView(views: [
                action("card.take.\(c.id)", "Add to plan") { [weak self] _ in self?.run("plan.accept", ["id": id]) },
                action("card.drop.\(c.id)", "Dismiss") { [weak self] _ in self?.run("plan.remove", ["ids": .array([id])]) }]))
        }
        for field in fields(c) { full(field) }
        if let ref = c.reference {
            let l = label((ref as NSString).lastPathComponent)
            l.lineBreakMode = .byTruncatingMiddle
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            full(NSStackView(views: [l, NSView(), action("card.clear", "Clear reference") { [weak self] _ in
                self?.run("plan.update", ["id": id, "reference": .string("")])
            }]))
        }
        section("Takes")
        for t in c.takes { take(t, card: id, in: p) }
        if c.takes.isEmpty { full(wide("Drop footage on this card, or attach a take below.")) }
        attach(to: r, in: p)
        section("Comments")
        buildComments(p, card: c)
        if c.suggested == nil {
            let remove = action("card.remove", "Remove card") { [weak self] _ in self?.run("plan.remove", ["ids": .array([id])]) }
            content.addArrangedSubview(remove)
        }
    }

    /// As wide as the panel, whatever width that is.
    private func full(_ v: NSView) {
        content.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -content.edgeInsets.left - content.edgeInsets.right).isActive = true
    }

    /// Words that wrap where their place ends.
    private func wide(_ s: String) -> NSTextField {
        let l = note(s)
        l.font = Theme.body
        l.preferredMaxLayoutWidth = 0
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    private func fields(_ c: PlanCard) -> [NSView] {
        let id: JSONValue = .string(c.id.raw)
        func text(_ key: String, _ name: String, _ value: String, lines: Int = 1) -> NSView {
            let f = field("card.\(key)", value) { [weak self] s in if s != value { self?.run("plan.update", ["id": id, key: .string(s)]) } }
            f.setAccessibilityLabel(name)
            if lines > 1 {
                f.usesSingleLineMode = false
                f.cell?.wraps = true
                f.cell?.isScrollable = false
                f.lineBreakMode = .byWordWrapping
                f.preferredMaxLayoutWidth = 0
                f.maximumNumberOfLines = lines
            }
            f.setContentHuggingPriority(.init(1), for: .horizontal)
            f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [fixed(label(name), 54), f])
            row.alignment = .firstBaseline
            return row
        }
        let shot = field("card.shot", c.shot) { [weak self] s in
            if s != c.shot { self?.run("plan.update", ["id": id, "shot": .string(s)]) }
        }
        shot.placeholderString = "Shot type"
        shot.setAccessibilityLabel("Shot type")
        shot.setContentHuggingPriority(.init(1), for: .horizontal)
        shot.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let presets = SoftPopUp(frame: .zero, pullsDown: true)
        presets.addItem(withTitle: "")
        presets.lastItem?.image = Theme.symbol(PlanBoard.symbol(c.shot), 12)
        presets.toolTip = "Choose a shot type or type your own"
        presets.setAccessibilityLabel("Shot types")
        for choice in owner?.runtime.editor.settings.current.planShotTypes ?? [] where !choice.isEmpty {
            presets.addItem(withTitle: choice)
            presets.lastItem?.image = Theme.symbol(PlanBoard.symbol(choice), 13)
        }
        presets.isHidden = presets.numberOfItems == 1
        register(presets, "card.presets") { [weak self] b in
            guard let choice = (b as? NSPopUpButton)?.selectedItem?.title, !choice.isEmpty else { return }
            if choice != c.shot { self?.run("plan.update", ["id": id, "shot": .string(choice)]) }
        }
        let length = c.length.map { Self.number($0.seconds) } ?? ""
        let seconds = field("card.length", length, width: 60) { [weak self] s in
            guard s != length else { return }
            guard let n = s.isEmpty ? 0 : Self.number(s), (0...PlanCard.maxLength.seconds).contains(n) else {
                self?.owner?.show("Enter up to 86,400 seconds or clear the length.")
                self?.refresh()
                return
            }
            self?.run("plan.update", ["id": id, "length": .number(n)])
        }
        seconds.placeholderString = "Any"
        seconds.setAccessibilityLabel("Shot length in seconds")
        let step = NSStepper()
        step.maxValue = PlanCard.maxLength.seconds
        step.increment = 0.5
        step.doubleValue = c.length?.seconds ?? 0
        step.valueWraps = false
        step.setAccessibilityLabel("Step shot length")
        register(step, "card.step") { [weak self] b in self?.run("plan.update", ["id": id, "length": .number(b.doubleValue)]) }
        let must = Toggle(checkboxWithTitle: "Must have", target: nil, action: nil)
        must.state = c.mustHave ? .on : .off
        register(must, "card.mustHave") { [weak self] b in self?.run("plan.update", ["id": id, "mustHave": .bool((b as? NSButton)?.state == .on)]) }
        defer {
            if fresh == c.id {
                fresh = nil
                DispatchQueue.main.async { [weak self] in
                    guard let self, open == c.id, let f = controls["card.what"] as? NSTextField else { return }
                    owner?.planPlace.board.revealSelection()
                    f.scrollToVisible(f.bounds)
                    window?.makeFirstResponder(f)
                    f.selectText(nil)
                }
            }
        }
        return [text("what", "What", c.what, lines: 6), NSStackView(views: [fixed(label("Shot"), 54), shot, presets]), text("camera", "Camera", c.camera),
                NSStackView(views: [fixed(label("Length"), 54), seconds, label("s"), step, NSView(), must]), text("feel", "Feel", c.feel, lines: 4), text("notes", "Notes", c.notes, lines: 12)]
    }

    private func take(_ t: PlanCard.Take, card: JSONValue, in p: Project) {
        let a = try? p.asset(t.asset)
        let l = label(a?.name ?? "File missing")
        l.lineBreakMode = .byTruncatingMiddle
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let suggested = t.suggested != nil
        let line = NSStackView(views: [l, NSView()])
        if let why = t.suggested {
            let reason = wide("\(t.by ?? "An agent") suggests this take. \(why)")
            reason.textColor = Theme.agent
            full(reason)
            line.addArrangedSubview(action("take.take.\(t.id)", "Attach") { [weak self] _ in self?.run("plan.accept", ["id": .string(t.id.raw)]) })
        }
        line.addArrangedSubview(action(suggested ? "take.drop.\(t.id)" : "take.off.\(t.id)", suggested ? "Dismiss" : "Detach") { [weak self] _ in
            self?.run("plan.detach", ["card": card, "takes": .array([.string(t.id.raw)])])
        })
        full(line)
        guard let a, a.layer == nil else { return }
        let strip = PlanTake(t, asset: a, package: owner?.window?.representedURL)
        strip.preview = { [weak self] image in
            guard let self, let open else { return }
            owner?.planPlace.board.skim = image.map { (open, $0) }
        }
        strip.mark = { [weak self] from, to in
            self?.run("plan.attach", ["card": card, "take": .string(t.id.raw), "from": .number(from), "to": .number(to)])
        }
        strip.locate = { [weak self] in
            guard let self, let window else { return }
            let panel = NSOpenPanel()
            panel.message = "Locate \(a.name)"
            panel.beginSheetModal(for: window) { [weak self] result in
                guard result == .OK, let url = panel.url else { return }
                self?.run("media.relink", ["id": .string(a.id.raw), "path": .string(url.path)])
            }
        }
        full(strip)
    }

    private func attach(to r: PlanComparison.Row, in p: Project) {
        let card = JSONValue.string(r.card.id.raw)
        let files = SoftPopUp(frame: .zero, pullsDown: true)
        files.addItem(withTitle: "Attach from Media")
        let media = p.media.filter { !$0.isHyperFrames }
        for a in media { files.menu?.addItem(NSMenuItem(title: a.name, action: nil, keyEquivalent: "")) }
        files.isEnabled = !media.isEmpty
        register(files, "card.file") { [weak self] b in
            guard let k = (b as? NSPopUpButton)?.indexOfSelectedItem, k > 0 else { return }
            self?.run("plan.attach", ["card": card, "media": .string(media[k - 1].id.raw)])
        }
        let selected = action("card.attach", "Attach selected clips") { [weak self] _ in
            guard let self, let picked = owner?.timeline.selection.sorted(), !picked.isEmpty else { self?.owner?.show("Select clips in Edit, then attach them."); return }
            run("plan.attach", ["card": card, "clips": .array(picked.map { .string($0.raw) })])
        }
        full(NSStackView(views: [files, selected]))
        if r.start != nil {
            content.addArrangedSubview(action("card.go", "Go to clips") { [weak self] _ in
                self?.owner?.go(to: .edit)
                self?.owner?.planStrip.goTo(r)
            })
        }
    }

    func addCard() {
        let id = EntityID.random("card")
        fresh = id
        let index = plan.rows.firstIndex { $0.card.id == open }.map { $0 + 1 } ?? plan.rows.count
        run("plan.add", ["what": .string(""), "id": .string(id.raw), "index": .number(Double(index))])
    }

    func saveChecklist() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html, .plainText]
        panel.nameFieldStringValue = (project?.name ?? "Plan") + " checklist.html"
        panel.message = "A page with ticks that opens on a phone without a connection. Name it .txt for plain text."
        guard let window = owner?.window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let owner = self?.owner else { return }
            owner.show("Saving the shot list…")
            Task {
                guard await owner.callTool("plan.checklist", .object(["path": .string(url.path)])) != nil else {
                    owner.show("Couldn’t save the shot list. Choose a writable folder.")
                    return
                }
                owner.show("Shot list saved.")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    // MARK: comments

    private func buildComments(_ p: Project, card: PlanCard? = nil) {
        let comments = card?.comments ?? p.comments
        let new = field("comment.new", "") { [weak self] s in
            guard let self, !s.trimmingCharacters(in: .whitespaces).isEmpty, let owner else { return }
            var args: [String: JSONValue] = ["text": .string(s), "time": .number(owner.timeline.playhead.seconds)]
            if let m = owner.timeline.markedRange { (args["time"], args["to"]) = (.number(m.start.seconds), .number(m.end.seconds)) }
            if let card { args = ["text": .string(s), "card": .string(card.id.raw)] }
            controls["comment.new"]?.stringValue = ""
            run("comment.add", args)
        }
        new.placeholderString = card == nil ? "Comment at the playhead" : "Comment on this shot"
        let done = Toggle(checkboxWithTitle: "Show resolved", target: nil, action: nil)
        done.state = resolvedToo ? .on : .off
        register(done, "comment.resolvedToo") { [weak self] b in
            self?.resolvedToo = (b as? NSButton)?.state == .on
            self?.refresh()
        }
        new.setContentHuggingPriority(.init(1), for: .horizontal)
        new.toolTip = "Return adds it"
        full(new)
        if comments.contains(where: \.resolved) { content.addArrangedSubview(done) }
        let shown = comments.filter { resolvedToo || !$0.resolved }.map { ($0, p.place(of: $0)) }.sorted { $0.1.range.start < $1.1.range.start }
        if shown.isEmpty, card == nil { full(wide("No open comments. Yours and your agent's appear here and on the ruler, and stay on their moment when the cut changes. ⇧M adds one at the playhead.")) }
        for (c, at) in shown { full(commentView(c, at.range, at.there)) }
    }

    private func commentView(_ c: Comment, _ at: TimeRange, _ there: Bool) -> NSView {
        let id: JSONValue = .string(c.id.raw), color = c.by == nil ? Theme.you : Theme.agent
        let when = action("comment.go.\(c.id)", there ? MainWindowController.format(at.start) + (at.isEmpty ? "" : "–" + MainWindowController.format(at.end)) : "Cut from the film") { [weak self] _ in
            self?.run("player.seek", ["time": .number(at.start.seconds)])
        }
        let who = label(c.by ?? "You")
        who.textColor = color
        let resolve = action("comment.resolve.\(c.id)", c.resolved ? "Reopen" : "Resolve") { [weak self] _ in self?.run("comment.update", ["id": id, "resolved": .bool(!c.resolved)]) }
        let remove = action("comment.remove.\(c.id)", "Delete") { [weak self] _ in self?.run("comment.remove", ["ids": .array([id])]) }
        func says(_ s: String) -> NSTextField {
            let l = note(s)
            l.font = Theme.body
            l.textColor = c.resolved ? Theme.quiet : Theme.text
            l.isSelectable = true
            return l
        }
        let top = NSStackView(views: side == .cards ? [who, NSView(), resolve, remove] : [when, who, NSView(), resolve, remove])
        var rows: [NSView] = [top, says(c.text)]
        for r in c.replies { rows.append(says("\(r.by ?? "You"): \(r.text)")) }
        let answer = field("comment.reply.\(c.id)", "") { [weak self] s in
            guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self?.controls["comment.reply.\(c.id)"]?.stringValue = ""
            self?.run("comment.reply", ["id": id, "text": .string(s)])
        }
        answer.placeholderString = "Reply"
        rows.append(answer)
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
        for v in rows where v is NSTextField {
            (v as? NSTextField)?.preferredMaxLayoutWidth = 0
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -26).isActive = true
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let box = CardBox(color: color, dashed: !there, open: comment == c.id)
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -26),
        ])
        return box
    }
}

/// A card: filled when there is footage, dashed while there is none.
private final class CardBox: NSView {
    let color: NSColor, dashed: Bool, open: Bool

    init(color: NSColor, dashed: Bool, open: Bool) {
        (self.color, self.dashed, self.open) = (color, dashed, open)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        (dashed && !open ? Theme.pane : Theme.raised).setFill()
        shape.fill()
        guard dashed || open else { return }
        shape.lineWidth = 1.25
        if dashed { shape.setLineDash([4, 3], count: 2, phase: 0) }
        color.withAlphaComponent(0.6).setStroke()
        shape.stroke()
    }
}
