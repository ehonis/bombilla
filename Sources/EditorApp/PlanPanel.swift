import AppKit
import EditorCore
import EditorKit
import ImageIO
import UniformTypeIdentifiers

/// The selected shot in Plan, or comments on the cut in Edit.
@MainActor
final class PlanPanel: ControlPanel {
    enum Side: Int { case cards, comments }

    let side: Side
    private(set) var open: EntityID?
    private var comment: EntityID?
    var drafts = CommentDrafts()
    private var film = ""
    private var resolvedToo = false
    private(set) var plan = PlanComparison()
    /// A card just made: its text is ready to be typed over.
    private var fresh: EntityID?
    /// A shot made by a drop or from another: it opens too, with its text left alone.
    private var coming: EntityID?
    private var strips: [EntityID: PlanTake] = [:]
    /// The file panel for a reference picture. The self-test answers in its place.
    lazy var askForPicture: @MainActor () async -> URL? = { [weak self] in
        guard let self, let window else { return nil }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        return await Sheets.run(panel, on: window, about: owner) == .OK ? panel.url : nil
    }

    override func rebuild() {
        let focused = window?.firstResponder as? PlanTake
        super.rebuild()
        strips = strips.filter { $0.value.superview != nil }
        if let focused, focused.isDescendant(of: self) { window?.makeFirstResponder(focused) }
    }

    override var subject: EntityID? { side == .cards ? open : nil }

