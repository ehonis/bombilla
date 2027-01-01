import AppKit
import EditorCore
import EditorKit

/// Where the film gets its colors: a large picture, the clips of the cut under
/// it, and the controls beside it.
@MainActor
final class ColorPlace: Place {
    let name = PlaceName.color
    let view: NSView
    let controls: TabbedPane
    let strip: ClipStrip
    private let columns: Columns, slot = NSView()
    private unowned let owner: MainWindowController
    private var keys: Any?

    init(_ owner: MainWindowController) {
        self.owner = owner
        controls = TabbedPane([("Grade", owner.inspector), ("Accent", owner.accentTab)])
        strip = ClipStrip(owner)
        let below = Pane()
        below.fill(strip.scroll)
        let middle = NSView()
        for v in [slot, below] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            middle.addSubview(v)
            v.leadingAnchor.constraint(equalTo: middle.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: middle.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            slot.topAnchor.constraint(equalTo: middle.topAnchor), slot.bottomAnchor.constraint(equalTo: below.topAnchor, constant: -Theme.gap),
            below.bottomAnchor.constraint(equalTo: middle.bottomAnchor), below.heightAnchor.constraint(equalToConstant: ClipStrip.height),
        ])
        columns = Columns(NSView(), middle, controls)
        columns.showsLeft = false
        view = columns
        controls.tab = owner.memory.tabs["color"] ?? "Grade"
        columns.onDrag = { [weak self] in
            self?.owner.memory.color = self?.columns.asked.right.map { Double($0) }
            self?.resized()
        }
        controls.onPick = { [weak self] in self?.owner.memory.tabs["color"] = $0 }
    }

    var actions: [NSView] { [owner.exportButton] }
    var showsPicture: Bool { true }
    /// There is no timeline here to see a cut on.
    func takes(_ keys: Keys) -> Bool { keys != .cut }
    var tabs: [String] { controls.names }
    var tab: String {
        get { controls.tab }
        set { controls.tab = newValue; owner.memory.tabs["color"] = controls.tab }
    }

    func willShow() {
        owner.stage.isBare = true
        slot.cover(owner.stage)
        strip.update()
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            let (down, code, again, number) = (e.type == .keyDown, e.charactersIgnoringModifiers, e.isARepeat, e.windowNumber)
            let bare = e.modifierFlags.intersection([.command, .option, .control]).isEmpty
            let took = MainActor.assumeIsolated { () -> Bool in
                guard let self, code == "\\" else { return false }
                // Let go is let go, whatever else is held or has the keys by then.
                if !down { let was = self.owner.isWithoutLooks; self.owner.look(without: false); return was }
                guard bare, number == self.owner.window?.windowNumber, !(self.owner.window?.firstResponder is NSText) else { return false }
                if !again { self.owner.look(without: true) }
                return true
            }
            return took ? nil : e
        }
    }

    func didHide() {
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        owner.look(without: false)
        owner.stage.handles = false
    }

    func update() { strip.update() }

    func resized() { columns.asked.right = owner.sideWidth(owner.memory.color) }
}

/// The clips of the cut in their order, one picture each. A click picks the
/// clip and goes to it.
@MainActor
final class ClipStrip: NSView {
    static let height: CGFloat = 82
    private static let size = CGSize(width: 96, height: 54), space: CGFloat = 6, edge: CGFloat = 14
    let scroll = NSScrollView()
    private unowned let owner: MainWindowController
    private let films = Filmstrips()
    /// `middle` is a time in the file.
    private struct Shot { var id: String, start: Double, end: Double, middle: Double, url: URL?, still: Bool }
    private var clips: [Shot] = []

