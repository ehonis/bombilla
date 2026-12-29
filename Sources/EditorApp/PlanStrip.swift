import AppKit
import EditorCore
import EditorKit

/// The plan above the timeline, at the timeline's scale: every card at the
/// time it was planned for, and under it, joined by a line, where its clips
/// are in the cut. A card without footage is an empty dashed box.
///
/// Click a card to open it in the Plan panel, double-click to go to its
/// clips, drag it to another place in the plan, drop footage on it.
@MainActor
final class PlanStrip: NSView {
    weak var owner: MainWindowController?
    private(set) var plan = PlanComparison()
    private var spans: [EntityID: [(start: Time, end: Time)]] = [:]
    /// The card open in the Plan panel.
    var selected: EntityID? { didSet { if selected != oldValue { needsDisplay = true } } }
    private var drag: (card: EntityID, from: CGFloat, x: CGFloat)?
    private var target: EntityID?

    static let height: CGFloat = 62
    private let top: CGFloat = 5, cardHeight: CGFloat = 36, header: CGFloat = 96

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, MediaPoolPanel.layerType])
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Neighbours look different, and a card has one colour everywhere.
    static func color(_ index: Int) -> NSColor {
        NSColor(hue: (0.55 + CGFloat(index) * 0.381966).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: 0.82, alpha: 1)
    }

    static let missing = NSColor.systemOrange

    func update(_ p: Project?, _ c: PlanComparison) {
        plan = c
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
        NSColor(white: 0.095, alpha: 1).setFill()
        bounds.fill()
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: header, y: 0, width: bounds.width - header, height: bounds.height).clip()
        for (i, r) in plan.rows.enumerated() { drawSpans(i, r) }
        for (i, r) in plan.rows.enumerated() where r.state != .suggested { drawCard(i, r) }
        for (i, r) in plan.rows.enumerated() where r.state == .suggested { drawCard(i, r) }
        if let d = drag, abs(d.x - d.from) > 4 {
            let at = place(d.x, moving: d.card)
            NSColor.white.setFill()
            NSRect(x: at.line - 1, y: 1, width: 2, height: cardHeight + 8).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let missing = plan.missing.count
        NSAttributedString(string: "Plan", attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11, weight: .medium)]).draw(at: NSPoint(x: 8, y: 7))
        NSAttributedString(string: missing > 0 ? "\(missing) missing" : "all there", attributes: [
            .foregroundColor: missing > 0 ? Self.missing : NSColor.tertiaryLabelColor, .font: NSFont.systemFont(ofSize: 11)]).draw(at: NSPoint(x: 8, y: 23))
        NSAttributedString(string: "in the cut", attributes: [.foregroundColor: NSColor.tertiaryLabelColor, .font: NSFont.systemFont(ofSize: 9)]).draw(at: NSPoint(x: 8, y: Self.height - 14))
    }

    private func drawCard(_ i: Int, _ r: PlanComparison.Row) {
        let rect = rect(of: r)
        guard rect.maxX > header, rect.minX < bounds.width else { return }
        let color = r.state == .missing ? Self.missing : r.state == .suggested ? TimelineView.agentColor : Self.color(i)
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 4, yRadius: 4)
        (r.state == .suggested ? NSColor(white: 0.095, alpha: 1) : color.withAlphaComponent(r.state == .inCut ? 0.5 : r.state == .footage ? 0.16 : 0.06)).setFill()
        shape.fill()
        shape.lineWidth = selected == r.card.id || target == r.card.id ? 2.5 : 1.25
        if r.state == .missing || r.state == .suggested { shape.setLineDash([4, 3], count: 2, phase: 0) }
        (selected == r.card.id || target == r.card.id ? NSColor.white : color).setStroke()
        shape.stroke()
        if r.state == .suggested {
            NSAttributedString(string: "✦", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 11)]).draw(at: NSPoint(x: rect.minX + 3, y: rect.minY + 10))
            return
        }
        // Text starts where the card does, or at the edge it is scrolled past.
        let left = max(rect.minX, header) + 6, room = rect.maxX - left - 4
        guard room > 8 else { return }
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        let title = (r.card.mustHave ? "★ " : "") + "\(i + 1)" + (room > 34 ? "  " + r.card.what : "")
        NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
            .draw(with: NSRect(x: left, y: rect.minY + 4, width: room, height: 14), options: options)
        guard room > 40 else { return }
        let below: String = switch r.state {
        case .missing: r.card.takes.isEmpty ? "no footage" + (r.card.shot.isEmpty ? "" : " · " + r.card.shot) : "no footage · ✦ suggestion"
        case .footage: "not in the cut"
        default: r.difference.map { Self.difference($0) } ?? r.card.shot
        }
        let off = r.state == .inCut && (r.difference.map { abs($0.seconds) >= 1 } ?? false)
        NSAttributedString(string: below, attributes: [.foregroundColor: r.state == .missing ? Self.missing : off ? NSColor.systemYellow : NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 10)])
            .draw(with: NSRect(x: left, y: rect.minY + 19, width: room, height: 13), options: options)
    }

    /// "+1.2 s", "as planned"
    static func difference(_ d: Time) -> String {
        abs(d.seconds) < 0.1 ? "as planned" : String(format: "%+.1f s", d.seconds)
    }

    /// Where the card's clips are, and the way there from its planned place.
    private func drawSpans(_ i: Int, _ r: PlanComparison.Row) {
        guard let own = spans[r.card.id], let first = own.first else { return }
        let color = Self.color(i), y = Self.height - 8, from = rect(of: r)
        color.setFill()
        for s in own {
            let a = x(s.start), b = x(s.end)
            if b > header, a < bounds.width { NSBezierPath(roundedRect: NSRect(x: a + 0.5, y: y, width: max(2, b - a - 1), height: 5), xRadius: 2, yRadius: 2).fill() }
        }
        let line = NSBezierPath()
        line.move(to: NSPoint(x: from.minX + 4, y: from.maxY))
        line.line(to: NSPoint(x: x(first.start) + 4, y: y))
        line.lineWidth = r.moved ? 2 : 1
        color.withAlphaComponent(r.moved ? 1 : 0.6).setStroke()
        line.stroke()
    }

    // MARK: mouse

    /// The place in the plan a card dropped at `x` gets, and where the line showing it goes.
    private func place(_ px: CGFloat, moving id: EntityID) -> (index: Int, line: CGFloat) {
        let others = plan.rows.filter { $0.card.id != id }
        let i = others.firstIndex { $0.state != .suggested && rect(of: $0).midX > px } ?? others.count
        let line = i < others.count ? rect(of: others[i]).minX - 1 : (others.last.map { rect(of: $0).maxX } ?? header) + 1
        return (i, line)
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let r = row(at: p) else {
            if p.x < header { owner?.showPlan(card: nil) }
            return
        }
        owner?.showPlan(card: r.card.id)
        if e.clickCount == 2 { goTo(r) } else { drag = (r.card.id, p.x, p.x) }
    }

    override func mouseDragged(with e: NSEvent) {
        drag?.x = convert(e.locationInWindow, from: nil).x
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let d = drag else { return }
        drag = nil
        needsDisplay = true
        let at = place(d.x, moving: d.card).index
        guard abs(d.x - d.from) > 4, at != plan.rows.firstIndex(where: { $0.card.id == d.card }) else { return }
        Task { await owner?.runTool("plan.move", .object(["id": .string(d.card.raw), "index": .number(Double(at))])) }
    }

    /// Shows the card's clips.
    func goTo(_ r: PlanComparison.Row) {
        guard let owner, let start = r.start else { return }
        owner.timeline.select(r.clips)
        owner.timeline.reveal(Set(r.clips))
        Task { await owner.runTool("player.seek", .object(["time": .number(start.seconds)])) }
    }

    // MARK: dropping footage on a card

    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        target = row(at: convert(s.draggingLocation, from: nil))?.card.id
        needsDisplay = true
        return target == nil ? [] : .copy
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingExited(_ s: NSDraggingInfo?) { target = nil; needsDisplay = true }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        defer { target = nil; needsDisplay = true }
        guard let card = target, let owner else { return false }
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let layers = (s.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: MediaPoolPanel.layerType) }
        guard !urls.isEmpty || !layers.isEmpty else { return false }
        Task { await owner.attach(files: urls, media: layers, to: card) }
        return true
    }
}

