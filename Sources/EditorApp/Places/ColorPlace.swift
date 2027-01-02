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
/// clip and goes to it; with ⌘ or ⇧ it picks several, for one grade.
@MainActor
final class ClipStrip: NSView, TakesKeys {
    static let height: CGFloat = 82
    private static let pictureHeight: CGFloat = 54, space: CGFloat = 6, edge: CGFloat = 14
    let scroll = NSScrollView()
    private unowned let owner: MainWindowController
    private let films = Filmstrips()
    /// `middle` is a time in the file.
    private struct Shot {
        var id: String, label: String
        var start: Double, end: Double, middle: Double
        var url: URL?, still: Bool, rect: NSRect
    }
    private var clips: [Shot] = []
    private var cursor = 0 { didSet { needsDisplay = true } }
    /// Where a ⇧-click counts from: the clip last picked without it.
    private var anchor: String?

    init(_ owner: MainWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        scroll.documentView = self
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        films.onNew = { [weak self] in self?.needsDisplay = true }
        setAccessibilityElement(true)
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
        let track = p?.tracks.first { $0.kind == .main }
        let main = track?.clips ?? []
        var x = Self.edge
        clips = main.map { (c: Clip) -> Shot in
            let a = p?.media.first { $0.id == c.asset }
            let here = a?.info.video == nil ? nil : a?.here(package: package, small: true)
            let middle = c.sourceTime(at: c.start + Time(seconds: c.duration.seconds / 2))
            let look = p?.looks.first { $0.id == (c.look ?? track?.look) }
            let grade = look.map { $0.name + ($0.enabled ? "" : ", bypassed") } ?? "Original"
            let label = "\(a?.name ?? "Clip"), \(MainWindowController.format(c.start)), \(grade)"
            let video = a?.info.video
            let aspect = CGFloat(video?.width ?? 16) / CGFloat(max(1, video?.height ?? 9))
            let h = Self.pictureHeight
            let rect = NSRect(x: x, y: (Self.height - h) / 2, width: max(20, h * aspect), height: h)
            x = rect.maxX + Self.space
            return Shot(id: c.id.raw, label: label, start: c.start.seconds, end: c.end.seconds, middle: middle.seconds,
                        url: here.map { URL(fileURLWithPath: $0.path) }, still: a?.isImage == true, rect: rect)
        }
        cursor = min(cursor, max(0, clips.count - 1))
        frame.size = NSSize(width: max(scroll.contentSize.width, x + Self.edge - Self.space), height: Self.height)
        needsDisplay = true
        moved()
    }

    private var was: (Double, Set<String>)?
    /// Follows the playhead and the selection; called 30 times a second.
    func moved() {
        let t = owner.timeline.playhead.seconds, picked = Set(owner.timeline.selection.map(\.raw))
        guard was?.0 != t || was?.1 != picked else { return }
        let old = was.flatMap { w in clips.firstIndex { w.0 >= $0.start && w.0 < $0.end } }
        was = (t, picked)
        needsDisplay = true
        if let i = clips.firstIndex(where: { t >= $0.start && t < $0.end }), i != old { scrollToVisible(clips[i].rect.insetBy(dx: -40, dy: 0)) }
    }