    init(_ owner: MainWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        scroll.documentView = self
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        films.onNew = { [weak self] in self?.needsDisplay = true }
        setAccessibilityLabel("Clips of the cut")
        setAccessibilityRole(.list)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func lookAgain() {
        films.lookAgain()
        update()
    }

    func update() {
        let p = owner.project, package = owner.window?.representedURL
        let main = p?.tracks.first { $0.kind == .main }?.clips ?? []
        clips = main.map { (c: Clip) -> Shot in
            let a = p?.media.first { $0.id == c.asset }
            let here = a?.info.video == nil ? nil : a?.here(package: package, small: true)
            let middle = c.sourceTime(at: c.start + Time(seconds: c.duration.seconds / 2))
            return Shot(id: c.id.raw, start: c.start.seconds, end: c.end.seconds, middle: middle.seconds, url: here.map { URL(fileURLWithPath: $0.path) }, still: a?.isImage == true)
        }
        frame.size = NSSize(width: max(scroll.contentSize.width, 2 * Self.edge + CGFloat(clips.count) * (Self.size.width + Self.space) - Self.space), height: Self.height)
        needsDisplay = true
        moved()
    }

    private func rect(_ i: Int) -> NSRect {
        NSRect(origin: NSPoint(x: Self.edge + CGFloat(i) * (Self.size.width + Self.space), y: (Self.height - Self.size.height) / 2), size: Self.size)
    }

    private var was: (Double, Set<String>)?
    /// Follows the playhead and the selection; called 30 times a second.
    func moved() {
        let t = owner.timeline.playhead.seconds, picked = Set(owner.timeline.selection.map(\.raw))
        guard was?.0 != t || was?.1 != picked else { return }
        let old = was.flatMap { w in clips.firstIndex { w.0 >= $0.start && w.0 < $0.end } }
        was = (t, picked)
        needsDisplay = true
        if let i = clips.firstIndex(where: { t >= $0.start && t < $0.end }), i != old { scrollToVisible(rect(i).insetBy(dx: -40, dy: 0)) }
    }

    override func draw(_ dirty: NSRect) {
        films.playing = owner.runtime.player.isPlaying
        films.begin()
        let t = owner.timeline.playhead.seconds
        for (i, c) in clips.enumerated() where rect(i).insetBy(dx: -4, dy: 0).intersects(visibleRect) {
            let r = rect(i), shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            Theme.footage.setFill()
            r.fill()
            if let url = c.url, let image = films.picture(url, at: c.middle, level: 0, still: c.still), let g = NSGraphicsContext.current?.cgContext {
                let scale = max(r.width / CGFloat(image.width), r.height / CGFloat(image.height)), w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
                g.saveGState()
                g.translateBy(x: 0, y: 2 * r.midY)
                g.scaleBy(x: 1, y: -1)
                g.draw(image, in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
                g.restoreGState()
            }
            if t >= c.start, t < c.end {
                Theme.you.setFill()
                let part = CGFloat((t - c.start) / max(0.001, c.end - c.start))
                NSRect(x: r.minX + r.width * part - 1, y: r.minY, width: 2, height: r.height).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            if was?.1.contains(c.id) == true {
                let o = NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 6, yRadius: 6)
                o.lineWidth = 2
                Theme.you.setStroke()
                o.stroke()
            }
        }
        films.end()
        if clips.isEmpty {
            NSAttributedString(string: "The clips of the cut show here.", attributes: [.font: Theme.body, .foregroundColor: Theme.quiet]).draw(at: NSPoint(x: Self.edge, y: Self.height / 2 - 8))
        }
    }

    /// Where a clip is in the strip, for the self-test.
    func middle(of id: String) -> NSPoint? { clips.firstIndex { $0.id == id }.map { NSPoint(x: rect($0).midX, y: rect($0).midY) } }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let i = clips.indices.first(where: { rect($0).contains(p) }) else { return owner.timeline.select([]) }
        let c = clips[i], t = owner.timeline.playhead.seconds
        owner.timeline.select([.init(c.id)])
        // Within the clip already: the frame that is being looked at stays.
        if t < c.start || t >= c.end { Task { await owner.runTool("player.seek", .object(["time": .number(c.start)])) } }
    }
}
