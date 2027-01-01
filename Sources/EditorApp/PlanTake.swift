import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// Shows the full source, including what lies outside the marked take.
final class PlanTake: NSView, KeepsKeysAfterClick, TakesKeys {
    func takes(_ key: String) -> Bool {
        if key == "escape" { return original != nil }
        return cursor != nil && !offline && !asset.isImage && (key == "i" || key == "o")
    }
    var preview: ((NSImage?) -> Void)?
    var mark: ((Double?, Double?) -> Void)?
    var locate: (() -> Void)?
    private let films = Filmstrips()
    let asset: MediaAsset
    private var levels: [Float] = []
    private let length: Double
    private var url: URL?
    private var offline = false
    private var start: Double, end: Double
    private var cursor: Double?
    private var anchor: Double?
    private var original: (start: Double, end: Double, x: CGFloat)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(_ t: PlanCard.Take, asset: MediaAsset, package: URL?) {
        self.asset = asset
        length = max(0.001, asset.info.duration.seconds)
        start = t.from.seconds
        end = t.to.seconds
        super.init(frame: .zero)
        identifier = .init("take.\(t.id)")
        setAccessibilityElement(true)
        setAccessibilityLabel("Take, " + asset.name)
        setAccessibilityRole(.group)
        heightAnchor.constraint(equalToConstant: asset.isImage ? 56 : 80).isActive = true
        films.onNew = { [weak self] in self?.needsDisplay = true }
        toolTip = "Drag to mark a range. Click to skim with I for in and O for out. Double-click for the whole take."
        Task { [weak self] in
            let path = await Task.detached {
                asset.here(package: package, small: true).original(package: package)
            }.value
            guard let self else { return }
            url = path.map { URL(fileURLWithPath: $0) }
            offline = url == nil
            if offline {
                let button = SoftButton(title: "Locate…", target: self, action: #selector(choose))
                button.look = .main
                button.translatesAutoresizingMaskIntoConstraints = false
                addSubview(button)
                button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).isActive = true
                button.centerYAnchor.constraint(equalTo: topAnchor, constant: 28).isActive = true
                toolTip = "Choose the missing file"
            } else if asset.info.video == nil {
                levels = (try? await AnalysisTools.levels.envelope(for: asset.here(package: package)))?.rmsDB ?? []
            }
            needsDisplay = true
        }
    }

    @objc private func choose() { locate?() }

    func update(_ t: PlanCard.Take) {
        if let original, original.start == t.from.seconds, original.end == t.to.seconds { return }
        original = nil
        anchor = nil
        start = t.from.seconds
        end = t.to.seconds
        needsDisplay = true
    }

