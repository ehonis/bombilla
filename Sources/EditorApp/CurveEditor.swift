import AppKit
import EditorCore

/// Tone curves drawn by hand: click on the curve to add a point, drag it,
/// drag it out of the square or double-click it to take it away.
@MainActor
final class CurveEditor: NSView {
    /// The curve being edited, and every curve of the look (the others are drawn faintly).
    var channel = ToneCurve.all { didSet { needsDisplay = true } }
    var curves: [String: [[Double]]] = [:] { didSet { if held == nil { needsDisplay = true } } }
    /// A change to the edited curve; `final` when the mouse lets go.
    var changed: ((_ points: [[Double]], _ final: Bool) -> Void)?

    private var points: [[Double]] = []
    private var held: Int?
    private var before: [[Double]] = []

    private static let straight = [[0.0, 0.0], [1.0, 1.0]]
    var shown: [[Double]] { held != nil ? points : curves[channel.rawValue] ?? Self.straight }
    var isDragging: Bool { held != nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 292, height: 176) }
    override func accessibilityLabel() -> String? { "Tone curve, \(channel.rawValue)" }
    override func isAccessibilityElement() -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var square: NSRect { bounds.insetBy(dx: 6, dy: 6) }
    func place(_ p: [Double]) -> NSPoint { NSPoint(x: square.minX + p[0] * square.width, y: square.minY + p[1] * square.height) }
    private func value(_ q: NSPoint) -> [Double] { [(q.x - square.minX) / square.width, (q.y - square.minY) / square.height] }

    static func color(_ c: ToneCurve) -> NSColor {
        switch c {
        case .all: NSColor(white: 0.92, alpha: 1)
        case .red: NSColor(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1)
        case .green: NSColor(srgbRed: 0.45, green: 0.85, blue: 0.45, alpha: 1)
        case .blue: NSColor(srgbRed: 0.45, green: 0.65, blue: 1, alpha: 1)
        }
    }

    override func draw(_ dirty: NSRect) {
        let r = square
        NSColor(white: 0.07, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        NSColor(white: 1, alpha: 0.08).setStroke()
        for i in 1..<4 {
            let f = CGFloat(i) / 4, p = NSBezierPath()
            p.move(to: NSPoint(x: r.minX + f * r.width, y: r.minY)); p.line(to: NSPoint(x: r.minX + f * r.width, y: r.maxY))
            p.move(to: NSPoint(x: r.minX, y: r.minY + f * r.height)); p.line(to: NSPoint(x: r.maxX, y: r.minY + f * r.height))
            p.stroke()
        }
        let d = NSBezierPath()
        d.move(to: NSPoint(x: r.minX, y: r.minY)); d.line(to: NSPoint(x: r.maxX, y: r.maxY))
        d.stroke()
        for c in ToneCurve.allCases where c != channel { if let p = curves[c.rawValue] { stroke(p, Self.color(c).withAlphaComponent(0.4), 1) } }
        let color = Self.color(channel)
        stroke(shown, color, 1.8)
        for (i, p) in shown.enumerated() {
            let q = place(p), dot = NSBezierPath(ovalIn: NSRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8))
            (i == held ? color : NSColor(white: 0.07, alpha: 1)).setFill()
            dot.fill()
            color.setStroke()
            dot.lineWidth = 1.5
            dot.stroke()
        }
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

    override func mouseDown(with e: NSEvent) {
        let q = convert(e.locationInWindow, from: nil)
        before = shown
        points = before
        let near = points.indices.min { hypot(place(points[$0]).x - q.x, place(points[$0]).y - q.y) < hypot(place(points[$1]).x - q.x, place(points[$1]).y - q.y) }
        if let near, hypot(place(points[near]).x - q.x, place(points[near]).y - q.y) < 11 {
            if e.clickCount == 2, points.count > 2 {
                points.remove(at: near)
                finish()
                return
            }
            held = near
        } else {
            let v = value(q)
            guard points.count < ToneCurve.maxPoints, (0.01...0.99).contains(v[0]) else { return }
            let i = points.firstIndex { $0[0] > v[0] } ?? points.count
            points.insert(v.map { min(1, max(0, $0)) }, at: i)
            held = i
        }
        move(q)
    }

    override func mouseDragged(with e: NSEvent) {
        guard held != nil else { return }
        move(convert(e.locationInWindow, from: nil))
    }

    override func mouseUp(with e: NSEvent) {
        guard let i = held else { return }
        if points.count > 2, !bounds.insetBy(dx: -24, dy: -24).contains(convert(e.locationInWindow, from: nil)) { points.remove(at: i) }
        finish()
    }

    private func move(_ q: NSPoint) {
        guard let i = held else { return }
        let v = value(q)
        let low = i > 0 ? points[i - 1][0] + 0.01 : 0, high = i + 1 < points.count ? points[i + 1][0] - 0.01 : 1
        points[i] = [min(max(low, high), max(low, v[0])), min(1, max(0, v[1]))].map { ($0 * 1000).rounded() / 1000 }
        needsDisplay = true
        changed?(points, false)
    }

    private func finish() {
        held = nil
        // Shown until the project has it, so the curve does not jump back.
        curves[channel.rawValue] = points
        needsDisplay = true
        changed?(points == before ? before : points, true)
    }
}
