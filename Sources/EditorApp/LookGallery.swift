import AppKit
import EditorCore
import MediaEngine

/// Saved looks as small pictures of the frame at the playhead, each with that
/// look on it. Defaults to a compact horizontal scrollable strip so sliders and
/// curves below are never clipped; can expand into a 4-column grid.
@MainActor
final class LookGallery: NSView, TakesKeys {
    /// The one the keyboard is on, while the gallery has it.
    private(set) var cursor = 0 { didSet { canvas.needsDisplay = true } }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { frame_ != nil }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }

    override func becomeFirstResponder() -> Bool {
        cursor = chosen.flatMap { names.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        canvas.scrollToVisible(canvas.tile(cursor))
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        canvas.hovered = nil
        canvas.needsDisplay = true
        return super.resignFirstResponder()
    }

    func takes(_ key: String) -> Bool { frame_ != nil && ["left", "right", "up", "down", "space", "return"].contains(key) }

    override func keyDown(with e: NSEvent) {
        let key = Self.normalizedKey(e)
        guard takes(key) else { return super.keyDown(with: e) }
        let columns = layoutMode == .strip ? 1 : 4
        guard let step = ["left": -1, "right": 1, "up": -columns, "down": columns][key] else { return canvas.use(cursor) }
        guard (0...names.count).contains(cursor + step) else { return }
        cursor += step
        canvas.hovered = cursor
        canvas.scrollToVisible(canvas.tile(cursor))
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    func tile(_ i: Int) -> NSRect { convert(canvas.tile(i), from: canvas) }


    /// The clip the pictures are of.
    struct Frame {
        var project: Project, clip: Clip, track: Int, at: Time, media: MediaContext
        /// The same picture: nothing to make again.
        func same(_ o: Frame?) -> Bool {
            guard let o else { return false }
            return o.project.settings == project.settings && o.clip.asset == clip.asset && o.clip.sourceStart == clip.sourceStart && o.clip.transform == clip.transform && o.at == at && o.project.media == project.media
        }
    }

    enum LayoutMode: String { case strip, grid }

    var onPick: ((String?) -> Void)?, onHover: ((String?) -> Void)?
    var onRename: ((String) -> Void)?, onReplace: ((String) -> Void)?, onDelete: ((String) -> Void)?
    /// Fires with the captured ungraded frame so `CurveEditor` can draw a histogram without a second decode.
    var onOriginalFrame: ((CGImage?) -> Void)?

    var layoutMode: LayoutMode = .strip {
        didSet {
            guard layoutMode != oldValue else { return }
            updateScrollMode()
        }
    }

    private(set) var names: [String] = []
    private var own = Set<String>()
    private var looks: [String: Look] = [:]
    /// The last one used.
    var selected: String?
    /// The look the clip has now, by name; nil is none.
    private(set) var chosen: String? { didSet { if chosen != oldValue { canvas.needsDisplay = true } } }
    /// That look was changed on the clip since it was picked.
    private(set) var isChanged = false { didSet { if isChanged != oldValue { canvas.needsDisplay = true } } }
    private var worn: Look?
    private var frame_: Frame?
    private var pictures: [String: CGImage] = [:]
    private var making: Task<Void, Never>?
    private var stale = false

    private let scroll = NSScrollView()
    private let canvas = LookGalleryCanvas()
    private let more = GalleryArrow()
    private lazy var rightEdge = scroll.trailingAnchor.constraint(equalTo: trailingAnchor)

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = canvas
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            rightEdge,
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        more.target = self
        more.action = #selector(page)
        more.isBordered = false
        more.imagePosition = .imageOnly
        more.contentTintColor = Theme.quiet
        addSubview(more)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateArrow), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        canvas.owner = self
        updateScrollMode()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        switch layoutMode {
        case .strip:
            return NSSize(width: NSView.noIntrinsicMetric, height: canvas.tileHeight + 4)
        case .grid:
            let cols = 4
            let lines = max(1, (names.count + 1 + cols - 1) / cols)
            let h = CGFloat(lines) * (canvas.tileHeight + LookGalleryCanvas.space) - LookGalleryCanvas.space + 4
            return NSSize(width: NSView.noIntrinsicMetric, height: min(canvas.portrait ? 188 : 168, h))
        }
    }

    override func layout() {
        super.layout()
        updateCanvasFrame()
    }

    private func updateScrollMode() {
        scroll.hasHorizontalScroller = layoutMode == .strip
        scroll.hasVerticalScroller = layoutMode == .grid
        invalidateIntrinsicContentSize()
        updateCanvasFrame()
        canvas.needsDisplay = true
    }

    private var columns: Int {
        guard canvas.portrait else { return max(3, Int(bounds.width / 90)) }
        let minimum: CGFloat = 60, gap = LookGalleryCanvas.space
        return max(3, Int((bounds.width - 24 + gap) / (minimum + gap)))
    }

    @objc private func page() {
        let last = max(0, canvas.frame.width - scroll.contentSize.width)
        let x = scroll.contentView.bounds.minX
        let page = CGFloat(columns) * (canvas.stripTileWidth + LookGalleryCanvas.space)
        canvas.scroll(NSPoint(x: x >= last - 1 ? 0 : min(last, x + page), y: 0))
    }

    @objc private func updateArrow() {
        guard !more.isHidden else { return }
        let atEnd = scroll.contentView.bounds.maxX >= canvas.frame.width - 1
        let tip = atEnd ? "First looks" : "More looks"
        guard more.toolTip != tip else { return }
        more.toolTip = tip
        more.image = Theme.symbol(atEnd ? "chevron.left" : "chevron.right", 12, .semibold, tip)
    }

    private func updateCanvasFrame() {
        let count = names.count + 1
        more.isHidden = layoutMode != .strip || count <= columns
        rightEdge.constant = more.isHidden ? 0 : -24
        more.frame = NSRect(x: bounds.width - 22, y: 1, width: 22, height: canvas.pictureHeight)
        let viewW = max(200, bounds.width + rightEdge.constant)
        switch layoutMode {
        case .strip:
            let gap = LookGalleryCanvas.space
            canvas.stripTileWidth = (viewW + gap) / CGFloat(columns) - gap
            let w = max(viewW, CGFloat(count) * (canvas.stripTileWidth + gap) - gap)
            canvas.frame = NSRect(x: 0, y: 0, width: w, height: canvas.tileHeight + 2)
        case .grid:
            let cols = 4
            let lines = max(1, (count + cols - 1) / cols)
            let h = CGFloat(lines) * (canvas.tileHeight + LookGalleryCanvas.space) - LookGalleryCanvas.space + 2
            canvas.frame = NSRect(x: 0, y: 0, width: viewW, height: max(bounds.height, h))
        }
        updateArrow()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Looks" }
    override func accessibilityValue() -> Any? {
        if window?.firstResponder === self { return cursor == 0 ? "Original" : names[cursor - 1] }
        return (chosen ?? "Original") + (isChanged ? ", changed" : "")
    }
    override func accessibilityChildren() -> [Any]? {
        guard hasFrame else { return [] }
        return (0...names.count).map { i in
            let name = i == 0 ? nil : names[i - 1]
            return ChoiceElement.picture((name ?? "Original") + (name == chosen && isChanged ? ", changed" : ""), selected: name == chosen, frame: tile(i), in: self) { [weak self] in
                guard let self, hasFrame, (name == nil || names.contains(name ?? "")) else { return }
                let index = name.flatMap { names.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                cursor = index
                canvas.scrollToVisible(canvas.tile(index))
                canvas.use(index)
            }
        }
    }
    override func accessibilitySelectedChildren() -> [Any]? {
        (accessibilityChildren() as? [ChoiceElement])?.filter { $0.isAccessibilitySelected() }
    }

    /// The looks there are, and how to read one.
    func set(own mine: [String], builtIn: [String], _ read: (String) -> Look?) {
        own = Set(mine)
        names = mine + builtIn
        cursor = min(cursor, names.count)
        looks = Dictionary(names.compactMap { n in read(n).map { (n, $0) } }, uniquingKeysWith: { a, _ in a })
        if let s = selected, !names.contains(s) { selected = nil }
        light(worn)
        pictures = pictures.filter { $0.key.isEmpty }
        invalidateIntrinsicContentSize()
        updateCanvasFrame()
        canvas.needsDisplay = true
        make()
    }

    func look(_ name: String) -> Look? { looks[name] }

    /// Lights the look the clip wears. One that was reset is the original,
    /// whatever name it kept.
    private func light(_ look: Look?) {
        worn = look
        chosen = look.flatMap { $0.resetting(nil) == $0 ? nil : $0.name }
        func values(_ l: Look?) -> Look? {
            guard var l else { return nil }
            (l.id, l.enabled) = ("", true)
            for i in l.picked.indices { l.picked[i].id = "" }
            return l
        }
        isChanged = chosen.flatMap { looks[$0] }.map { values($0) != values(look) } ?? false
    }

    /// Shows the looks on this clip, and which one it wears.
    func show(on f: Frame?, look: Look?) {
        light(look)
        guard f.map({ !$0.same(frame_) }) ?? (frame_ != nil) else { return }
        frame_ = f
        let portrait = f.map { $0.project.settings.height > $0.project.settings.width } ?? false
        if portrait != canvas.portrait {
            canvas.portrait = portrait
            pictures = [:]
            updateScrollMode()
        }
        if f == nil {
            pictures = [:]
            onOriginalFrame?(nil)
            canvas.needsDisplay = true
        }
        make(again: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { make() }
    }

    /// Makes the pictures that are missing, one after another, once the clip stays the same for a moment.
    private func make(again: Bool = false) {
        making?.cancel()
        guard window != nil, let f = frame_ else { stale = stale || again; return }
        let all = again || stale
        stale = false
        making = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            for name in [""] + names where all || pictures[name] == nil {
                guard let i = await Self.picture(f, name.isEmpty ? nil : looks[name]), !Task.isCancelled else {
                    if Task.isCancelled { stale = stale || all; return }
                    continue
                }
                pictures[name] = i
                if name.isEmpty { onOriginalFrame?(i) }
                canvas.needsDisplay = true
            }
        }
    }

    static func picture(_ f: Frame, _ look: Look?) async -> CGImage? {
        var p = f.project, c = f.clip
        c.start = .zero
        c.effects = []
        c.keyframes = [:]
        c.opacity = 1
        c.look = nil
        var t = p.tracks[f.track]
        t.look = nil
        t.hidden = false
        p.looks = []
        if var look, look.lut == nil {
            look.id = "look_tile"
            p.looks = [look]
            c.look = look.id
        }
        t.clips = [c]
        p.tracks = [t]
        var mode = MediaContext.PreviewMode()
        mode.partial = true
        guard let built = try? await f.media.composition(for: p, preview: mode) else { return nil }
        return try? await FrameCapture.timelineFrame(built, at: Time.min(f.at, c.duration - built.frameRate.frameDuration), maxWidth: 240)
    }

    fileprivate var currentChosen: String? { chosen }
    fileprivate var hasFrame: Bool { frame_ != nil }
    fileprivate func imageFor(_ key: String) -> CGImage? { pictures[key] }
    fileprivate func isOwn(_ name: String) -> Bool { own.contains(name) }
}

@MainActor
private final class LookGalleryCanvas: NSView {
    static let space: CGFloat = 8
    var stripTileWidth: CGFloat = 76
    var portrait = false
    var pictureHeight: CGFloat { portrait ? 72 : 44 }
    var tileHeight: CGFloat { pictureHeight + 16 }

    weak var owner: LookGallery?
    var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            needsDisplay = true
            resting?.cancel()
            guard let owner else { return }
            let name = hovered.flatMap { $0 > 0 && owner.names.indices.contains($0 - 1) ? owner.names[$0 - 1] : nil }
            resting = Task { [weak self] in
                try? await Task.sleep(nanoseconds: name == nil ? 60_000_000 : 140_000_000)
                guard let self, !Task.isCancelled else { return }
                if name != nil || tried { tried = name != nil; self.owner?.onHover?(name) }
            }
        }
    }
    private var resting: Task<Void, Never>?
    private var tried = false

    override var isFlipped: Bool { true }

    func tile(_ i: Int) -> NSRect {
        guard let owner else { return .zero }
        switch owner.layoutMode {
        case .strip:
            return NSRect(x: CGFloat(i) * (stripTileWidth + Self.space), y: 1, width: stripTileWidth, height: tileHeight)
        case .grid:
            let cols = 4
            let w = (max(240, bounds.width) - Self.space * CGFloat(cols - 1)) / CGFloat(cols)
            return NSRect(x: CGFloat(i % cols) * (w + Self.space), y: 1 + CGFloat(i / cols) * (tileHeight + Self.space), width: w, height: tileHeight)
        }
    }

    private func index(at p: NSPoint) -> Int? {
        guard let owner else { return nil }
        return (0...owner.names.count).first { tile($0).contains(p) }
    }

    override func draw(_ dirty: NSRect) {
        guard let owner else { return }
        for i in 0...owner.names.count {
            let name = i == 0 ? "" : owner.names[i - 1], r = tile(i)
            guard r.intersects(dirty) else { continue }
            let cell = NSRect(x: r.minX, y: r.minY, width: r.width, height: pictureHeight)
            let image = owner.imageFor(name)
            let picture = image.map { fittedPicture(CGSize(width: $0.width, height: $0.height), in: cell) } ?? cell
            let box = portrait ? picture : cell
            let on = owner.hasFrame && (i == 0 ? owner.currentChosen == nil : owner.currentChosen == name)
            let radius: CGFloat = portrait ? 4 : 7
            let shape = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
            Theme.raised.setFill()
            shape.fill()
            if let image, let c = NSGraphicsContext.current?.cgContext {
                c.saveGState()
                shape.addClip()
                c.translateBy(x: box.midX, y: box.midY)
                c.scaleBy(x: 1, y: -1)
                c.interpolationQuality = .high
                c.draw(image, in: CGRect(x: -picture.width / 2, y: -picture.height / 2, width: picture.width, height: picture.height))
                c.restoreGState()
            }
            // When focus and selection coincide, mark selection in the name
            // so the two rings don't meet at the edges of a portrait.
            let focused = owner.cursor == i && FocusRing.isFocused(owner)
            if focused {
                FocusRing.draw(on: owner, in: box, radius: radius, onAccent: true)
            } else if on || hovered == i {
                let ring = NSBezierPath(roundedRect: picture.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
                (on ? Theme.you : Theme.quiet).setStroke()
                ring.lineWidth = 2
                ring.stroke()
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let says = NSAttributedString(string: i == 0 ? "Original" : name,
                                          attributes: [.paragraphStyle: paragraph, .font: Theme.font(11, on ? .semibold : .medium),
                                                       .foregroundColor: on ? (focused ? Theme.you : Theme.text) : Theme.quiet])
            // Portraits leave room on both sides for names like “Cold morning”.
            let label = portrait && owner.layoutMode == .strip ? r.insetBy(dx: -3, dy: 0) : r
            let dot: CGFloat = on && i > 0 && owner.isChanged ? 9 : 0
            says.draw(with: NSRect(x: label.minX, y: cell.maxY + 3, width: label.width - dot, height: 15),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            if dot > 0 {
                let w = min(ceil(says.size().width), label.width - dot)
                Theme.you.setFill()
                NSBezierPath(ovalIn: NSRect(x: label.minX + (label.width - dot + w) / 2 + 4, y: cell.maxY + 8, width: 5, height: 5)).fill()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) { hovered = index(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { hovered = nil }

    override func mouseDown(with e: NSEvent) {
        guard let i = index(at: convert(e.locationInWindow, from: nil)) else { return }
        use(i)
    }

    func use(_ i: Int) {
        guard let owner, (0...owner.names.count).contains(i) else { return }
        resting?.cancel()
        tried = false
        owner.onPick?(i == 0 ? nil : owner.names[i - 1])
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        guard let owner, let i = index(at: convert(e.locationInWindow, from: nil)), i > 0, owner.isOwn(owner.names[i - 1]) else { return nil }
        let m = NSMenu()
        for (title, action) in [("Rename…", #selector(rename(_:))), ("Replace with this clip's color…", #selector(replace(_:))), ("Delete…", #selector(remove(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = owner.names[i - 1]
            m.addItem(item)
        }
        return m
    }

    @objc private func rename(_ i: NSMenuItem) { if let n = i.representedObject as? String { owner?.onRename?(n) } }
    @objc private func replace(_ i: NSMenuItem) { if let n = i.representedObject as? String { owner?.onReplace?(n) } }
    @objc private func remove(_ i: NSMenuItem) { if let n = i.representedObject as? String { owner?.onDelete?(n) } }
}

/// Paging is also available with the arrow keys on the gallery itself.
private final class GalleryArrow: NSButton {
    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }
}
