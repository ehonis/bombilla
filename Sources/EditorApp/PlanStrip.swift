import AppKit
import EditorCore
import EditorKit

/// The plan above the timeline, at the timeline's scale: every card at the
/// time it was planned for, and under it, joined by a line, where its clips
/// are in the cut. A card without footage is an empty dashed box.
///
/// Click a card to choose it, double-click to go to its clips or, without any, to the card itself, click the
/// word Plan to go to the cards themselves, drag it to another place in the plan, drop footage on it.
@MainActor
final class PlanStrip: NSView, TakesKeys {
    weak var owner: MainWindowController?
    private(set) var plan = PlanComparison()
    var spoken: [EntityID: StripCard] = [:]
    private var spans: [EntityID: [(start: Time, end: Time)]] = [:]
    /// The card open in Plan.
    var selected: EntityID? { didSet { if selected != oldValue { needsDisplay = true } } }
    /// `take`: which of its takes is held over the timeline. `at`: the mouse in the window.
    var drag: (card: EntityID, from: CGFloat, x: CGFloat, placing: Bool, take: Int, at: NSPoint)?
    private var target: EntityID?

    static let height: CGFloat = 70
    private let top: CGFloat = 4, cardHeight: CGFloat = 42, header = TimelineView.headerWidth

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Planned shots")
        registerForDraggedTypes([.fileURL, MediaPoolPanel.fileType, MediaPoolPanel.layerType])
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    /// The card the keyboard is on, while the strip has it.
    private(set) var cursor: EntityID? { didSet { needsDisplay = true } }
    private var cursorRow: Int? { plan.rows.firstIndex { $0.card.id == cursor } }

    override func becomeFirstResponder() -> Bool {
        cursor = plan.rows.first { $0.card.id == selected }?.card.id ?? plan.rows.first?.card.id
        reveal()
        return super.becomeFirstResponder()
    }

    func takes(_ key: String) -> Bool { !plan.rows.isEmpty && ["left", "right", "space", "return"].contains(key) }

    override func keyDown(with e: NSEvent) {
        let key = Self.normalizedKey(e)
        guard takes(key) else { return super.keyDown(with: e) }
        // Its card may have been removed meanwhile.
        guard let i = cursorRow else { cursor = plan.rows.first?.card.id; return reveal() }
        guard key == "left" || key == "right" else { owner?.showPlan(card: plan.rows[i].card.id); return }
        let to = i + (key == "left" ? -1 : 1)
        guard plan.rows.indices.contains(to) else { return }
        cursor = plan.rows[to].card.id
        reveal()
    }

    /// Scrolls the timeline, and the strip with it, to the card the keyboard is on.
    private func reveal() {
        guard let i = cursorRow, let timeline = owner?.timeline else { return }
        let r = plan.rows[i], left = timeline.xPosition(r.plannedStart), width = timeline.xPosition(r.plannedStart + r.plannedLength) - left
        let room = timeline.visibleRect.width - header
        timeline.scrollToVisible(NSRect(x: left - header - 12, y: timeline.visibleRect.minY, width: min(width, room - 24) + header + 24, height: 1))
    }

