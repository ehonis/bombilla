import AppKit
import EditorCore

/// Tone curves drawn by hand with a live 128-bin histogram behind the grid,
/// point selection, keyboard nudging / deletion, ⌥ fine drag, ⇧ diagonal snap,
/// and an inline `In · Out` coordinate readout.
@MainActor
final class CurveEditor: NSView, DragControl, TakesKeys {
    /// The curve being edited, and every curve of the look (the others are drawn faintly).
    var channel = ToneCurve.all { didSet { selected = nil; needsDisplay = true } }
    var curves: [String: [[Double]]] = [:] { didSet { if held == nil { needsDisplay = true } } }
    /// A change to the edited curve; `final` when the mouse lets go.
    var changed: ((_ points: [[Double]], _ final: Bool) -> Void)?

    /// Precomputed 128-bin histograms per channel (`"all"`, `"red"`, `"green"`, `"blue"`), normalized 0…1.
    private var histograms: [ToneCurve: [Float]] = [:]

    private var points: [[Double]] = []
    private var held: Int?
    private var selected: Int? { didSet { if selected != oldValue { needsDisplay = true } } }
    private var hoveredPoint: Int? { didSet { if hoveredPoint != oldValue { needsDisplay = true } } }
    private var before: [[Double]] = []
    private var lastMouse = NSPoint.zero
    /// The last move was a fine one.
    private var fine = false
    /// From the point to the pointer when it was taken, so taking it does not move it.
    private var grab = CGSize.zero
    private var deletingOutside = false

