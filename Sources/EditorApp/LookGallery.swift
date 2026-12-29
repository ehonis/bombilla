import AppKit
import EditorCore
import MediaEngine

/// Saved looks as small pictures of the frame at the playhead, each with that
/// look on it. Point at one to see it on the whole picture, click to use it;
/// a right-click renames, replaces or deletes one of your own.
@MainActor
final class LookGallery: NSView {
    /// The clip the pictures are of.
    struct Frame {
        var project: Project, clip: Clip, track: Int, at: Time, media: MediaContext
        /// The same picture: nothing to make again.
        func same(_ o: Frame?) -> Bool {
            guard let o else { return false }
            return o.clip.asset == clip.asset && o.clip.sourceStart == clip.sourceStart && o.clip.transform == clip.transform && o.at == at && o.project.media == project.media
        }
    }

    var onPick: ((String?) -> Void)?, onHover: ((String?) -> Void)?
    var onRename: ((String) -> Void)?, onReplace: ((String) -> Void)?, onDelete: ((String) -> Void)?

    private(set) var names: [String] = []
    private var own = Set<String>()
    private var looks: [String: Look] = [:]
    /// The last one used.
    var selected: String?
    /// The look the clip has now, by name; nil is none.
    private var chosen: String? { didSet { if chosen != oldValue { needsDisplay = true } } }
    private var frame_: Frame?
    private var pictures: [String: CGImage] = [:]
    private var making: Task<Void, Never>?
    private var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            needsDisplay = true
            resting?.cancel()
            let name = hovered.flatMap { $0 > 0 && names.indices.contains($0 - 1) ? names[$0 - 1] : nil }
            // Passing over a tile on the way to another shows nothing.
            resting = Task { [weak self] in
                try? await Task.sleep(nanoseconds: name == nil ? 60_000_000 : 140_000_000)
                guard let self, !Task.isCancelled else { return }
                if name != nil || tried { tried = name != nil; onHover?(name) }
            }
        }
    }
    private var resting: Task<Void, Never>?
    private var tried = false

    private let columns = 4
    private let space: CGFloat = 8, picture: CGFloat = 54, words: CGFloat = 20

    override var isFlipped: Bool { true }
    private var tileWidth: CGFloat { (Theme.row - space * CGFloat(columns - 1)) / CGFloat(columns) }
    override var intrinsicContentSize: NSSize {
        let lines = (names.count + 1 + columns - 1) / columns
        return NSSize(width: Theme.row, height: CGFloat(lines) * (picture + words + space) - space)
    }

    /// The looks there are, and how to read one.
    func set(own mine: [String], builtIn: [String], _ read: (String) -> Look?) {
        own = Set(mine)
        names = mine + builtIn
        looks = Dictionary(names.compactMap { n in read(n).map { (n, $0) } }, uniquingKeysWith: { a, _ in a })
        if let s = selected, !names.contains(s) { selected = nil }
        pictures = pictures.filter { $0.key.isEmpty }
        invalidateIntrinsicContentSize()
        needsDisplay = true
        make()
    }

    func look(_ name: String) -> Look? { looks[name] }

    /// Shows the looks on this clip; nil when none is picked.
    func show(on f: Frame?, chosen name: String?) {
        chosen = name
        guard f.map({ !$0.same(frame_) }) ?? (frame_ != nil) else { return }
        frame_ = f
        if f == nil { pictures = [:]; needsDisplay = true }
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
                needsDisplay = true
            }
        }
    }
    private var stale = false

    private static func picture(_ f: Frame, _ look: Look?) async -> CGImage? {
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

    private func tile(_ i: Int) -> NSRect {
        NSRect(x: CGFloat(i % columns) * (tileWidth + space), y: CGFloat(i / columns) * (picture + words + space), width: tileWidth, height: picture + words)
    }

    private func index(at p: NSPoint) -> Int? { (0...names.count).first { tile($0).contains(p) } }

    override func draw(_ dirty: NSRect) {
        for i in 0...names.count {
            let name = i == 0 ? "" : names[i - 1], r = tile(i), box = NSRect(x: r.minX, y: r.minY, width: r.width, height: picture)
            let on = frame_ != nil && (i == 0 ? chosen == nil : chosen == name)
            let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
            Theme.raised.setFill()
            shape.fill()
            if let image = pictures[name], let c = NSGraphicsContext.current?.cgContext {
                c.saveGState()
                shape.addClip()
                c.translateBy(x: box.midX, y: box.midY)
                c.scaleBy(x: 1, y: -1)
                let own = CGFloat(image.width) / CGFloat(max(1, image.height)), fit = own > box.width / box.height ? NSSize(width: box.height * own, height: box.height) : NSSize(width: box.width, height: box.width / own)
                c.interpolationQuality = .high
                c.draw(image, in: CGRect(x: -fit.width / 2, y: -fit.height / 2, width: fit.width, height: fit.height))
                c.restoreGState()
            }
            if on || hovered == i {
                let ring = NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
                (on ? Theme.you : Theme.quiet).setStroke()
                ring.lineWidth = 2
                ring.stroke()
            }
            let says = NSAttributedString(string: i == 0 ? "Original" : name, attributes: [.font: Theme.font(11, on ? .semibold : .medium), .foregroundColor: on ? Theme.text : Theme.quiet])
            says.draw(with: NSRect(x: r.minX + 1, y: box.maxY + 4, width: r.width + 4, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    // MARK: mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) { hovered = index(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { hovered = nil }

    override func mouseDown(with e: NSEvent) {
        guard let i = index(at: convert(e.locationInWindow, from: nil)) else { return }
        resting?.cancel()
        tried = false
        onPick?(i == 0 ? nil : names[i - 1])
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        guard let i = index(at: convert(e.locationInWindow, from: nil)), i > 0, own.contains(names[i - 1]) else { return nil }
        let m = NSMenu()
        for (title, action) in [("Rename…", #selector(rename(_:))), ("Replace with this clip's color…", #selector(replace(_:))), ("Delete…", #selector(remove(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = names[i - 1]
            m.addItem(item)
        }
        return m
    }

    @objc private func rename(_ i: NSMenuItem) { if let n = i.representedObject as? String { onRename?(n) } }
    @objc private func replace(_ i: NSMenuItem) { if let n = i.representedObject as? String { onReplace?(n) } }
    @objc private func remove(_ i: NSMenuItem) { if let n = i.representedObject as? String { onDelete?(n) } }
}
