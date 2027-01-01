import AppKit
import EditorCore

/// A source-shaped picture, or a waveform. The same view lays out on a
/// single line in Edit. The line and the band use exactly the hit-test scale.
@MainActor
final class FootageTile: NSView {
    weak var grid: FootageGrid?
    var item: FootageItem
    var image: CGImage?
    var samples: [Float]?
    var fraction: Double? { didSet { needsDisplay = true } }
    private let tick = Toggle(checkboxWithTitle: "", target: nil, action: nil)
    private let locate = SoftButton(title: "Locate…", target: nil, action: nil)
    private var selectOnRelease = false
    private var compact: Bool { grid?.compact == true }
    override var isFlipped: Bool { true }

    init(_ item: FootageItem, grid: FootageGrid) {
        self.grid = grid
        self.item = item
        super.init(frame: .zero)
        tick.target = self
        tick.action = #selector(toggle)
        locate.target = self
        locate.action = #selector(find)
        addSubview(tick)
        addSubview(locate)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(item.name + ", " + item.about)
        toolTip = item.source?.problem == nil ? item.asset.path + (item.asset.credit?.license.map { "\nLicense: \($0)" } ?? "") : "Check the file and read this source again."
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        tick.isHidden = item.source == nil || item.source?.inProject == true || item.source?.problem != nil
        tick.state = grid?.ticked.contains(item.asset.path) == true ? .on : .off
        tick.setAccessibilityLabel("Import " + item.name)
        locate.isHidden = !item.missing
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        tick.frame = NSRect(origin: NSPoint(x: 5, y: bounds.height - 26), size: tick.intrinsicContentSize)
        let size = locate.intrinsicContentSize
        locate.frame = NSRect(origin: NSPoint(x: compact ? bounds.width - size.width - 5 : (bounds.width - size.width) / 2,
                                              y: compact ? (bounds.height - size.height) / 2 : picture.midY - size.height / 2), size: size)
    }

    @objc private func find() { grid?.pool?.locate(item.asset) }
    @objc private func toggle() { grid?.toggle?(item, tick.state == .on) }

    var picture: NSRect {
        let box = compact ? NSRect(x: 5, y: 5, width: 84, height: bounds.height - 14)
                          : NSRect(x: 4, y: 4, width: bounds.width - 8, height: bounds.height - 51)
        guard let video = item.asset.info.video, video.width > 0, video.height > 0 else { return box }
        let aspect = CGFloat(video.width) / CGFloat(video.height)
        let w = min(box.width, box.height * aspect), h = w / aspect
        return NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h).integral
    }

    override func draw(_ dirty: NSRect) {
        let picked = grid?.picked.contains(item.id) == true
        let box = picture
        if picked {
            Theme.control.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        Theme.raised.setFill()
        path.fill()
        if let image {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            NSImage(cgImage: image, size: box.size).draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else if let samples, !samples.isEmpty {
            Theme.soundLight.setFill()
            for x in stride(from: 0, to: Int(box.width), by: 2) {
                let i = x * samples.count / max(1, Int(box.width))
                let h = max(1, CGFloat(pow(10, samples[i] / 40)) * box.height * 0.9)
                NSRect(x: box.minX + CGFloat(x), y: box.midY - h / 2, width: 1, height: h).fill()
            }
        } else if !item.missing, let symbol = Theme.symbol(item.asset.layer != nil ? "curlybraces" : item.sound ? "waveform" : item.asset.isImage ? "photo" : "film", 18, Theme.faint) {
            symbol.draw(in: NSRect(x: box.midX - symbol.size.width / 2, y: box.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
        }
        if picked {
            Theme.you.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        if let range = item.asset.marks, item.length > 0 {
            Theme.controlHover.setFill()
            NSRect(x: box.minX, y: box.maxY + 2, width: box.width, height: 3).fill()
            Theme.you.setFill()
            NSRect(x: box.minX + box.width * range.start.seconds / item.length, y: box.maxY + 2,
                   width: max(1, box.width * range.duration.seconds / item.length), height: 3).fill()
        }
        if item.length > 0, item.asset.layer == nil, !item.missing || item.place == .preview {
            if let fraction {
                Theme.you.setFill()
                NSRect(x: (box.minX + box.width * fraction).rounded(), y: box.minY, width: 1, height: box.height).fill()
            }
            let stamp = MainWindowController.format(Time(seconds: (fraction ?? 1) * item.length))
            let label = NSAttributedString(string: stamp, attributes: [.font: Theme.digits(10.5), .foregroundColor: fraction == nil ? Theme.text : Theme.you])
            let w = label.size().width
            let right = max(box.maxX - 3, box.midX + w / 2 + 4)
            let r = NSRect(x: right - w - 8, y: box.maxY - 20, width: w + 8, height: 17)
            Theme.stage.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            label.draw(at: NSPoint(x: r.minX + 4, y: r.minY + 2))
        }
        let left: CGFloat = compact ? 98 : 5, top = compact ? bounds.midY - 17 : bounds.height - 38
        func text(_ s: String, _ y: CGFloat, _ x: CGFloat, _ font: NSFont, _ color: NSColor) {
            let room = bounds.width - x - (compact && item.missing ? locate.frame.width + 10 : 5)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
                .draw(in: NSRect(x: x, y: y, width: max(0, room), height: 17))
        }
        text(item.name, top, left, Theme.font(12.5, .medium), Theme.text)
        let about = item.source != nil && item.local == nil && item.source?.problem == nil ? "Preview after import" : item.about
        text(about, top + 17, tick.isHidden ? left : tick.frame.maxX + 6, Theme.small, item.place == .missing || item.source?.problem != nil ? Theme.wrong : Theme.quiet)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if picture.contains(point) { grid?.skim(self, fraction: (point.x - picture.minX) / picture.width, listen: item.sound || event.modifierFlags.contains(.option)) }
        else { grid?.leave(self) }
    }
    override func mouseExited(with event: NSEvent) { grid?.leave(self) }
    override func mouseDown(with event: NSEvent) {
        guard let grid else { return }
        // A press on the group can still turn into a drag of every selected file.
        selectOnRelease = event.clickCount == 1 && event.modifierFlags.isDisjoint(with: [.command, .shift])
            && grid.picked.count > 1 && grid.picked.contains(item.id)
        if selectOnRelease { window?.makeFirstResponder(grid); return }
        grid.pick(item, flags: event.modifierFlags)
        if event.clickCount == 2 { grid.add() }
    }
    override func mouseUp(with event: NSEvent) {
        guard selectOnRelease else { return }
        selectOnRelease = false
        grid?.pick(item, flags: [])
    }
    override func mouseDragged(with event: NSEvent) {
        selectOnRelease = false
        grid?.drag(event, tile: self)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard item.source == nil else { return nil }
        if grid?.picked.contains(item.id) != true { grid?.pick(item, flags: []) }
        return grid?.pool?.menuForSelection()
    }
    override func accessibilityPerformPress() -> Bool { grid?.pick(item, flags: []); return true }
}
