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
    private let tick = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let locate = SoftButton(title: "Locate…", target: nil, action: nil)
    private var press: NSPoint?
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
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        tick.isHidden = item.source == nil || item.source?.inProject == true || item.source?.problem != nil
        tick.state = grid?.ticked.contains(item.asset.path) == true ? .on : .off
        tick.setAccessibilityLabel("Import " + item.name)
        locate.isHidden = item.place != .missing
        var label = [item.name, item.about]
        if item.length > 0 { label.append("length " + MainWindowController.format(item.asset.info.duration)) }
        if let marks = item.asset.marks {
            label.append("in " + MainWindowController.format(marks.start))
            label.append("out " + MainWindowController.format(marks.end))
        }
        setAccessibilityLabel(label.joined(separator: ", "))
        var lines = [item.asset.path, item.about]
        if item.length > 0 { lines.append("Full length " + MainWindowController.format(item.asset.info.duration)) }
        if item.source?.problem == nil {
            if item.recorded > 0 { lines.append(item.recordedTime) }
            lines.append(item.format)
        }
        if let license = item.asset.credit?.license { lines.append("License: " + license) }
        toolTip = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let label = NSAttributedString(string: item.about, attributes: [.font: Theme.small])
        let x = max(4, (bounds.width - label.size().width - tick.intrinsicContentSize.width - 5) / 2)
        tick.frame = NSRect(origin: NSPoint(x: x.rounded(), y: bounds.height - 23), size: tick.intrinsicContentSize)
        let size = locate.intrinsicContentSize
        locate.frame = NSRect(origin: NSPoint(x: compact ? bounds.width - size.width - 5 : (bounds.width - size.width) / 2,
                                              y: compact ? (bounds.height - size.height) / 2 : picture.midY - size.height / 2), size: size)
    }

    @objc private func find() { grid?.pool?.locate(item.asset) }
    @objc private func toggle() { grid?.toggle?(item, tick.state == .on) }

    private var details: Bool { grid?.showDetails == true }
    private var caption: CGFloat { bounds.height - (details ? 94 : 60) }

    var picture: NSRect {
        let box = compact ? NSRect(x: 5, y: 5, width: 84, height: bounds.height - 14)
                          : NSRect(x: 4, y: 4, width: bounds.width - 8, height: caption - 14)
        guard let video = item.asset.info.video, video.width > 0, video.height > 0 else { return box }
        let aspect = CGFloat(video.width) / CGFloat(video.height)
        let w = min(box.width, box.height * aspect), h = w / aspect
        return NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h).integral
    }

    override func draw(_ dirty: NSRect) {
        defer {
            if let grid, grid.picked.contains(item.id) { FocusRing.draw(on: grid, in: bounds, radius: 6, onAccent: true) }
        }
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
        } else if item.place != .missing, let symbol = Theme.symbol(item.asset.layer != nil ? "curlybraces" : item.sound ? "waveform" : item.asset.isImage ? "photo" : "film", 18, Theme.faint) {
            symbol.draw(in: NSRect(x: box.midX - symbol.size.width / 2, y: box.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
        }
        if picked {
            Theme.you.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        if let range = item.asset.marks, item.length > 0 {
            Theme.controlHover.setFill()
            NSRect(x: box.minX, y: box.maxY + 3, width: box.width, height: 5).fill()
            Theme.you.setFill()
            NSRect(x: box.minX + box.width * range.start.seconds / item.length, y: box.maxY + 3,
                   width: max(2, box.width * range.duration.seconds / item.length), height: 5).fill()
        }
        if item.length > 0, item.asset.layer == nil, !item.missing || item.place == .preview {
            if let fraction {
                Theme.you.setFill()
                NSRect(x: (box.minX + box.width * fraction).rounded(), y: box.minY, width: 1, height: box.height).fill()
            }
            let duration = item.asset.marks?.duration ?? item.asset.info.duration
            let stamp = MainWindowController.format(fraction.map { Time(seconds: $0 * item.length) } ?? duration)
            let ink = fraction != nil || item.asset.marks != nil ? Theme.you : Theme.quiet
            let label = NSAttributedString(string: stamp, attributes: [.font: Theme.digits(11), .foregroundColor: ink])
            let w = label.size().width
            let x = compact ? 98 : (bounds.width - w) / 2
            label.draw(at: NSPoint(x: x.rounded(), y: compact ? 44 : caption + 2))
        }
        let left: CGFloat = compact ? 98 : 4
        func text(_ s: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor, ticked: Bool = false) {
            let x = ticked ? tick.frame.maxX + 5 : left
            let room = bounds.width - x - (compact && !locate.isHidden ? locate.frame.width + 10 : 4)
            let style = NSMutableParagraphStyle()
            style.alignment = compact || ticked ? .left : .center
            style.lineBreakMode = .byTruncatingMiddle
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
                .draw(in: NSRect(x: x, y: y, width: max(0, room), height: 17))
        }
        let top = compact ? (item.length > 0 ? 8 : 16) : caption + 19
        text(item.name, top, Theme.font(12.5, .medium), Theme.text)
        if details, item.source?.problem == nil {
            text(item.recordedTime, top + 17, Theme.small, Theme.quiet)
            text(item.format.components(separatedBy: " · ").prefix(2).joined(separator: " · "), top + 34, Theme.small, Theme.quiet)
        }
        text(item.about, compact ? top + 18 : bounds.height - 22, Theme.small,
             item.place == .missing || item.source?.problem != nil ? Theme.wrong : Theme.quiet, ticked: !tick.isHidden)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // A tile scrolling under a still pointer also gets mouseEntered. Only
    // movement or a click on the picture gives it I and O.
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if picture.contains(point) { grid?.skim(self, fraction: (point.x - picture.minX) / picture.width, listen: event.type == .mouseMoved && (item.sound || event.modifierFlags.contains(.option))) }
        else { grid?.leave(self) }
    }
    override func mouseExited(with event: NSEvent) { grid?.leave(self) }
    override func mouseDown(with event: NSEvent) {
        guard let grid else { return }
        mouseMoved(with: event)
        press = event.locationInWindow
        // A press on the group can still turn into a drag of every selected file.
        selectOnRelease = event.clickCount == 1 && event.modifierFlags.isDisjoint(with: [.command, .shift])
            && grid.picked.count > 1 && grid.picked.contains(item.id)
        if selectOnRelease { window?.makeFirstResponder(grid); return }
        grid.pick(item, flags: event.modifierFlags)
        if event.clickCount == 2 { grid.add() }
    }
    override func mouseUp(with event: NSEvent) {
        press = nil
        guard selectOnRelease else { return }
        selectOnRelease = false
        grid?.pick(item, flags: [])
    }
    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        guard let press, hypot(point.x - press.x, point.y - press.y) >= 4 else { return }
        self.press = nil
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
