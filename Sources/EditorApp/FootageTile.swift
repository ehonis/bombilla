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
    let tick = TickBox(checkboxWithTitle: "", target: nil, action: nil)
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
        tick.isEnabled = grid?.canTick != false
        // VoiceOver asks the cell, and that one doesn't say what its button was told.
        for v in [tick, tick.cell] as [(any NSAccessibilityProtocol)?] { v?.setAccessibilityLabel("Import " + item.name) }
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
        // The box itself stands under the first letter of the name; the room for its ring reaches past it.
        tick.frame = NSRect(x: Self.inset - TickBox.room, y: (top + 26 - TickBox.side / 2).rounded(), width: TickBox.side, height: TickBox.side)
        let size = locate.intrinsicContentSize
        locate.frame = NSRect(origin: NSPoint(x: compact ? bounds.width - size.width - 5 : picture.midX - size.width / 2,
                                              y: compact ? (bounds.height - size.height) / 2 : picture.midY - size.height / 2), size: size)
    }

    @objc private func find() { grid?.pool?.locate(item.asset) }
    @objc private func toggle() { grid?.toggle?(item, tick.state == .on) }

    private var details: Bool { grid?.showDetails == true }
    /// The room around a picture, and under it for the marked part, the name and a line of facts.
    static let inset: CGFloat = 8, caption: CGFloat = 54
    private var top: CGFloat { compact ? 15 : bounds.height - Self.caption - (details ? 34 : 0) + 11 }
    private let well = NSRect(x: 8, y: 7, width: 56, height: 52)

    var picture: NSRect {
        guard compact else { return grid?.picture(in: self) ?? bounds }
        guard let video = item.asset.info.video, video.width > 0, video.height > 0 else { return well }
        let aspect = CGFloat(video.width) / CGFloat(video.height)
        let w = min(well.width, well.height * aspect), h = w / aspect
        return NSRect(x: well.midX - w / 2, y: well.midY - h / 2, width: w, height: h).integral
    }

    /// What it is, how long, and what is true of it: "Video · 0:12 · Unused". On a card the check
    /// says that it is new.
    private var facts: String {
        let length = item.length > 0 && item.place != .missing ? FootageItem.clock(item.length) : nil
        if let source = item.source, source.problem == nil {
            return ((source.inProject ? ["Imported"] : []) + [length, CardView.size(source.megabytes)].compactMap { $0 }).joined(separator: " · ")
        }
        var parts = item.about.components(separatedBy: " · ")
        if let length, item.source == nil { parts.insert(length, at: 1) }
        return parts.joined(separator: " · ")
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
        (compact ? NSBezierPath(roundedRect: well, xRadius: 4, yRadius: 4) : path).fill()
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
        } else if item.place != .missing, let symbol = Theme.symbol(item.symbol, 18, Theme.faint) {
            symbol.draw(in: NSRect(x: box.midX - symbol.size.width / 2, y: box.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            // Nothing is drawn of this layer yet: say what it waits for.
            if !compact, item.asset.layer != nil, let word = grid?.pool?.owner?.layerStates[item.id]?.word {
                let s = NSAttributedString(string: word, attributes: [.font: Theme.small, .foregroundColor: Theme.quiet]), size = s.size()
                if size.width < box.width { s.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY + symbol.size.height / 2 + 6)) }
            }
        }
        // With the keyboard here the whole cell has the ring. One line says it.
        if picked, grid.map(FocusRing.isFocused) != true {
            Theme.you.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        if let range = item.asset.marks, item.length > 0 {
            let mark: CGFloat = compact ? 3 : 5
            Theme.controlHover.setFill()
            NSRect(x: box.minX, y: box.maxY + 2, width: box.width, height: mark).fill()
            Theme.you.setFill()
            NSRect(x: box.minX + box.width * range.start.seconds / item.length, y: box.maxY + 2,
                   width: max(2, box.width * range.duration.seconds / item.length), height: mark).fill()
        }
        let plays = item.length > 0 && item.place != .missing
        if plays, let fraction {
            Theme.you.setFill()
            NSRect(x: (box.minX + box.width * fraction).rounded(), y: box.minY, width: 1, height: box.height).fill()
        }
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let room = bounds.width - x - (compact && !locate.isHidden ? locate.frame.width + 10 : Self.inset)
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
                .draw(in: NSRect(x: x, y: y, width: max(0, room), height: 17))
        }
        let left = compact ? 72 : Self.inset
        text(item.name, left, top, Theme.font(12.5, .medium), Theme.text)
        // Under the pointer the time there, then the length of the marked part, otherwise the facts.
        let under = tick.isHidden ? left : tick.frame.maxX + 3
        if plays, let t = fraction.map({ Time(seconds: $0 * item.length) }) ?? item.asset.marks?.duration {
            text(MainWindowController.format(t) + (fraction == nil ? " marked" : ""), under, top + 18, Theme.digits(11), Theme.you)
        } else {
            text(facts, under, top + 18, Theme.small, item.place == .missing || item.source?.problem != nil ? Theme.wrong : Theme.quiet)
        }
        if details, item.source?.problem == nil {
            text(item.recordedTime, left, top + 35, Theme.small, Theme.quiet)
            text(item.format.components(separatedBy: " · ").prefix(2).joined(separator: " · "), left, top + 52, Theme.small, Theme.quiet)
        }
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
        if event.clickCount == 2 { if item.source == nil { grid.add() } else { grid.open(self) } }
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
