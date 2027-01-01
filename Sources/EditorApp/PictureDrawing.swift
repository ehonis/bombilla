import AppKit
import EditorCore

/// What the handles on the picture look like.
extension PictureOverlay {
    override func draw(_ dirty: NSRect) {
        guard !covered else { return }
        switch mode {
        case .transform:
            drawTransformMode()
        case .crop:
            drawCropMode()
        case .mask:
            drawMaskMode()
        }
        if let badge { drawBadge(badge.text, near: badge.at) }
    }

    /// The outline stays on the true edge. Only move a handle that would
    /// be clipped by the view, never bring a corner outside the view back in.
    func handleCenter(_ p: CGPoint) -> CGPoint {
        func inset(_ x: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            guard x >= low - 0.5, x <= high + 0.5 else { return x }
            return max(low + 5, min(x, high - 5))
        }
        return CGPoint(x: inset(p.x, bounds.minX, bounds.maxX), y: inset(p.y, bounds.minY, bounds.maxY))
    }

    private func drawTransformMode() {
        for o in outlines {
            let path = outline(o.corners)
            let isPicked = o.part == .clip || o.part == picked.map(Part.cover)
            NSColor.black.withAlphaComponent(0.6).setStroke()
            path.lineWidth = 3
            path.stroke()
            (o.part == .clip || isPicked ? Theme.you : NSColor.white.withAlphaComponent(0.85)).setStroke()
            path.lineWidth = isPicked ? 1.5 : 1
            path.stroke()
            for corner in o.corners {
                let c = handleCenter(corner)
                let k = NSBezierPath(ovalIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                NSColor.white.setFill()
                k.fill()
                NSColor.black.withAlphaComponent(0.6).setStroke()
                k.lineWidth = 1
                k.stroke()
            }
            if !o.name.isEmpty, let top = o.corners.min(by: { $0.y < $1.y }) {
                let text = NSAttributedString(string: o.name, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white])
                let at = CGPoint(x: o.corners.map(\.x).min()!, y: max(0, top.y - 20)), size = text.size()
                NSColor.black.withAlphaComponent(0.65).setFill()
                NSBezierPath(roundedRect: CGRect(x: at.x, y: at.y, width: size.width + 10, height: size.height + 4), xRadius: 4, yRadius: 4).fill()
                text.draw(at: CGPoint(x: at.x + 5, y: at.y + 2))
            }
        }

        // Rotation handle on selected clip
        if let anchor = rotateAnchorPoint, let handle = rotateHandlePoint {
            let stem = NSBezierPath()
            stem.move(to: anchor)
            stem.line(to: handle)
            NSColor.black.withAlphaComponent(0.6).setStroke()
            stem.lineWidth = 3
            stem.stroke()
            Theme.you.setStroke()
            stem.lineWidth = 1.5
            stem.stroke()

            let circle = NSBezierPath(ovalIn: CGRect(x: handle.x - 6, y: handle.y - 6, width: 12, height: 12))
            Theme.pane.setFill()
            circle.fill()
            (drag?.part == .rotateHandle ? Theme.you : NSColor.white).setStroke()
            circle.lineWidth = 1.75
            circle.stroke()

            if let sym = Theme.symbol("arrow.trianglehead.2.clockwise.rotate.90", 7, Theme.you, .bold) {
                sym.draw(in: NSRect(x: handle.x - sym.size.width / 2, y: handle.y - sym.size.height / 2, width: sym.size.width, height: sym.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    private func drawCropMode() {
        guard let clipOutline = outlines.first(where: { $0.part == .clip }), clipOutline.corners.count == 4 else { return }
        let cs = clipOutline.corners
        let r = CGRect(x: canvasRect.minX, y: canvasTopY, width: canvasRect.width, height: canvasRect.height)

        // What is cut away stays to be seen, dimmed.
        let scrim = NSBezierPath(rect: r)
        let inner = outline(cs)
        scrim.append(inner)
        scrim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.6).setFill()
        scrim.fill()
        if wholeCorners.count == 4 {
            let whole = outline(wholeCorners)
            whole.setLineDash([4, 4], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.35).setStroke()
            whole.lineWidth = 1
            whole.stroke()
        }

        // Subtle rule-of-thirds guides inside crop rect
        NSColor.white.withAlphaComponent(drag != nil ? 0.35 : 0.16).setStroke()
        let grid = NSBezierPath()
        for f in [CGFloat(1) / 3, CGFloat(2) / 3] {
            let top = lerp(cs[0], cs[1], f), bot = lerp(cs[3], cs[2], f)
            let left = lerp(cs[0], cs[3], f), right = lerp(cs[1], cs[2], f)
            grid.move(to: top); grid.line(to: bot)
            grid.move(to: left); grid.line(to: right)
        }
        grid.lineWidth = 0.75
        grid.stroke()

        // Crisp white crop border
        NSColor.black.withAlphaComponent(0.5).setStroke()
        inner.lineWidth = 3
        inner.stroke()
        NSColor.white.setStroke()
        inner.lineWidth = 1.5
        inner.stroke()

        // 4 bold white edge bars (22×4 pt capsules)
        let edges: [(CGPoint, CGPoint)] = [(cs[0], cs[1]), (cs[1], cs[2]), (cs[2], cs[3]), (cs[3], cs[0])]
        for (i, (a, b)) in edges.enumerated() {
            let mid = lerp(a, b, 0.5)
            let len = max(1, hypot(b.x - a.x, b.y - a.y))
            let ux = (b.x - a.x) / len, uy = (b.y - a.y) / len
            let half: CGFloat = min(11, len * 0.25)
            let p1 = CGPoint(x: mid.x - ux * half, y: mid.y - uy * half)
            let p2 = CGPoint(x: mid.x + ux * half, y: mid.y + uy * half)
            let bar = NSBezierPath()
            bar.move(to: p1); bar.line(to: p2)
            bar.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.6).setStroke()
            bar.lineWidth = 6
            bar.stroke()
            (drag?.part == .cropEdge(i) ? Theme.you : NSColor.white).setStroke()
            bar.lineWidth = 3.5
            bar.stroke()
        }

        // 4 bold white L-corner brackets (14 pt arms)
        for i in 0..<4 {
            let c = cs[i], prev = cs[(i + 3) % 4], next = cs[(i + 1) % 4]
            let a = stepAlong(from: c, toward: prev, by: 14)
            let b = stepAlong(from: c, toward: next, by: 14)
            let bracket = NSBezierPath()
            bracket.move(to: a); bracket.line(to: c); bracket.line(to: b)
            bracket.lineCapStyle = .round
            bracket.lineJoinStyle = .round
            NSColor.black.withAlphaComponent(0.6).setStroke()
            bracket.lineWidth = 5.5
            bracket.stroke()
            (drag?.part == .cropCorner(i) ? Theme.you : NSColor.white).setStroke()
            bracket.lineWidth = 3
            bracket.stroke()
        }

        drawHint("Drag an edge or a corner · ⌥ both sides · ↩ when done", beside: CGRect(points: wholeCorners))
    }

    private func drawMaskMode() {
        guard let m = clip?.mask else { return }
        let r = CGRect(x: canvasRect.minX, y: canvasTopY, width: canvasRect.width, height: canvasRect.height)
        let g = maskGeometry(m)

        // Mask shape outline
        let shape: NSBezierPath
        if m.shape == .ellipse {
            shape = NSBezierPath(ovalIn: g.rect)
        } else {
            shape = NSBezierPath(roundedRect: g.rect, xRadius: g.radius, yRadius: g.radius)
        }

        // Where its soft edge ends
        let featherPath = m.shape == .ellipse ? NSBezierPath(ovalIn: g.soft)
            : NSBezierPath(roundedRect: g.soft, xRadius: g.radius + (g.rect.minX - g.soft.minX), yRadius: g.radius + (g.rect.minX - g.soft.minX))
        featherPath.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.black.withAlphaComponent(0.55).setStroke()
        featherPath.lineWidth = 2.5
        featherPath.stroke()
        NSColor.white.withAlphaComponent(0.8).setStroke()
        featherPath.lineWidth = 1.2
        featherPath.stroke()

        // Main mask contour
        NSColor.black.withAlphaComponent(0.6).setStroke()
        shape.lineWidth = 3
        shape.stroke()
        Theme.you.setStroke()
        shape.lineWidth = 1.75
        shape.stroke()

        // Corner resize handles
        for (i, c) in g.corners.enumerated() {
            let k = NSBezierPath(ovalIn: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9))
            (drag?.part == .maskCorner(i) ? Theme.you : NSColor.white).setFill()
            k.fill()
            NSColor.black.withAlphaComponent(0.65).setStroke()
            k.lineWidth = 1
            k.stroke()
        }

        // Center crosshair
        let cx = g.rect.midX, cy = g.rect.midY
        let cross = NSBezierPath()
        cross.move(to: CGPoint(x: cx - 6, y: cy)); cross.line(to: CGPoint(x: cx + 6, y: cy))
        cross.move(to: CGPoint(x: cx, y: cy - 6)); cross.line(to: CGPoint(x: cx, y: cy + 6))
        NSColor.black.withAlphaComponent(0.6).setStroke()
        cross.lineWidth = 3
        cross.stroke()
        Theme.you.setStroke()
        cross.lineWidth = 1.5
        cross.stroke()

        // Corner-radius inner dot (rectangle only)
        if m.shape == .rectangle {
            let rh = g.radiusHandle
            let dot = NSBezierPath(ovalIn: CGRect(x: rh.x - 4.5, y: rh.y - 4.5, width: 9, height: 9))
            (drag?.part == .maskRadius ? Theme.you : NSColor.white).setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.65).setStroke()
            dot.lineWidth = 1
            dot.stroke()
        }

        // Feather diamond handle on top of feather contour
        let fh = g.featherHandle
        let diamond = NSBezierPath()
        diamond.move(to: CGPoint(x: fh.x, y: fh.y - 5.5))
        diamond.line(to: CGPoint(x: fh.x + 5.5, y: fh.y))
        diamond.line(to: CGPoint(x: fh.x, y: fh.y + 5.5))
        diamond.line(to: CGPoint(x: fh.x - 5.5, y: fh.y))
        diamond.close()
        (drag?.part == .maskFeather ? Theme.you : NSColor.white).setFill()
        diamond.fill()
        NSColor.black.withAlphaComponent(0.65).setStroke()
        diamond.lineWidth = 1
        diamond.stroke()

        drawHint("Drag the mask or its handles · ↩ when done", beside: r)
    }

    /// A line about the handles where it covers nothing: over the picture, under
    /// it or beside it. Without room it is left out; the panel's button is there.
    private func drawHint(_ text: String, beside r: CGRect) {
        let s = NSAttributedString(string: text, attributes: [.font: Theme.font(11, .medium), .foregroundColor: Theme.quiet])
        let size = CGSize(width: ceil(s.size().width) + 18, height: ceil(s.size().height) + 8)
        let x = min(bounds.maxX - size.width - 4, max(4, r.midX - size.width / 2))
        let places = [CGPoint(x: x, y: r.minY - size.height - 12), CGPoint(x: x, y: r.maxY + 12),
                      CGPoint(x: r.maxX + 16, y: r.minY + 8), CGPoint(x: r.minX - 16 - size.width, y: r.minY + 8)]
        guard let at = places.first(where: { bounds.contains(CGRect(origin: $0, size: size)) }) else { return }
        let pill = NSBezierPath(roundedRect: CGRect(origin: at, size: size), xRadius: 6, yRadius: 6)
        Theme.pane.withAlphaComponent(0.9).setFill()
        pill.fill()
        s.draw(at: CGPoint(x: at.x + 9, y: at.y + 4))
    }

    private func outline(_ cs: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: cs[0])
        for c in cs.dropFirst() { path.line(to: c) }
        path.close()
        return path
    }