extension MainWindowController {
    /// Opens the Plan panel, on a card when given.
    func showPlan(card: EntityID?) {
        planPanel.show(card: card)
        showTab("Plan")
    }

    func showComment(_ id: EntityID?) {
        planPanel.show(comment: id)
        showTab("Plan")
    }

    /// Attaches whole files to a card, adding them to the project first when they are new.
    func attach(files: [URL], media: [String] = [], to card: EntityID) async {
        var ids = media
        if !files.isEmpty, let r = await callTool("media.import", .object(["paths": .array(files.map { .string($0.path) })])) {
            ids += ((r["added"]?.arrayValue ?? []) + (r["alreadyInPool"]?.arrayValue ?? [])).compactMap { $0["id"]?.stringValue }
        }
        guard !ids.isEmpty else { return }
        await runTool("batch.apply", .object(["commands": .array(ids.map {
            .object(["name": .string("plan.attach"), "args": .object(["card": .string(card.raw), "media": .string($0)])])
        })]))
    }

    /// Asks for a comment on the playhead, the marked range or the clip under it.
    func askForComment(at time: Time? = nil, clip: EntityID? = nil) {
        let range = time == nil ? timeline.markedRange : nil
        guard let text = Ask.text(range == nil ? "Comment on this moment" : "Comment on the marked range", "") else { return }
        var args: [String: JSONValue] = ["text": .string(text), "time": .number((range?.start ?? time ?? timeline.playhead).seconds)]
        if let range { args["to"] = .number(range.end.seconds) }
        if let clip { args["clip"] = .string(clip.raw) }
        Task { await runTool("comment.add", .object(args)) }
    }
}