    func update(_ p: Project?, _ c: PlanComparison) {
        plan = c
        toolTip = c.summary
        spans = [:]
        if let p, !c.rows.isEmpty {
            let clips = Dictionary(p.tracks.flatMap(\.clips).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for r in c.rows {
                // Touching clips are one stretch.
                var out: [(start: Time, end: Time)] = []
                for clip in r.clips.compactMap({ clips[$0] }) {
                    if let last = out.last, clip.start <= last.end { out[out.count - 1].end = max(last.end, clip.end) } else { out.append((clip.start, clip.end)) }
                }
                spans[r.card.id] = out
            }
        }
        needsDisplay = true
    }

    /// Where the plan ends at its target lengths.
    var end: Time { plan.rows.filter { $0.state != .suggested }.map { $0.plannedStart + $0.plannedLength }.max() ?? .zero }

    private func x(_ t: Time) -> CGFloat {
        guard let owner else { return 0 }
        return owner.timeline.xPosition(t) - (owner.timeline.scrollView?.contentView.bounds.minX ?? 0)
    }

    func rect(of r: PlanComparison.Row) -> NSRect {
        let a = x(r.plannedStart)
        // A suggested card takes no time in the plan: a tab where it would go.
        let w = r.state == .suggested ? 16 : max(3, x(r.plannedStart + r.plannedLength) - a - 2)
        return NSRect(x: a + (r.state == .suggested ? -9 : 1), y: top, width: w, height: cardHeight)
    }

    private func row(at p: NSPoint) -> PlanComparison.Row? {
        guard p.x >= header else { return nil }
        let hit = plan.rows.filter { rect(of: $0).insetBy(dx: -1, dy: -top).contains(p) }
        return hit.first { $0.state == .suggested } ?? hit.first
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: header, y: 0, width: bounds.width - header, height: bounds.height).clip()
        for r in plan.rows { drawSpans(r) }
        for r in plan.rows where r.state != .suggested { drawCard(r) }
        for r in plan.rows where r.state == .suggested { drawCard(r) }
        if let d = drag, !d.placing, abs(d.x - d.from) > 4 {
            let at = place(d.x, moving: d.card)
            Theme.you.setFill()
            NSBezierPath(roundedRect: NSRect(x: at.line - 1.5, y: 1, width: 3, height: cardHeight + 8), xRadius: 1.5, yRadius: 1.5).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let missing = plan.missing.count
        NSAttributedString(string: "Plan", attributes: [.foregroundColor: Theme.text, .font: Theme.font(12, .medium)]).draw(at: NSPoint(x: 14, y: 8))
        NSAttributedString(string: missing > 0 ? "\(missing) to shoot" : "Nothing to shoot", attributes: [
            .foregroundColor: missing > 0 ? Theme.quiet : Theme.faint, .font: Theme.font(11, .medium)]).draw(at: NSPoint(x: 14, y: 25))
        if let target = plan.target {
            let s = "\(Int(plan.estimatedLength.seconds.rounded())) / \(Int(target.seconds.rounded())) s"
            let over = plan.estimatedLength > target || plan.cutLength > target
            NSAttributedString(string: s, attributes: [.foregroundColor: over ? Theme.wrong : Theme.quiet, .font: Theme.digits(11)])
                .draw(with: NSRect(x: 14, y: 42, width: header - 16, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            let at = x(target)
            if at > header && at <= bounds.width {
                // Gray: a second amber line here looked like the playhead.
                Theme.quiet.setFill()
                NSRect(x: at - 1, y: 0, width: 2, height: bounds.height).fill()
            }
        }
    }

    private func drawCard(_ r: PlanComparison.Row) {
        let rect = rect(of: r)
        defer { if r.card.id == cursor { FocusRing.draw(on: self, in: rect.insetBy(dx: 1, dy: 1), radius: 8, onAccent: true) } }
        guard rect.maxX > header, rect.minX < bounds.width else { return }
        let picked = selected == r.card.id || target == r.card.id, empty = r.state == .missing || r.state == .suggested
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        (empty ? Theme.pane : Theme.control).setFill()
        shape.fill()
        if r.card.length == nil, r.state != .suggested {
            PlanBar.hatch(NSRect(x: rect.minX + 5, y: rect.minY + 1, width: max(0, rect.width - 10), height: 4))
        }
        if picked || empty {
            shape.lineWidth = picked ? 2 : r.state == .suggested ? 1.25 : 1
            if empty, !picked || r.state == .suggested { shape.setLineDash([4, 3], count: 2, phase: 0) }
            (r.state == .suggested ? Theme.agent : picked ? Theme.you : Theme.quiet.withAlphaComponent(0.6)).setStroke()
            shape.stroke()
        }
        if r.state == .suggested {
            NSAttributedString(string: "✦", attributes: [.foregroundColor: Theme.agent, .font: Theme.font(11)]).draw(at: NSPoint(x: rect.minX + 3, y: rect.minY + 13))
            return
        }
        // Text starts where the card does, or at the edge it is scrolled past.
        let left = max(rect.minX, header) + 9, room = rect.maxX - left - 6
        guard room > 8 else { return }
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let title = NSMutableAttributedString(string: r.number.map(String.init) ?? "", attributes: [.foregroundColor: Theme.quiet, .font: Theme.digits(11, .semibold)])
        if room > 34 { title.append(NSAttributedString(string: "  " + (r.card.mustHave ? "★ " : "") + r.card.what, attributes: [.foregroundColor: Theme.text, .font: Theme.font(11.5, .semibold)])) }
        title.draw(with: NSRect(x: left, y: rect.minY + 6, width: room, height: 15), options: options)
        guard room > 40 else { return }
        let below: String = switch r.state {
        case .missing: "To shoot" + (r.card.takes.isEmpty ? (r.card.shot.isEmpty ? "" : " · " + r.card.shot) : " · ✦ suggestion")
        case .filmed, .footage: PlanBoard.state(r)
        default: r.difference.map { Self.difference($0) } ?? r.card.shot
        }
        NSAttributedString(string: below, attributes: [.foregroundColor: Theme.quiet, .font: Theme.font(10.5)])
            .draw(with: NSRect(x: left, y: rect.minY + 22, width: room, height: 14), options: options)
    }

    /// "1.2 s longer than planned"
    static func difference(_ d: Time) -> String {
        abs(d.seconds) < 0.1 ? "As long as planned" : String(format: "%.1f s %@ than planned", abs(d.seconds), d.seconds > 0 ? "longer" : "shorter")
    }

    /// Where the card's clips are, and the way there from its planned place.
    private func drawSpans(_ r: PlanComparison.Row) {
        guard let own = spans[r.card.id], let first = own.first else { return }
        let on = selected == r.card.id, y = Self.height - 9, from = rect(of: r)
        // A card whose clips are elsewhere is joined to them by a stronger line.
        let line = NSBezierPath(), a = NSPoint(x: from.minX + 12, y: from.maxY), b = NSPoint(x: x(first.start) + 12, y: y)
        line.move(to: a)
        line.curve(to: b, controlPoint1: NSPoint(x: a.x, y: a.y + 8), controlPoint2: NSPoint(x: b.x, y: b.y - 8))
        line.lineWidth = r.moved ? 2 : 1.5
        (on ? Theme.you : r.moved ? Theme.quiet : Theme.controlHover).setStroke()
        line.stroke()
        (on ? Theme.you : r.moved ? Theme.quiet : Theme.controlHover).setFill()
        for s in own {
            let a = x(s.start), b = x(s.end)
            if b > header, a < bounds.width { NSBezierPath(roundedRect: NSRect(x: a + 2, y: y, width: max(2, b - a - 4), height: 4), xRadius: 2, yRadius: 2).fill() }
        }
    }

    // MARK: mouse

    /// The place in the plan a card dropped at `x` gets, and where the line showing it goes.
    private func place(_ px: CGFloat, moving id: EntityID) -> (index: Int, line: CGFloat) {
        let others = plan.rows.filter { $0.card.id != id }
        let i = others.firstIndex { $0.state != .suggested && rect(of: $0).midX > px } ?? others.count
        let line = i < others.count ? rect(of: others[i]).minX - 1 : (others.last.map { rect(of: $0).maxX } ?? header) + 1
        // Scrolled sideways, its place may be out of view: the line stays at that end.
        return (i, min(max(line, header + 2), bounds.width - 2))
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let r = row(at: p) else {
            if p.x < header { owner?.showPlan(card: selected) }
            return
        }
        // It is open in Plan, for when the person goes there.
        owner?.planPanel.show(card: r.card.id)
        if e.clickCount == 2 { goTo(r) } else { drag = (r.card.id, p.x, p.x, false, 0, e.locationInWindow) }
    }

    override func mouseDragged(with e: NSEvent) {
        followCard(e)
    }

    override func mouseUp(with e: NSEvent) {
        followCard(e)
        guard let d = drag else { return }
        drag = nil
        needsDisplay = true
        if d.placing {
            if owner?.timeline.drop != nil { _ = owner?.timeline.releaseDrop() }
            return
        }
        let at = place(d.x, moving: d.card).index
        guard abs(d.x - d.from) > 4, at != plan.rows.firstIndex(where: { $0.card.id == d.card }) else { return }
        guard let owner, let session = owner.openSession else { return }
        Task { _ = await owner.callTool("plan.move", in: session, .object(["id": .string(d.card.raw), "index": .number(Double(at))])) }
    }

    /// What a right-click on a card offers: for the card it was opened on, in the film that was open then.
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let r = row(at: convert(e.locationInWindow, from: nil)), let owner, let session = owner.openSession else { return nil }
        owner.planPanel.show(card: r.card.id)
        let m = NSMenu(), film = owner.film
        m.autoenablesItems = false
        m.addItem(ShotAction("Open in Plan") { [weak owner] in owner?.showPlan(card: r.card.id) })
        if r.start != nil { m.addItem(ShotAction("Go to Its Clips") { [weak self] in self?.goTo(r) }) }
        // As on the card in Plan: the first that can go in, named when it is a later one, else why none can.
        let takes = r.card.takes.filter { $0.suggested == nil }, n = takes.firstIndex { owner.fits($0) }
        if let first = takes.first {
            let add = ShotAction(n.map { $0 > 0 ? "Add Take \($0 + 1) at Playhead" : "Add Its Take at Playhead" } ?? "Add Its Take at Playhead") { [weak owner] in
                if let n { owner?.start(for: film) { [weak owner] in await owner?.addTake(takes[n].id, of: r.card.id, in: session) } }
            }
            add.isEnabled = n != nil
            if n != 0, let why = owner.unfit(first) { add.toolTip = n == nil ? why : "Take 1: " + why }
            m.addItem(add)
        }
        return m
    }

    /// Shows the card's clips, or the card itself where it has none yet.
    func goTo(_ r: PlanComparison.Row) {
        guard let owner else { return }
        guard let start = r.start else { return owner.showPlan(card: r.card.id) }
        owner.timeline.select(r.clips)
        owner.timeline.reveal(Set(r.clips))
        Task { await owner.runTool("player.seek", .object(["time": .number(start.seconds)])) }
    }

    // MARK: dropping footage on a card

    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        let files = (owner?.project).flatMap { p in MediaPoolPanel.drop(s.draggingPasteboard, in: p).map { $0.promise(in: p) } } ?? .nothing
        target = files == .nothing ? nil : row(at: convert(s.draggingLocation, from: nil))?.card.id
        needsDisplay = true
        return target == nil ? [] : .copy
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingExited(_ s: NSDraggingInfo?) { target = nil; needsDisplay = true }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        defer { target = nil; needsDisplay = true }
        guard let card = target, let owner else { return false }
        guard let p = owner.project, let files = MediaPoolPanel.drop(s.draggingPasteboard, in: p) else { return false }
        owner.attach(files, to: card)
        return true
    }
}

extension MainWindowController {
    /// Goes to Plan, to a card when given.
    func showPlan(card: EntityID?) {
        planPanel.show(card: card)
        showTab("Plan")
    }