    private func drawBadge(_ text: String, near pt: CGPoint) {
        let s = NSAttributedString(string: text, attributes: [.font: Theme.digits(11, .semibold), .foregroundColor: Theme.onYou])
        let sz = s.size()
        let x = min(bounds.maxX - sz.width - 14, max(8, pt.x + 12))
        let y = min(bounds.maxY - sz.height - 10, max(8, pt.y - sz.height - 10))
        let pill = CGRect(x: x, y: y, width: sz.width + 10, height: sz.height + 4)
        Theme.you.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
        s.draw(at: CGPoint(x: pill.minX + 5, y: pill.minY + 2))
    }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private func stepAlong(from a: CGPoint, toward b: CGPoint, by dist: CGFloat) -> CGPoint {
        let len = max(1, hypot(b.x - a.x, b.y - a.y))
        let d = min(dist, len * 0.4)
        return CGPoint(x: a.x + (b.x - a.x) / len * d, y: a.y + (b.y - a.y) / len * d)
    }
}

private extension CGRect {
    /// The smallest one around some points.
    init(points: [CGPoint]) {
        let xs = points.map(\.x), ys = points.map(\.y)
        let x = xs.min() ?? 0, y = ys.min() ?? 0
        self.init(x: x, y: y, width: (xs.max() ?? 0) - x, height: (ys.max() ?? 0) - y)
    }
}