    override func accessibilityValue() -> Any? {
        if offline { return "File offline" }
        if asset.isImage { return "Still picture" }
        return "In \(MainWindowController.format(Time(seconds: start))), out \(MainWindowController.format(Time(seconds: end)))"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func time(_ e: NSEvent) -> Double { min(length, max(0, convert(e.locationInWindow, from: nil).x / max(1, bounds.width) * length)) }

    override func mouseMoved(with e: NSEvent) { cursor = time(e); needsDisplay = true }
    override func mouseExited(with e: NSEvent) { cursor = nil; preview?(nil); needsDisplay = true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { preview?(nil) }
    }

    override func mouseDown(with e: NSEvent) {
        guard !offline, !asset.isImage else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2 { if start != 0 || end != length { mark?(0, length) }; return }
        cursor = time(e)
        original = (start, end, convert(e.locationInWindow, from: nil).x)
        anchor = nil
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard let original else { return }
        let at = time(e)
        if anchor == nil {
            let dx = convert(e.locationInWindow, from: nil).x - original.x
            guard abs(dx) > 3 else { return }
            let down = original.x / max(1, bounds.width) * length
            let a = abs(start - down), b = abs(end - down)
            if min(a, b) > length * 8 / max(1, bounds.width) { anchor = down }
            else if abs(a - b) < 0.000001 { anchor = dx < 0 ? end : start }
            else { anchor = a < b ? end : start }
        }
        guard let anchor else { return }
        cursor = at
        start = min(at, anchor)
        end = max(at, anchor)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let original else { return }
        self.original = nil
        anchor = nil
        if end - start < 0.001 { (start, end) = (original.start, original.end); needsDisplay = true }
        else if start != original.start || end != original.end { mark?(start, end) }
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53, let original {
            (start, end) = (original.start, original.end)
            self.original = nil
            anchor = nil
            needsDisplay = true
            return
        }
        guard let cursor, !offline, !asset.isImage, original == nil else { return }
        switch MainWindowController.keyString(e) {
        case "i" where cursor < end && cursor != start: mark?(cursor, nil)
        case "o" where cursor > start && cursor != end: mark?(nil, cursor)
        default: super.keyDown(with: e)
        }
    }

    override func draw(_ dirty: NSRect) {
        defer { FocusRing.draw(on: self) }
        let w = bounds.width, h: CGFloat = 56
        guard w > 1 else { return }
        Theme.stage.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        guard let url else {
            if offline {
                NSAttributedString(string: "File offline", attributes: [.font: Theme.body, .foregroundColor: Theme.text]).draw(at: NSPoint(x: 8, y: 20))
            }
            return
        }
        if asset.info.video == nil {
            drawSound(w, h)
        } else {
            drawFrames(url, w, h)
        }
        guard !asset.isImage else { return }
        let a = start / length * w, b = end / length * w
        Theme.ground.withAlphaComponent(0.65).setFill()
        NSRect(x: 0, y: 0, width: a, height: h).fill()
        NSRect(x: b, y: 0, width: max(0, w - b), height: h).fill()
        Theme.you.setStroke()
        let box = NSBezierPath(rect: NSRect(x: a + 1, y: 1, width: max(1, b - a - 2), height: h - 2))
        box.lineWidth = 2
        box.stroke()
        func label(_ t: Double) -> String { MainWindowController.format(Time(seconds: t)) }
        let caption = "In  \(label(start))     Out  \(label(end))"
        NSAttributedString(string: caption, attributes: [.font: Theme.digits(11), .foregroundColor: Theme.quiet]).draw(at: NSPoint(x: 0, y: 61))
        if let cursor {
            Theme.text.setFill()
            NSRect(x: cursor / length * w, y: 0, width: 1, height: h).fill()
            let s = NSAttributedString(string: label(cursor), attributes: [.font: Theme.digits(11), .foregroundColor: Theme.text])
            s.draw(at: NSPoint(x: w - s.size().width, y: 61))
        }
    }

    private func drawSound(_ w: CGFloat, _ h: CGFloat) {
        let n = max(1, Int(w / 3))
        Theme.quiet.setFill()
        for i in 0..<n {
            let first = levels.count * i / n, last = min(levels.count, max(first + 1, levels.count * (i + 1) / n))
            let db = levels[first..<last].max() ?? -120
            let height = max(1, min(1, CGFloat(db + 50) / 50) * (h - 8))
            NSRect(x: CGFloat(i * 3), y: (h - height) / 2, width: 2, height: height).fill()
        }
    }

    private func drawFrames(_ url: URL, _ w: CGFloat, _ h: CGFloat) {
        let count = asset.isImage ? 1 : max(1, Int(w / max(32, min(100, (films.aspect(url) ?? 1) * h))))
        let piece = w / CGFloat(count)
        films.begin()
        for i in 0..<count {
            let at = length * (Double(i) + 0.5) / Double(count)
            let hover = cursor.map { min(count - 1, Int($0 / length * Double(count))) == i } ?? false
            let level = hover ? -3 : Filmstrips.level(length / Double(count))
            if asset.info.video != nil, let image = films.picture(url, at: hover ? cursor! : at, level: level, still: asset.isImage) {
                let frame = NSImage(cgImage: image, size: .zero)
                if asset.isImage {
                    let size = frame.size, scale = min(w / size.width, h / size.height)
                    let rect = NSRect(x: (w - size.width * scale) / 2, y: (h - size.height * scale) / 2,
                                      width: size.width * scale, height: size.height * scale)
                    frame.planFrame(in: rect)
                    continue
                }
                if hover { preview?(frame) }
                frame.planFrame(in: NSRect(x: CGFloat(i) * piece, y: 0, width: piece, height: h))
            }
        }
        films.end()
    }
}