    override func draw(_ dirty: NSRect) {
        films.playing = owner.runtime.player.isPlaying
        films.begin()
        let t = owner.timeline.playhead.seconds
        for (i, c) in clips.enumerated() where c.rect.insetBy(dx: -4, dy: 0).intersects(visibleRect) {
            let r = c.rect, shape = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            var picture = r
            Theme.raised.setFill()
            r.fill()
            if let url = c.url, let image = films.picture(url, at: c.middle, level: 0, still: c.still), let g = NSGraphicsContext.current?.cgContext {
                picture = fittedPicture(CGSize(width: image.width, height: image.height), in: r)
                g.saveGState()
                g.translateBy(x: 0, y: 2 * r.midY)
                g.scaleBy(x: 1, y: -1)
                g.draw(image, in: picture)
                g.restoreGState()
            }
            if t >= c.start, t < c.end {
                Theme.you.setFill()
                let part = CGFloat((t - c.start) / max(0.001, c.end - c.start))
                NSRect(x: picture.minX + picture.width * part - 1, y: picture.minY, width: 2, height: picture.height).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            if cursor == i { FocusRing.draw(on: self, in: picture.insetBy(dx: -6, dy: -6), radius: 7) }
            if was?.1.contains(c.id) == true {
                let o = NSBezierPath(roundedRect: picture.insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4)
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
    func middle(of id: String) -> NSPoint? { clips.first { $0.id == id }.map { NSPoint(x: $0.rect.midX, y: $0.rect.midY) } }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let more = e.modifierFlags.intersection([.command, .shift])
        guard let i = clips.firstIndex(where: { $0.rect.contains(p) }) else {
            if more.isEmpty { owner.timeline.select([]) }
            return
        }
        if more.isEmpty { choose(i, start: false) } else { add(i, range: more.contains(.shift)) }
    }

    /// The frame under inspection stays: only the selection grows or shrinks.
    private func add(_ i: Int, range: Bool) {
        cursor = i
        let id = clips[i].id
        var picked = was?.1 ?? []
        if range, let from = clips.firstIndex(where: { $0.id == anchor }) ?? clips.firstIndex(where: { picked.contains($0.id) }) {
            anchor = clips[from].id
            picked = Set(clips[min(from, i)...max(from, i)].map(\.id))
        } else {
            picked.formSymmetricDifference([id])
            anchor = picked.contains(id) ? id : nil
        }
        owner.timeline.select(picked.sorted().map { .init($0) })
        moved()
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        let p = convert(e.locationInWindow, from: nil)
        guard let i = clips.firstIndex(where: { $0.rect.contains(p) }) else { return nil }
        // Like on the timeline: a clip of the selection keeps it.
        if was?.1.contains(clips[i].id) != true {
            (cursor, anchor) = (i, clips[i].id)
            owner.timeline.select([.init(clips[i].id)])
            moved()
        }
        let m = NSMenu()
        owner.addGradeItems(to: m)
        return m
    }

    private func choose(_ i: Int, start: Bool) {
        guard clips.indices.contains(i) else { return }
        (cursor, anchor) = (i, clips[i].id)
        scrollToVisible(clips[i].rect)
        let c = clips[i], t = owner.timeline.playhead.seconds
        owner.timeline.select([.init(c.id)])
        // A click in the current clip keeps the frame under inspection.
        if start || t < c.start || t >= c.end { Task { await owner.runTool("player.seek", .object(["time": .number(c.start)])) } }
    }

    override var acceptsFirstResponder: Bool { !clips.isEmpty }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
    override func becomeFirstResponder() -> Bool {
        guard !clips.isEmpty else { return false }
        cursor = clips.firstIndex { was?.1.contains($0.id) == true } ?? 0
        scrollToVisible(clips[cursor].rect)
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    func takes(_ key: String) -> Bool { !clips.isEmpty && ["left", "right", "return"].contains(key) }

    override func keyDown(with e: NSEvent) {
        let key = Self.normalizedKey(e)
        guard takes(key) else { return super.keyDown(with: e) }
        if key == "return" { return choose(cursor, start: true) }
        cursor = min(clips.count - 1, max(0, cursor + (key == "left" ? -1 : 1)))
        scrollToVisible(clips[cursor].rect.insetBy(dx: -4, dy: 0))
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func accessibilityValue() -> Any? { clips.indices.contains(cursor) ? clips[cursor].label : nil }

    override func accessibilityChildren() -> [Any]? {
        clips.map { c in
            ChoiceElement.picture(c.label, selected: was?.1.contains(c.id) == true, frame: c.rect, in: self) { [weak self] in
                guard let self, let index = clips.firstIndex(where: { $0.id == c.id }) else { return }
                choose(index, start: true)
            }
        }
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        (accessibilityChildren() as? [ChoiceElement])?.filter { $0.isAccessibilitySelected() }
    }
}
