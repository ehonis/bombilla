import AppKit
import EditorCore
import EditorKit

/// Shows the full source, including what lies outside the marked take.
final class PlanTake: NSView {
    var preview: ((NSImage?) -> Void)?
    var mark: ((Double, Double) -> Void)?
    var locate: (() -> Void)?
    private let films = Filmstrips()
    private let asset: MediaAsset
    private let length: Double
    private var url: URL?
    private var offline = false
    private var start: Double, end: Double
    private var cursor: Double?
    private var anchor: Double?
    private var original: (Double, Double)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(_ t: PlanCard.Take, asset: MediaAsset, package: URL?) {
        self.asset = asset
        length = max(0.001, asset.info.duration.seconds)
        start = t.from.seconds
        end = t.to.seconds
        super.init(frame: .zero)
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
            needsDisplay = true
        }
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
        if offline { locate?(); return }
        guard !asset.isImage else { return }
        window?.makeFirstResponder(self)
        if e.clickCount == 2 { mark?(0, length); return }
        cursor = time(e)
        original = (start, end)
        let near = length * 8 / max(1, bounds.width)
        if abs(start - time(e)) < near { anchor = end }
        else if abs(end - time(e)) < near { anchor = start }
        else { anchor = cursor }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard let anchor else { return }
        let at = time(e)
        cursor = at
        start = min(at, anchor)
        end = max(at, anchor)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let original else { return }
        self.original = nil
        anchor = nil
        if end - start < 0.001 { (start, end) = original; needsDisplay = true }
        else if (start, end) != original { mark?(start, end) }
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53, let original {
            (start, end) = original
            self.original = nil
            anchor = nil
            needsDisplay = true
            return
        }
        guard let cursor else { return }
        switch MainWindowController.keyString(e) {
        case "i" where cursor < end: mark?(cursor, end)
        case "o" where cursor > start: mark?(start, cursor)
        default: super.keyDown(with: e)
        }
    }

    override func draw(_ dirty: NSRect) {
        let w = bounds.width, h: CGFloat = 56
        guard w > 1 else { return }
        Theme.stage.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        guard let url else {
            if offline {
                NSAttributedString(string: "File offline    Locate…", attributes: [.font: Theme.body, .foregroundColor: Theme.text]).draw(at: NSPoint(x: 8, y: 20))
            }
            return
        }
        let count = max(1, Int(w / max(32, min(100, (films.aspect(url) ?? 1) * h))))
        let piece = w / CGFloat(count)
        films.begin()
        for i in 0..<count {
            let at = length * (Double(i) + 0.5) / Double(count)
            let hover = cursor.map { min(count - 1, Int($0 / length * Double(count))) == i } ?? false
            let level = hover ? -3 : Filmstrips.level(length / Double(count))
            if asset.info.video != nil, let image = films.picture(url, at: hover ? cursor! : at, level: level, still: asset.isImage) {
                let frame = NSImage(cgImage: image, size: .zero)
                if hover, !asset.isImage { preview?(frame) }
                frame.planFrame(in: NSRect(x: CGFloat(i) * piece, y: 0, width: piece, height: h))
            }
        }
        films.end()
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
}