    private static let straight = [[0.0, 0.0], [1.0, 1.0]]
    var shown: [[Double]] { held != nil ? points : curves[channel.rawValue] ?? Self.straight }
    var isDragging: Bool { held != nil }
    var isFinal: Bool { held == nil }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 196) }
    override func accessibilityLabel() -> String? { "Tone curve, \(channel.rawValue)" }
    override func accessibilityValue() -> Any? {
        let pts = shown
        if let i = selected ?? held, pts.indices.contains(i) {
            return "Point \(i + 1): In \(Int((pts[i][0] * 255).rounded())), Out \(Int((pts[i][1] * 255).rounded()))"
        }
        return "\(pts.count) points"
    }
    override func isAccessibilityElement() -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    private var square: NSRect { bounds.insetBy(dx: 8, dy: 8) }
    func place(_ p: [Double]) -> NSPoint { NSPoint(x: square.minX + p[0] * square.width, y: square.minY + p[1] * square.height) }
    private func value(_ q: NSPoint) -> [Double] { [(q.x - square.minX) / max(1, square.width), (q.y - square.minY) / max(1, square.height)] }

    /// Computes a 128-bin luma + RGB histogram from `image` (downsampled to 128×128 so it takes < 1 ms).
    func setHistogram(from image: CGImage?) {
        guard let image else { histograms = [:]; needsDisplay = true; return }
        let side = 128
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        let bins = 128
        var rBins = [Int](repeating: 0, count: bins)
        var gBins = [Int](repeating: 0, count: bins)
        var bBins = [Int](repeating: 0, count: bins)
        var lBins = [Int](repeating: 0, count: bins)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
            let l = (r * 54 + g * 183 + b * 19) >> 8
            rBins[r >> 1] += 1
            gBins[g >> 1] += 1
            bBins[b >> 1] += 1
            lBins[l >> 1] += 1
        }
        func norm(_ raw: [Int]) -> [Float] {
            // Soft peak clamping at 98th percentile so a black letterbox bar doesn't flatten the rest.
            let sorted = raw.sorted()
            let cap = max(1, sorted[Int(Double(sorted.count - 1) * 0.97)])
            return raw.map { min(1, Float($0) / Float(cap)) }
        }
        histograms = [.all: norm(lBins), .red: norm(rBins), .green: norm(gBins), .blue: norm(bBins)]
        needsDisplay = true
    }

    static func color(_ c: ToneCurve) -> NSColor {
        switch c {
        case .all: NSColor(white: 0.92, alpha: 1)
        case .red: NSColor(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1)
        case .green: NSColor(srgbRed: 0.45, green: 0.85, blue: 0.45, alpha: 1)
        case .blue: NSColor(srgbRed: 0.45, green: 0.65, blue: 1, alpha: 1)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { needsDisplay = true }
        return ok
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        let r = square
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9)
        Theme.ground.setFill()
        bgPath.fill()

        // Histogram underlay behind the grid
        if let hist = histograms[channel], hist.count >= 2 {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).addClip()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: r.minX, y: r.minY))
            for (i, v) in hist.enumerated() {
                let x = r.minX + CGFloat(i) / CGFloat(hist.count - 1) * r.width
                let y = r.minY + CGFloat(v) * r.height * 0.82
                path.line(to: NSPoint(x: x, y: y))
            }
            path.line(to: NSPoint(x: r.maxX, y: r.minY))
            path.close()
            Self.color(channel).withAlphaComponent(0.14).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 4×4 subtle grid + diagonal baseline
        Theme.line.withAlphaComponent(0.75).setStroke()
        for i in 1..<4 {
            let f = CGFloat(i) / 4, p = NSBezierPath()
            p.move(to: NSPoint(x: r.minX + f * r.width, y: r.minY)); p.line(to: NSPoint(x: r.minX + f * r.width, y: r.maxY))
            p.move(to: NSPoint(x: r.minX, y: r.minY + f * r.height)); p.line(to: NSPoint(x: r.maxX, y: r.minY + f * r.height))
            p.lineWidth = 0.75
            p.stroke()
        }
        let d = NSBezierPath()
        d.move(to: NSPoint(x: r.minX, y: r.minY)); d.line(to: NSPoint(x: r.maxX, y: r.maxY))
        Theme.line.setStroke()
        d.lineWidth = 1
        d.stroke()

        // Other channels faintly
        for c in ToneCurve.allCases where c != channel {
            if let p = curves[c.rawValue] { stroke(p, Self.color(c).withAlphaComponent(0.35), 1) }
        }
        let color = Self.color(channel)
        let pts = shown
        stroke(pts, color, 1.8)

        for (i, p) in pts.enumerated() {
            if deletingOutside && i == held { continue }
            let q = place(p)
            let isActive = i == held || i == selected
            let isHov = i == hoveredPoint
            if isActive {
                Theme.you.withAlphaComponent(0.3).setFill()
                NSBezierPath(ovalIn: NSRect(x: q.x - 8, y: q.y - 8, width: 16, height: 16)).fill()
            }
            let rad: CGFloat = isActive || isHov ? 4.5 : 3.8
            let dot = NSBezierPath(ovalIn: NSRect(x: q.x - rad, y: q.y - rad, width: rad * 2, height: rad * 2))
            (isActive ? Theme.you : Theme.ground).setFill()
            dot.fill()
            (isActive ? Theme.text : color).setStroke()
            dot.lineWidth = 1.5
            dot.stroke()
        }

        // Active / hovered point coordinate badge (In 0–255 · Out 0–255)
        let badgeIdx = held ?? hoveredPoint ?? selected
        if let idx = badgeIdx, pts.indices.contains(idx), !deletingOutside {
            let p = pts[idx]
            let inVal = Int((p[0] * 255).rounded()), outVal = Int((p[1] * 255).rounded())
            let badge = NSAttributedString(string: "In \(inVal) · Out \(outVal)",
                                           attributes: [.font: Theme.digits(10, .medium), .foregroundColor: Theme.text])
            let sz = badge.size()
            let pill = NSRect(x: r.maxX - sz.width - 12, y: r.minY + 4, width: sz.width + 10, height: sz.height + 4)
            Theme.pane.withAlphaComponent(0.88).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
            Theme.line.setStroke()
            NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).stroke()
            badge.draw(at: NSPoint(x: pill.minX + 5, y: pill.minY + 2))
        }

        let borderColor = ControlDraw.isFocused(self) ? Theme.you : Theme.line
        borderColor.setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 8.5, yRadius: 8.5)
        border.lineWidth = ControlDraw.isFocused(self) ? 1.5 : 1
        border.stroke()
    }

    private func stroke(_ pts: [[Double]], _ color: NSColor, _ width: CGFloat) {
        let t = ToneCurve.table(pts, count: 128), path = NSBezierPath()
        for (i, v) in t.enumerated() {
            let q = place([Double(i) / 127, v])
            if i == 0 { path.move(to: q) } else { path.line(to: q) }
        }
        path.lineWidth = width
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }

    // MARK: mouse & keyboard

    override func mouseMoved(with e: NSEvent) {
        let q = convert(e.locationInWindow, from: nil)
        let pts = shown
        let near = pts.indices.min { hypot(place(pts[$0]).x - q.x, place(pts[$0]).y - q.y) < hypot(place(pts[$1]).x - q.x, place(pts[$1]).y - q.y) }
        if let near, hypot(place(pts[near]).x - q.x, place(pts[near]).y - q.y) < 11 {
            hoveredPoint = near
        } else {
            hoveredPoint = nil
        }
    }

    override func mouseExited(with e: NSEvent) { hoveredPoint = nil }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let q = convert(e.locationInWindow, from: nil)
        lastMouse = q
        deletingOutside = false
        fine = false
        before = shown
        points = before
        let near = points.indices.min { hypot(place(points[$0]).x - q.x, place(points[$0]).y - q.y) < hypot(place(points[$1]).x - q.x, place(points[$1]).y - q.y) }
        if let near, hypot(place(points[near]).x - q.x, place(points[near]).y - q.y) < 11 {
            if e.clickCount == 2, points.count > 2 {
                points.remove(at: near)
                selected = nil
                finish()
                return
            }
            held = near
            selected = near
            grab = CGSize(width: q.x - place(points[near]).x, height: q.y - place(points[near]).y)
            needsDisplay = true
        } else {
            let v = value(q)
            guard points.count < ToneCurve.maxPoints, (0.01...0.99).contains(v[0]) else { return }
            let i = points.firstIndex { $0[0] > v[0] } ?? points.count
            points.insert(v.map { min(1, max(0, $0)) }, at: i)
            held = i
            selected = i
            grab = .zero
            move(q, mods: e.modifierFlags)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard held != nil else { return }
        let q = convert(e.locationInWindow, from: nil)
        deletingOutside = points.count > 2 && !bounds.insetBy(dx: -24, dy: -24).contains(q)
        let option = e.modifierFlags.contains(.option)
        // As on a slider: letting go of Option can move the hand a little before the mouse is up.
        if fine, !option, hypot(q.x - lastMouse.x, q.y - lastMouse.y) <= 3 { return }
        if fine, !option, let i = held {
            // From here on the point goes with the pointer again, from where it is.
            let at = place(points[i])
            grab = CGSize(width: lastMouse.x - at.x, height: lastMouse.y - at.y)
        }
        fine = option
        move(q, mods: e.modifierFlags)
        lastMouse = q
    }

    override func mouseUp(with e: NSEvent) {
        guard let i = held else { return }
        if points.count > 2, !bounds.insetBy(dx: -24, dy: -24).contains(convert(e.locationInWindow, from: nil)) {
            points.remove(at: i)
            selected = nil
        }
        deletingOutside = false
        finish()
    }

    private func move(_ q: NSPoint, mods: NSEvent.ModifierFlags) {
        guard let i = held else { return }
        var v: [Double]
        if mods.contains(.option) {
            let dx = Double((q.x - lastMouse.x) / max(1, square.width)) * 0.2
            let dy = Double((q.y - lastMouse.y) / max(1, square.height)) * 0.2
            v = [points[i][0] + dx, points[i][1] + dy]
        } else {
            v = value(NSPoint(x: q.x - grab.width, y: q.y - grab.height))
        }
        if mods.contains(.shift) {
            // Snap gently to diagonal if close, else 1/8 grid
            if abs(v[1] - v[0]) < 0.04 { v[1] = v[0] }
            else { v[1] = (v[1] * 8).rounded() / 8 }
        }
        let low = i > 0 ? points[i - 1][0] + 0.01 : 0, high = i + 1 < points.count ? points[i + 1][0] - 0.01 : 1
        points[i] = [min(max(low, high), max(low, v[0])), min(1, max(0, v[1]))].map { ($0 * 1000).rounded() / 1000 }
        needsDisplay = true
        changed?(points, false)
    }

    func letGo() {
        guard held != nil else { return }
        held = nil
        deletingOutside = false
        // A point the drag had added is gone again.
        if let s = selected, !before.indices.contains(s) || before.count != points.count { selected = nil }
        needsDisplay = true
    }

    func showAgain() { if held != nil { changed?(points, false) } }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { leave() } }
    override func viewDidHide() { super.viewDidHide(); leave() }

    /// The keys of a picked point. Without one Delete stays the clip's.
    func takes(_ key: String) -> Bool {
        guard let i = selected, shown.indices.contains(i) else { return false }
        return key == "delete" || key == "forwarddelete" || ControlKeys.isArrow(key)
    }

    override func keyDown(with e: NSEvent) {
        let pts = shown
        guard let i = selected, pts.indices.contains(i) else { super.keyDown(with: e); return }
        if e.keyCode == 51 || e.keyCode == 117 { // Backspace / Delete
            guard pts.count > 2 else { return }
            before = pts
            points = pts
            points.remove(at: i)
            selected = nil
            finish()
            return
        }
        let mods = e.modifierFlags
        let step = mods.contains(.shift) ? 0.02 : mods.contains(.option) ? 0.001 : 0.005
        var dx = 0.0, dy = 0.0
        switch e.keyCode {
        case 123: dx = -step
        case 124: dx = step
        case 126: dy = step
        case 125: dy = -step
        default: super.keyDown(with: e); return
        }
        before = pts
        points = pts
        let low = i > 0 ? points[i - 1][0] + 0.01 : 0, high = i + 1 < points.count ? points[i + 1][0] - 0.01 : 1
        points[i] = [min(max(low, high), max(low, points[i][0] + dx)), min(1, max(0, points[i][1] + dy))].map { ($0 * 1000).rounded() / 1000 }
        finish()
    }

    private func finish() {
        held = nil
        curves[channel.rawValue] = points
        needsDisplay = true
        changed?(points == before ? before : points, true)
    }
}