    init(_ side: Side) {
        self.side = side
        super.init(frame: .zero)
        content.spacing = 10
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(project p: Project?, plan c: PlanComparison) {
        let now = filmNow(p), other = now != film
        film = now
        if let p { drafts.follow(p, now) }
        // What is being typed belongs to the film before.
        if other { _ = PanelFocus.take(from: content) }
        guard other || p?.plan != project?.plan || p?.comments != project?.comments || p?.tracks != project?.tracks || p?.id != project?.id || p?.media != project?.media || c != plan else { project = p; return }
        let previous = project?.id == p?.id ? plan.rows.firstIndex { $0.card.id == open } : nil
        project = p
        plan = c
        if side == .cards {
            if let id = coming, c.rows.contains(where: { $0.card.id == id }) { (open, coming) = (id, nil) }
            if let fresh, c.rows.contains(where: { $0.card.id == fresh }) { open = fresh }
            if !c.rows.contains(where: { $0.card.id == open }) {
                open = c.rows.isEmpty ? nil : c.rows[min(previous ?? 0, c.rows.count - 1)].card.id
            }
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
            full(wide("Add a shot to set its framing, camera and length."))
            return
        }
        let r = plan.rows[i], c = r.card, id = JSONValue.string(c.id.raw)
        let top = NSStackView(views: [title(r.number.map { "Shot \($0)" } ?? "Suggested shot"), NSView(), label(PlanBoard.state(r))])
        if r.start != nil {
            top.addArrangedSubview(action("card.go", "Show in Edit") { [weak self] _ in
                self?.owner?.go(to: .edit)
                self?.owner?.planStrip.goTo(r)
            })
        }
        full(top)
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
            l.toolTip = ref
            l.lineBreakMode = .byTruncatingMiddle
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let replace = action("card.replace", "Choose…") { [weak self] _ in
                // The project this shot is in: another one may be open once a picture is chosen.
                guard let self, let owner, let session = owner.openSession else { return }
                Task {
                    guard let path = await self.askForPicture()?.path else { return }
                    _ = await owner.perform(in: session) { p in
                        try p.plan[p.cardIndex(c.id)].reference == path ? [] : [UpdateCard(id: c.id, reference: path)]
                    }
                }
            }
            full(NSStackView(views: [l, NSView(), replace, action("card.clear", "Remove") { [weak self] _ in
                self?.run("plan.update", ["id": id, "reference": .string("")])
            }]))
            Task { [weak l] in
                let available = await Task.detached(priority: .utility) {
                    !Disks.isLeaving(ref) && CGImageSourceCreateWithURL(URL(fileURLWithPath: ref) as CFURL, nil) != nil
                }.value
                if !available { l?.stringValue = "Picture missing" }
            }
        }
        section("Takes")
        for t in c.takes { take(t, shot: c, in: p) }
        if c.suggested == nil { content.addArrangedSubview(addTake(to: c, in: p)) }
        section("Comments")
        buildComments(p, card: c)
        if c.suggested == nil {
            let remove = action("card.remove", "Remove shot") { [weak self] _ in self?.run("plan.remove", ["ids": .array([id])]) }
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
            let f = PlanText(string: value)
            f.given = value
            f.lines = lines
            f.setAccessibilityLabel(name)
            f.cell?.sendsActionOnEndEditing = true
            register(f, "card.\(key)") { [weak self] field in
                if field.stringValue != value { self?.run("plan.update", ["id": id, key: .string(field.stringValue)]) }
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
        let length = c.length?.seconds ?? 0
        let limit = PlanCard.maxLength.seconds
        let seconds = ScrubNumberField(range: 0...min(limit, max(120, length * 2)), limits: 0...limit, step: 0.5, width: 76)
        seconds.shy = false
        seconds.formatValue = { $0 == 0 ? "" : Self.number($0) + " s" }
        seconds.parseValue = { [weak self, weak seconds] text in
            let value = text.lowercased().hasSuffix("s") ? String(text.dropLast()) : text
            guard let n = text.isEmpty ? 0 : Self.number(value), (0...PlanCard.maxLength.seconds).contains(n) else {
                self?.owner?.show("Enter up to 86,400 seconds or clear the length.")
                return nil
            }
            if let seconds, n + seconds.coarseStep > seconds.range.upperBound {
                seconds.range = 0...min(limit, 2 * n)
            }
            return n
        }
        seconds.value = length
        seconds.placeholderString = "Any"
        seconds.setAccessibilityLabel("Shot length in seconds")
        register(seconds, "card.length") { [weak self] n, final in
            guard final, n != length else { return }
            self?.run("plan.update", ["id": id, "length": .number(n)])
        }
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
        return [text("what", "What", c.what, lines: 4), NSStackView(views: [fixed(label("Shot"), 54), shot, presets]), text("camera", "Camera", c.camera),
                NSStackView(views: [fixed(label("Length"), 54), seconds, NSView(), must]), text("feel", "Feel", c.feel, lines: 4), text("notes", "Notes", c.notes, lines: 5)]
    }

    private func take(_ t: PlanCard.Take, shot: PlanCard, in p: Project) {
        let card = JSONValue.string(shot.id.raw)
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
        if !suggested, shot.suggested == nil, let a, !a.isHyperFrames {
            let button = action("take.add.\(t.id)", "Add at playhead") { [weak self] _ in
                guard let owner = self?.owner, let session = owner.openSession else { return }
                owner.start { await owner.addTake(t.id, of: shot.id, in: session) }
            }
            (button.isEnabled, button.toolTip) = (owner?.fits(t) == true, owner?.unfit(t))
            line.addArrangedSubview(button)
        }
        line.addArrangedSubview(action(suggested ? "take.drop.\(t.id)" : "take.off.\(t.id)", suggested ? "Dismiss" : "Detach") { [weak self] _ in
            self?.run("plan.detach", ["card": card, "takes": .array([.string(t.id.raw)])])
        })
        full(line)
        guard let a, a.layer == nil else { return }
        let strip: PlanTake
        if let previous = strips[t.id], previous.asset == a {
            strip = previous
            strip.update(t)
        } else {
            strip = PlanTake(t, asset: a, package: owner?.window?.representedURL)
            strips[t.id] = strip
        }
        strip.preview = { [weak self] image in
            guard let self, let open else { return }
            owner?.planPlace.board.skim = image.map { (open, $0) }
        }
        strip.mark = { [weak self] from, to in
            var args = ["card": card, "take": JSONValue.string(t.id.raw)]
            if let from { args["from"] = .number(from) }
            if let to { args["to"] = .number(to) }
            self?.run("plan.attach", args)
        }
        strip.locate = { [weak self] in self?.owner?.mediaPanel.locate(a) }
        full(strip)
    }

    func updateTakeAvailability() {
        guard let owner, let shot = project?.plan.first(where: { $0.id == open }) else { return }
        for t in shot.takes {
            guard let button = controls["take.add.\(t.id)"] else { continue }
            (button.isEnabled, button.toolTip) = (owner.fits(t), owner.unfit(t))
        }
    }

    /// Every way to give a shot its footage, in one menu: look for it, a file that came in lately,
    /// or what is selected on the timeline.
    private func addTake(to shot: PlanCard, in p: Project) -> NSView {
        let menu = SoftPopUp(frame: .zero, pullsDown: true)
        menu.addItem(withTitle: "Add take")
        menu.setAccessibilityLabel("Add take")
        menu.addItem(withTitle: "Find in Footage…")
        let files = Array(p.media.filter { !$0.isHyperFrames }.suffix(12).reversed())
        if !files.isEmpty { menu.menu?.addItem(.separator()) }
        for file in files {
            let item = NSMenuItem(title: file.name, action: nil, keyEquivalent: "")
            item.representedObject = file.id.raw
            menu.menu?.addItem(item)
        }
        menu.menu?.addItem(.separator())
        menu.addItem(withTitle: Self.selectedClips(0))
        menu.menu?.autoenablesItems = false
        menu.menu?.delegate = self
        register(menu, "card.file") { [weak self] b in
            guard let self, let item = (b as? NSPopUpButton)?.selectedItem else { return }
            if let id = item.representedObject as? String, let file = files.first(where: { $0.id.raw == id }) {
                owner?.attach(.library([file]), to: shot.id)
            } else if item.title == "Find in Footage…" {
                owner?.footagePlace.link.find(shot.id)
            } else if let clips = owner?.timeline.selection.sorted(), !clips.isEmpty {
                run("plan.attach", ["card": .string(shot.id.raw), "clips": .array(clips.map { .string($0.raw) })])
            }
        }
        menuNeedsUpdate(menu.menu!)
        return menu
    }

    private static func selectedClips(_ n: Int) -> String { "Selected clips (\(n))" }

    /// A shot that is on its way: it is the open one once it is there.
    func opens(_ id: EntityID) { coming = id }
    /// It was refused, so nobody waits for it.
    func gaveUp(_ id: EntityID) { if coming == id { coming = nil } }
    var waitsForCard: Bool { coming != nil }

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
        Task {
            guard await Sheets.run(panel, on: self.window, about: owner) == .OK, let url = panel.url else { return }
            if await writeChecklist(to: url, status: { owner?.show($0) }) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    func writeChecklist(to url: URL, status: (String) -> Void) async -> Bool {
        guard let owner else { return false }
        status("Saving the shot list…")
        do {
            _ = try await owner.call("plan.checklist", ["path": .string(url.path)])
            status("Shot list saved.")
            return true
        } catch let error as EditorError where error.code == .invalid {
            status(error.parameter == "path" ? "Use a name ending in .html, .txt or .md." : "Add a shot before saving the shot list.")
        } catch let error as EditorError where error.code == .io {
            status("Couldn’t save the shot list. Choose a folder you can write to.")
        } catch {
            status("Couldn’t save the shot list. Check that the film is open and try again.")
        }
        return false
    }

    // MARK: comments

    private func buildComments(_ p: Project, card: PlanCard? = nil) {
        let comments = card?.comments ?? p.comments
        let new = draftField("comment.new", adds: "comment", about: card?.id) { [weak self] s in
            guard let owner = self?.owner else { return nil }
            var args: [String: JSONValue] = ["text": .string(s), "time": .number(owner.timeline.playhead.seconds)]
            if let m = owner.timeline.rangeAtPlayhead { (args["time"], args["to"]) = (.number(m.start.seconds), .number(m.end.seconds)) }
            if let card { args = ["text": .string(s), "card": .string(card.id.raw)] }
            return ("comment.add", args)
        }
        new.placeholderString = card == nil ? "Comment at the playhead" : "Comment on this shot"
        let done = Toggle(checkboxWithTitle: "Show resolved", target: nil, action: nil)
        done.state = resolvedToo ? .on : .off
        register(done, "comment.resolvedToo") { [weak self] b in
            self?.resolvedToo = (b as? NSButton)?.state == .on
            self?.refresh()
        }
        new.setContentHuggingPriority(.init(1), for: .horizontal)
        full(new)
        if comments.contains(where: \.resolved) { content.addArrangedSubview(done) }
        let shown = comments.filter { resolvedToo || !$0.resolved }.map { ($0, p.place(of: $0)) }.sorted { $0.1.range.start < $1.1.range.start }
        if shown.isEmpty, card == nil { full(wide("No open comments. Yours and your agent's appear here and on the ruler, and stay on their moment when the cut changes." + ((NSApp.delegate as? AppDelegate)?.glyphs(tool: "ui.comment").map { " \($0) adds one at the playhead." } ?? ""))) }
        for (c, at) in shown { full(commentView(c, at.range, at.there)) }
    }

    private func commentView(_ c: Comment, _ at: TimeRange, _ there: Bool) -> NSView {
        let id: JSONValue = .string(c.id.raw), color = c.by == nil ? Theme.you : Theme.agent
        let when = action("comment.go.\(c.id)", there ? MainWindowController.format(at.start) + (at.isEmpty ? "" : "–" + MainWindowController.format(at.end)) : "Cut from the film") { [weak self] _ in
            self?.run("player.seek", ["time": .number(at.start.seconds)])
        }
        let who = label(c.by ?? "You")
        who.textColor = color
        who.toolTip = who.stringValue
        who.lineBreakMode = .byTruncatingTail
        let resolve = action("comment.resolve.\(c.id)", c.resolved ? "Reopen" : "Resolve") { [weak self] _ in self?.run("comment.update", ["id": id, "resolved": .bool(!c.resolved)]) }
        let remove = action("comment.remove.\(c.id)", "Delete") { [weak self] _ in self?.run("comment.remove", ["ids": .array([id])]) }
        func says(_ s: String) -> NSTextField {
            let l = note(s)
            l.font = Theme.body
            l.textColor = c.resolved ? Theme.quiet : Theme.text
            l.isSelectable = true
            return l
        }
        // In the narrowest library a marked range leaves no room beside it for the buttons: they stand
        // under what they are about, and over the field, which has no buttons.
        let top = CommentHead(side == .cards ? nil : when, who), foot = NSStackView(views: [resolve, remove, NSView()])
        var rows: [NSView] = [top, says(c.text)]
        for r in c.replies { rows.append(says("\(r.by ?? "You"): \(r.text)")) }
        let answer = draftField("comment.reply.\(c.id)", adds: "reply", about: c.id, answers: true) { ("comment.reply", ["id": id, "text": .string($0)]) }
        answer.placeholderString = "Reply"
        rows += [foot, answer]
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

extension PlanPanel: NSMenuDelegate {
    /// The clips are selected in Edit, after this menu was made.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let n = owner?.timeline.selection.count ?? 0
        menu.items.last?.title = Self.selectedClips(n)
        menu.items.last?.isEnabled = n > 0
    }
}

/// The time of a comment and who wrote it: on one line where the whole name fits
/// beside the time, else the name has a line of its own.
private final class CommentHead: NSView {
    private let when: NSView?, who: NSTextField
    private let gap: CGFloat = 8

    init(_ when: NSView?, _ who: NSTextField) {
        (self.when, self.who) = (when, who)
        super.init(frame: .zero)
        for v in [when, who].compactMap({ $0 }) { addSubview(v) }
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var time: NSSize { when?.intrinsicContentSize ?? .zero }
    private var name: NSSize { let s = who.intrinsicContentSize; return NSSize(width: ceil(s.width), height: ceil(s.height)) }
    private var besides: Bool { when == nil || time.width + gap + name.width <= bounds.width }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: besides ? max(time.height, name.height) : time.height + 4 + name.height)
    }

    override func setFrameSize(_ size: NSSize) {
        let old = intrinsicContentSize.height
        super.setFrameSize(size)
        if intrinsicContentSize.height != old { invalidateIntrinsicContentSize() }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        when?.frame = NSRect(x: 0, y: besides ? ((bounds.height - time.height) / 2).rounded() : 0, width: min(bounds.width, time.width), height: time.height)
        let x = besides && when != nil ? time.width + gap : 0
        // A label's frame is wider than its words.
        who.frame = who.frame(forAlignmentRect: NSRect(x: x, y: besides ? ((bounds.height - name.height) / 2).rounded() : time.height + 4, width: min(name.width, max(0, bounds.width - x)), height: name.height))
    }
}

/// Size the text at its actual column width. While editing, show every line.
private final class PlanText: ParamField {
    var lines = 1 {
        didSet {
            guard lines > 1 else { return }
            usesSingleLineMode = false
            cell?.isScrollable = false
            cell?.wraps = true
            cell?.truncatesLastVisibleLine = true
            maximumNumberOfLines = lines
        }
    }

    override func setFrameSize(_ size: NSSize) {
        let old = bounds.width
        super.setFrameSize(size)
        if lines > 1 && size.width != old { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
        guard lines > 1 else { return super.intrinsicContentSize }
        let width = max(160, bounds.width - 16), font = font ?? Theme.body
        let text = (currentEditor()?.string ?? stringValue) as NSString
        let rect = text.boundingRect(with: NSSize(width: width, height: 100_000), options: .usesLineFragmentOrigin, attributes: [.font: font])
        let limit = ceil(font.ascender - font.descender + font.leading) * CGFloat(lines)
        let height = currentEditor() == nil ? min(limit, rect.height) : rect.height
        return NSSize(width: NSView.noIntrinsicMetric, height: max(26, ceil(height) + 10))
    }

    override func becomeFirstResponder() -> Bool {
        if lines > 1 { maximumNumberOfLines = 0; invalidateIntrinsicContentSize() }
        return super.becomeFirstResponder()
    }

    override func textDidEndEditing(_ n: Notification) {
        super.textDidEndEditing(n)
        if lines > 1 { maximumNumberOfLines = lines; invalidateIntrinsicContentSize() }
    }
}

/// A card: filled when there is footage, dashed while there is none.
final class CardBox: NSView {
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
