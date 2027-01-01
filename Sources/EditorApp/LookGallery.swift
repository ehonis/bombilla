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
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func becomeFirstResponder() -> Bool {
        cursor = chosen.flatMap { names.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        canvas.hovered = nil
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
    }

    func tile(_ i: Int) -> NSRect { convert(canvas.tile(i), from: canvas) }


    /// The clip the pictures are of.
    struct Frame {
        var project: Project, clip: Clip, track: Int, at: Time, media: MediaContext
        /// The same picture: nothing to make again.
        func same(_ o: Frame?) -> Bool {
            guard let o else { return false }
            return o.clip.asset == clip.asset && o.clip.sourceStart == clip.sourceStart && o.clip.transform == clip.transform && o.at == at && o.project.media == project.media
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
    private var chosen: String? { didSet { if chosen != oldValue { canvas.needsDisplay = true } } }
    private var frame_: Frame?
    private var pictures: [String: CGImage] = [:]
    private var making: Task<Void, Never>?
    private var stale = false

    private let scroll = NSScrollView()
    private let canvas = LookGalleryCanvas()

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
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        canvas.owner = self
        updateScrollMode()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        switch layoutMode {
        case .strip:
            return NSSize(width: NSView.noIntrinsicMetric, height: LookGalleryCanvas.tileHeight + 4)
        case .grid:
            let cols = 4
            let lines = max(1, (names.count + 1 + cols - 1) / cols)
            let h = CGFloat(lines) * (LookGalleryCanvas.tileHeight + LookGalleryCanvas.space) - LookGalleryCanvas.space + 4
            return NSSize(width: NSView.noIntrinsicMetric, height: min(168, h))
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

    private func updateCanvasFrame() {
        let count = names.count + 1
        let viewW = max(240, bounds.width)
        switch layoutMode {
        case .strip:
            let w = max(viewW, CGFloat(count) * (LookGalleryCanvas.stripTileWidth + LookGalleryCanvas.space) - LookGalleryCanvas.space)
            canvas.frame = NSRect(x: 0, y: 0, width: w, height: LookGalleryCanvas.tileHeight + 2)
        case .grid:
            let cols = 4
            let lines = max(1, (count + cols - 1) / cols)
            let h = CGFloat(lines) * (LookGalleryCanvas.tileHeight + LookGalleryCanvas.space) - LookGalleryCanvas.space + 2
            canvas.frame = NSRect(x: 0, y: 0, width: viewW, height: max(bounds.height, h))
        }
    }

    /// The looks there are, and how to read one.
    func set(own mine: [String], builtIn: [String], _ read: (String) -> Look?) {
        own = Set(mine)
        names = mine + builtIn
        looks = Dictionary(names.compactMap { n in read(n).map { (n, $0) } }, uniquingKeysWith: { a, _ in a })
        if let s = selected, !names.contains(s) { selected = nil }
        pictures = pictures.filter { $0.key.isEmpty }
        invalidateIntrinsicContentSize()
        updateCanvasFrame()
        canvas.needsDisplay = true
        make()
    }

    func look(_ name: String) -> Look? { looks[name] }

    /// The cached ungraded frame for the current clip, if ready.

    /// Shows the looks on this clip; nil when none is picked.
    func show(on f: Frame?, chosen name: String?) {
        chosen = name
        guard f.map({ !$0.same(frame_) }) ?? (frame_ != nil) else { return }
        frame_ = f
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
    static let stripTileWidth: CGFloat = 76
    static let pictureHeight: CGFloat = 44
    static let wordsHeight: CGFloat = 16
    static var tileHeight: CGFloat { pictureHeight + wordsHeight }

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
            return NSRect(x: CGFloat(i) * (Self.stripTileWidth + Self.space), y: 1, width: Self.stripTileWidth, height: Self.tileHeight)
        case .grid:
            let cols = 4
            let w = (max(240, bounds.width) - Self.space * CGFloat(cols - 1)) / CGFloat(cols)
            return NSRect(x: CGFloat(i % cols) * (w + Self.space), y: 1 + CGFloat(i / cols) * (Self.tileHeight + Self.space), width: w, height: Self.tileHeight)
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
            let box = NSRect(x: r.minX, y: r.minY, width: r.width, height: Self.pictureHeight)
            let on = owner.hasFrame && (i == 0 ? owner.currentChosen == nil : owner.currentChosen == name)
            let shape = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
            Theme.raised.setFill()
            shape.fill()
            if let image = owner.imageFor(name), let c = NSGraphicsContext.current?.cgContext {
                c.saveGState()
                shape.addClip()
                c.translateBy(x: box.midX, y: box.midY)
                c.scaleBy(x: 1, y: -1)
                let ownAspect = CGFloat(image.width) / CGFloat(max(1, image.height))
                let fit = ownAspect > box.width / box.height
                    ? NSSize(width: box.height * ownAspect, height: box.height)
                    : NSSize(width: box.width, height: box.width / ownAspect)
                c.interpolationQuality = .high
                c.draw(image, in: CGRect(x: -fit.width / 2, y: -fit.height / 2, width: fit.width, height: fit.height))
                c.restoreGState()
            }
            if owner.cursor == i { FocusRing.draw(on: owner, in: box, radius: 7, onAccent: true) }
            if on || hovered == i {
                let ring = NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
                (on ? Theme.you : Theme.quiet).setStroke()
                ring.lineWidth = 2
                ring.stroke()
            }
            let says = NSAttributedString(string: i == 0 ? "Original" : name,
                                          attributes: [.font: Theme.font(11, on ? .semibold : .medium),
                                                       .foregroundColor: on ? Theme.text : Theme.quiet])
            says.draw(with: NSRect(x: r.minX + 1, y: box.maxY + 3, width: r.width, height: 15),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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