    func showComment(_ id: EntityID?) {
        commentsPanel.show(comment: id)
        showTab("Comments")
    }

    /// The board and strip share the same source marks. New files come in whole.
    func attach(_ files: MediaPoolPanel.Drop, to card: EntityID) {
        guard let session = openSession else { return }
        Task {
            switch files {
            case .library(let assets):
                _ = await perform(assets.map { $0.attach(to: card) }, in: session)
            case .files(let urls, let layers):
                var ids = layers
                if !urls.isEmpty, let r = await callTool("media.import", in: session, .object(["paths": .array(urls.map { .string($0.path) })])) {
                    let files = (r["added"]?.arrayValue ?? []) + (r["alreadyInPool"]?.arrayValue ?? [])
                    ids += files.compactMap { $0["id"]?.stringValue }.map { EntityID($0) }
                    sayFailed(r)
                }
                if !ids.isEmpty { _ = await perform(ids.map { AttachToCard(card: card, media: $0) }, in: session) }
            }
        }
    }

    /// Asks for a comment in a small popover anchored at the playhead or marked range.
    func askForComment(at time: Time? = nil, clip: EntityID? = nil) {
        guard let session = openSession, go(to: .edit) else { return }
        let range = time == nil ? timeline.rangeAtPlayhead : nil
        let targetTime = range?.start ?? time ?? timeline.playhead
        let heading = if let range {
            "Comment on \(Self.format(range.start))–\(Self.format(range.end))"
        } else {
            "Comment at \(Self.format(targetTime))"
        }
        let anchor = timeline.commentAnchorRect(at: targetTime)
        let moment = [project?.id.raw, "\(targetTime.ticks)", range.map { "\($0.end.ticks)" }, clip?.raw].compactMap { $0 }.joined(separator: " ")
        CommentPopover.show(relativeTo: anchor, of: timeline, heading: heading, moment: moment) { [weak self] text in
            var args: [String: JSONValue] = ["text": .string(text), "time": .number(targetTime.seconds)]
            if let range { args["to"] = .number(range.end.seconds) }
            if let clip { args["clip"] = .string(clip.raw) }
            Task {
                _ = await self?.callTool("comment.add", in: session, .object(args))
            }
        }
    }
}
