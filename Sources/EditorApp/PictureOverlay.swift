import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// Direct on-picture manipulation while paused:
/// - `.transform`: move, scale corners, rotate via top handle, and drag face covers.
/// - `.crop`: dimmed outside scrim, bold white edge bars and L-corner brackets.
/// - `.mask`: mask outline (rect/ellipse), corner-radius dot, and dashed feather ring.
/// Every drag previews live and commits as one undoable command on mouseUp.
@MainActor
final class PictureOverlay: NSView {
    weak var owner: MainWindowController?
    /// Notified when mode changes (e.g. Esc exits crop/mask) so inspector buttons stay in sync.
    var onModeChange: (() -> Void)?

    enum Mode: Equatable { case transform, crop, mask }
    var mode: Mode = .transform {
        didSet {
            guard mode != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            onModeChange?()
        }
    }
    var isCropping: Bool { mode == .crop }
    var isEditingMask: Bool { mode == .mask }

    func toggleCropMode() {
        guard clip != nil else { mode = .transform; return }
        mode = mode == .crop ? .transform : .crop
        window?.makeFirstResponder(self)
    }

    func toggleMaskMode() {
        guard clip?.mask != nil else { mode = .transform; return }
        mode = mode == .mask ? .transform : .mask
        window?.makeFirstResponder(self)
    }

    func exitSpecialMode() {
        if mode != .transform { mode = .transform }
    }

    enum Part: Equatable {
        case cover(EntityID)
        case clip
        case rotateHandle
        case cropEdge(Int)     // 0: top, 1: right, 2: bottom, 3: left
        case cropCorner(Int)   // 0: TL, 1: TR, 2: BR, 3: BL
        case maskBody
        case maskCorner(Int)   // 0: TL, 1: TR, 2: BR, 3: BL
        case maskRadius
        case maskFeather
    }

    /// The outline of one thing, as corners in this view: top left, top right, bottom right, bottom left.
    struct Outline {
        var part: Part
        var corners: [CGPoint]
        var name: String
    }

    private(set) var clip: Clip?
    private var movable = false
    private(set) var outlines: [Outline] = []
    /// Full uncropped clip corners in view coords (used in `.crop` mode).
    private var uncroppedCorners: [CGPoint] = []
    /// Where the rotation handle sits in view coords (available in `.transform` mode).
    private(set) var rotateHandlePoint: CGPoint?
    private var rotateAnchorPoint: CGPoint?
    /// Active drag readout badge text (e.g. `"15°"`, `"Left 12%"`, `"Feather 8%"`).
    private var badgeText: String?
    private var badgePoint: CGPoint?

    /// Something else is in place of the picture, so there is nothing to outline.
    var covered = false { didSet { if covered != oldValue { update() } } }
    /// The cover last touched: Delete removes it.
    var picked: EntityID? { didSet { if picked != oldValue { needsDisplay = true } } }

    private struct Drag {
        var part: Part
        var corner: Int?
        var from: CGPoint
        var project: Project
        var clip: Clip
        var time: Time
        var moved = false
        var command: (tool: String, args: [String: JSONValue])?
    }
    private var drag: Drag?
    private var lastClipID: EntityID?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Works out what to outline. Called when the project, the selection or the frame on screen changes.
    func update() {
        guard drag == nil else { return }
        show(owner?.project, at: owner?.timeline.playhead ?? .zero)
    }

    private func show(_ p: Project?, at t: Time) {
        let had = !outlines.isEmpty || rotateHandlePoint != nil
        outlines = []
        uncroppedCorners = []
        rotateHandlePoint = nil
        rotateAnchorPoint = nil
        clip = nil
        defer { if had || !outlines.isEmpty || rotateHandlePoint != nil { needsDisplay = true } }

        guard !covered, let p, let owner, !owner.runtime.player.isPlaying, let id = owner.lastPanelTarget.first, let (ti, ci) = try? p.locate(clip: id) else {
            if mode != .transform { mode = .transform }
            lastClipID = nil
            return
        }
        let c = p.tracks[ti].clips[ci]
        if lastClipID != c.id {
            lastClipID = c.id
            if mode != .transform { mode = .transform }
        }
        if mode == .mask && c.mask == nil { mode = .transform }

        guard p.tracks[ti].kind != .audio, !p.tracks[ti].hidden, t >= c.start, t < c.end, let place = place(c, p, at: t) else { return }
        clip = c
        movable = owner.timeline.selection == [id] && !p.tracks[ti].locked
        if movable {
            let tr = c.animated(at: t).transform
            let cropBox = Box(x: (1 + tr.cropLeft - tr.cropRight) / 2, y: (1 + tr.cropTop - tr.cropBottom) / 2,
                              width: 1 - tr.cropLeft - tr.cropRight, height: 1 - tr.cropTop - tr.cropBottom)
            let cs = corners(cropBox, place)
            outlines.append(Outline(part: .clip, corners: cs, name: ""))
            uncroppedCorners = corners(Box(x: 0.5, y: 0.5, width: 1, height: 1), place)
            computeRotateHandle(cs)
        }
        if mode == .transform {
            let s = c.sourceTime(at: t)
            for v in p.covers(on: c) {
                if let b = v.box(at: s) { outlines.append(Outline(part: .cover(v.id), corners: corners(b, place), name: v.name)) }
            }
        }
    }

    private func computeRotateHandle(_ cs: [CGPoint]) {
        guard cs.count == 4 else { return }
        let topMid = CGPoint(x: (cs[0].x + cs[1].x) / 2, y: (cs[0].y + cs[1].y) / 2)
        let ex = cs[1].x - cs[0].x, ey = cs[1].y - cs[0].y
        let len = max(1, hypot(ex, ey))
        // Outward up-normal in flipped coords (Y down): (ey, -ex) / len
        let nx = ey / len, ny = -ex / len
        let outside = CGPoint(x: topMid.x + nx * 22, y: topMid.y + ny * 22)
        let safe = bounds.insetBy(dx: 10, dy: 10)
        rotateAnchorPoint = topMid
        if safe.contains(outside) {
            rotateHandlePoint = outside
        } else {
            // Clip fills height to the top edge: place handle 18 pt inward so it is always reachable.
            rotateHandlePoint = CGPoint(x: topMid.x - nx * 18, y: topMid.y - ny * 18)
        }
    }

    private func place(_ c: Clip, _ p: Project, at t: Time) -> PicturePlace? {
        guard let v = p.media.first(where: { $0.id == c.asset })?.info.video else { return nil }
        return PicturePlace(c.animated(at: t).transform, aspect: Double(v.width) / Double(max(1, v.height)), canvas: p.settings)
    }

    private var canvasRect: CGRect { (superview as? PlayerView)?.pictureRect ?? bounds }

    private var canvasTopY: CGFloat {
        let r = canvasRect
        return (superview as? PlayerView)?.isFlipped == true ? r.minY : bounds.height - r.maxY
    }

    private func viewPoint(canvasX x: Double, canvasY y: Double) -> CGPoint {
        let r = canvasRect
        return CGPoint(x: r.minX + x * r.width, y: canvasTopY + y * r.height)
    }

    private func corners(_ b: Box, _ place: PicturePlace) -> [CGPoint] {
        [(b.left, b.top), (b.right, b.top), (b.right, b.bottom), (b.left, b.bottom)].map { x, y in
            let c = place.onCanvas(x, y)
            return viewPoint(canvasX: c.x, canvasY: c.y)
        }
    }

    private func onCanvas(_ v: CGPoint) -> (x: Double, y: Double) {
        let r = canvasRect
        return ((v.x - r.minX) / max(1, r.width), (v.y - canvasTopY) / max(1, r.height))
    }

    // MARK: mask geometry helpers

    private func maskGeometry(_ m: Mask) -> (rect: CGRect, featherRect: CGRect, corners: [CGPoint], radiusHandle: CGPoint, featherHandle: CGPoint) {
        let r = canvasRect
        let cx = r.minX + m.x * r.width
        let cy = canvasTopY + m.y * r.height
        let mw = max(12, m.width * r.width)
        let mh = max(12, m.height * r.height)
        let rect = CGRect(x: cx - mw / 2, y: cy - mh / 2, width: mw, height: mh)
        let featherPx = CGFloat(m.feather) * r.width
        let featherRect = rect.insetBy(dx: -featherPx, dy: -featherPx)
        let cs = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY),
        ]
        let rPx = CGFloat(m.radius) * min(mw, mh)
        let radiusHandle = CGPoint(x: rect.minX + max(10, rPx), y: rect.minY + max(10, rPx))
        let featherHandle = CGPoint(x: featherRect.midX, y: max(12, featherRect.minY))
        return (rect, featherRect, cs, radiusHandle, featherHandle)
    }

    // MARK: drawing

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
        if let text = badgeText, let pt = badgePoint {
            drawBadge(text, near: pt)
        }
    }

    private func drawTransformMode() {
        for o in outlines {
            let path = NSBezierPath()
            path.move(to: o.corners[0])
            for c in o.corners.dropFirst() { path.line(to: c) }
            path.close()
            let isPicked = o.part == .clip || o.part == picked.map(Part.cover)
            NSColor.black.withAlphaComponent(0.6).setStroke()
            path.lineWidth = 3
            path.stroke()
            (o.part == .clip || isPicked ? Theme.you : NSColor.white.withAlphaComponent(0.85)).setStroke()
            path.lineWidth = isPicked ? 1.5 : 1
            path.stroke()
            for c in o.corners {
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

        // 55% black scrim outside the crop quad
        let scrim = NSBezierPath(rect: r)
        let inner = NSBezierPath()
        inner.move(to: cs[0])
        for p in cs.dropFirst() { inner.line(to: p) }
        inner.close()
        scrim.append(inner)
        scrim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill()
        scrim.fill()

        // Faint dashed outline of full uncropped frame
        if uncroppedCorners.count == 4 {
            let full = NSBezierPath()
            full.move(to: uncroppedCorners[0])
            for p in uncroppedCorners.dropFirst() { full.line(to: p) }
            full.close()
            full.setLineDash([4, 4], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.32).setStroke()
            full.lineWidth = 1
            full.stroke()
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

        drawModeBanner("Cropping · Drag edges or corners · Esc to finish", in: r)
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
            let rad = CGFloat(m.radius) * min(g.rect.width, g.rect.height)
            shape = NSBezierPath(roundedRect: g.rect, xRadius: rad, yRadius: rad)
        }

        // Outer dashed feather contour
        let featherPath: NSBezierPath
        if m.shape == .ellipse {
            featherPath = NSBezierPath(ovalIn: g.featherRect)
        } else {
            let rad = CGFloat(m.radius) * min(g.rect.width, g.rect.height) + CGFloat(m.feather) * r.width
            featherPath = NSBezierPath(roundedRect: g.featherRect, xRadius: rad, yRadius: rad)
        }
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
            Theme.agent.setFill()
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

        drawModeBanner("Mask · Drag shape, corners or feather · Esc to finish", in: r)
    }

    private func drawModeBanner(_ text: String, in rect: CGRect) {
        let s = NSAttributedString(string: text, attributes: [.font: Theme.font(11, .medium), .foregroundColor: Theme.text])
        let sz = s.size()
        let pill = CGRect(x: rect.midX - (sz.width + 18) / 2, y: max(8, rect.minY + 10), width: sz.width + 18, height: sz.height + 8)
        Theme.pane.withAlphaComponent(0.88).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
        Theme.line.setStroke()
        NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).stroke()
        s.draw(at: CGPoint(x: pill.minX + 9, y: pill.minY + 4))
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

    // MARK: hit testing

    /// What is under a point in the active mode.
    func part(at v: CGPoint) -> (Part, corner: Int?)? {
        switch mode {
        case .crop:
            guard let o = outlines.first(where: { $0.part == .clip }), o.corners.count == 4 else { return nil }
            let cs = o.corners
            for (i, c) in cs.enumerated() where hypot(c.x - v.x, c.y - v.y) <= 13 {
                return (.cropCorner(i), i)
            }
            let edges: [(CGPoint, CGPoint)] = [(cs[0], cs[1]), (cs[1], cs[2]), (cs[2], cs[3]), (cs[3], cs[0])]
            for (i, (a, b)) in edges.enumerated() {
                if distanceToSegment(v, a, b) <= 12 { return (.cropEdge(i), nil) }
            }
            return nil

        case .mask:
            guard let m = clip?.mask else { return nil }
            let g = maskGeometry(m)
            if hypot(g.featherHandle.x - v.x, g.featherHandle.y - v.y) <= 11 { return (.maskFeather, nil) }
            if m.shape == .rectangle, hypot(g.radiusHandle.x - v.x, g.radiusHandle.y - v.y) <= 10 { return (.maskRadius, nil) }
            for (i, c) in g.corners.enumerated() where hypot(c.x - v.x, c.y - v.y) <= 11 {
                return (.maskCorner(i), i)
            }
            if g.rect.insetBy(dx: -6, dy: -6).contains(v) { return (.maskBody, nil) }
            return nil

        case .transform:
            if let rh = rotateHandlePoint, hypot(rh.x - v.x, rh.y - v.y) <= 11 {
                return (.rotateHandle, nil)
            }
            for o in outlines.reversed() {
                if let k = o.corners.firstIndex(where: { hypot($0.x - v.x, $0.y - v.y) <= 9 }) { return (o.part, k) }
            }
            for o in outlines.reversed() {
                let path = CGMutablePath()
                path.addLines(between: o.corners)
                path.closeSubpath()
                if path.contains(v) { return (o.part, nil) }
            }
            return nil
        }
    }

    private func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0.001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !covered else { return nil }
        let v = convert(point, from: superview)
        if mode != .transform { return bounds.contains(v) ? self : nil }
        return drag != nil || part(at: v) != nil || clip(under: v) != nil ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: mouse & keyboard

    override func keyDown(with e: NSEvent) {
        if mode != .transform && (e.keyCode == 53 || e.keyCode == 36) { // Esc or Return
            mode = .transform
            return
        }
        super.keyDown(with: e)
    }

    override func mouseDown(with e: NSEvent) {
        let v = convert(e.locationInWindow, from: nil)
        guard let owner, let p = owner.project else { return }
        guard let clip, let (part, corner) = part(at: v) else {
            picked = nil
            if mode == .transform, let id = self.clip(under: v) { select(id) }
            return
        }
        if case .cover(let id) = part { picked = id } else { picked = nil }
        window?.makeFirstResponder(self)
        drag = Drag(part: part, corner: corner, from: v, project: p, clip: clip, time: owner.timeline.playhead)
    }

    override func mouseDragged(with e: NSEvent) {
        guard var d = drag, let owner, let place = place(d.clip, d.project, at: d.time) else { return }
        let v = convert(e.locationInWindow, from: nil)
        guard d.moved || hypot(v.x - d.from.x, v.y - d.from.y) > 2 else { return }
        d.moved = true
        let a = onCanvas(d.from), b = onCanvas(v)
        var p = d.project
        func short(_ val: Double) -> Double { (val * 10_000).rounded() / 10_000 }

        switch d.part {
        case .cover(let id):
            guard let box = p.covers.first(where: { $0.id == id })?.box(at: d.clip.sourceTime(at: d.time)) else { return }
            let from = place.onPicture(a.x, a.y), to = place.onPicture(b.x, b.y)
            var n = box
            if d.corner != nil {
                let kx = abs(to.x - box.x) * 2, ky = abs(to.y - box.y) * 2
                (n.width, n.height) = (max(0.01, kx), max(0.01, ky))
                if e.modifierFlags.contains(.shift) {
                    let k = max(n.width / box.width, n.height / box.height)
                    (n.width, n.height) = (box.width * k, box.height * k)
                }
            } else {
                (n.x, n.y) = (box.x + to.x - from.x, box.y + to.y - from.y)
            }
            var args: [String: JSONValue] = ["id": .string(id.raw), "time": .number(d.time.seconds), "clip": .string(d.clip.id.raw)]
            var pin = PinCover(id: id, time: d.time, clip: d.clip.id)
            if d.corner != nil {
                (pin.width, pin.height) = (short(n.width), short(n.height))
                (args["width"], args["height"]) = (.number(pin.width!), .number(pin.height!))
            } else {
                (pin.x, pin.y) = (short(n.x), short(n.y))
                (args["x"], args["y"]) = (.number(pin.x!), .number(pin.y!))
            }
            guard (try? pin.prepare(in: p)) != nil, (try? pin.apply(to: &p)) != nil else { return }
            d.command = ("cover.pin", args)

        case .rotateHandle:
            var tr = d.clip.animated(at: d.time).transform
            let center = viewPoint(canvasX: tr.x, canvasY: tr.y)
            let a0 = atan2(Double(d.from.y - center.y), Double(d.from.x - center.x)) * 180 / .pi
            let a1 = atan2(Double(v.y - center.y), Double(v.x - center.x)) * 180 / .pi
            var delta = a1 - a0
            if delta > 180 { delta -= 360 }
            if delta < -180 { delta += 360 }
            if e.modifierFlags.contains(.option) { delta *= 0.1 }
            var rot = tr.rotation + delta
            while rot > 180 { rot -= 360 }
            while rot < -180 { rot += 360 }
            if e.modifierFlags.contains(.shift) {
                rot = (rot / 15).rounded() * 15
            } else if !e.modifierFlags.contains(.command), !e.modifierFlags.contains(.option) {
                if let snap = [0.0, 90.0, -90.0, 180.0, -180.0].first(where: { abs($0 - rot) < 3 }) { rot = snap }
            }
            rot = (rot * 10).rounded() / 10
            tr.rotation = rot
            badgeText = "\(ControlDraw.format(rot, decimals: 1))°"
            badgePoint = v
            d.command = applyTransformDelta([(.rotation, rot)], on: &p, clip: d.clip, time: d.time, transform: tr)

        case .clip:
            var tr = d.clip.animated(at: d.time).transform
            if d.corner == nil, tr.scale == 1, tr.x == 0.5, tr.y == 0.5, let (ti, _) = try? p.locate(clip: d.clip.id), p.tracks[ti].kind == .main { return }
            var set: [(KeyframeProperty, Double)]
            if d.corner != nil {
                let s = d.project.settings, w = Double(s.width), h = Double(s.height)
                func far(_ q: (x: Double, y: Double)) -> Double { hypot((q.x - tr.x) * w, (q.y - tr.y) * h) }
                set = [(.scale, min(50, max(0.02, tr.scale * far(b) / max(1, far(a)))))]
            } else {
                var x = tr.x + b.x - a.x, y = tr.y + b.y - a.y
                if !e.modifierFlags.contains(.command) {
                    if abs(x - 0.5) * canvasRect.width < 6 { x = 0.5 }
                    if abs(y - 0.5) * canvasRect.height < 6 { y = 0.5 }
                }
                set = [(.x, x), (.y, y)]
            }
            set = set.map { ($0.0, short($0.1)) }
            for (k, value) in set { switch k { case .x: tr.x = value; case .y: tr.y = value; default: tr.scale = value } }
            d.command = applyTransformDelta(set, on: &p, clip: d.clip, time: d.time, transform: tr)

        case .cropEdge(let edge):
            var tr = d.clip.transform
            let from = place.onPicture(a.x, a.y), to = place.onPicture(b.x, b.y)
            let dx = to.x - from.x, dy = to.y - from.y
            let sym = e.modifierFlags.contains(.option)
            switch edge {
            case 0: // top
                tr.cropTop = clampCrop(tr.cropTop + dy, opposite: sym ? tr.cropBottom + dy : tr.cropBottom)
                if sym { tr.cropBottom = clampCrop(tr.cropBottom + dy, opposite: tr.cropTop) }
                badgeText = "Top \(Int((tr.cropTop * 100).rounded()))%"
            case 1: // right
                tr.cropRight = clampCrop(tr.cropRight - dx, opposite: sym ? tr.cropLeft - dx : tr.cropLeft)
                if sym { tr.cropLeft = clampCrop(tr.cropLeft - dx, opposite: tr.cropRight) }
                badgeText = "Right \(Int((tr.cropRight * 100).rounded()))%"
            case 2: // bottom
                tr.cropBottom = clampCrop(tr.cropBottom - dy, opposite: sym ? tr.cropTop - dy : tr.cropTop)
                if sym { tr.cropTop = clampCrop(tr.cropTop - dy, opposite: tr.cropBottom) }
                badgeText = "Bottom \(Int((tr.cropBottom * 100).rounded()))%"
            default: // left
                tr.cropLeft = clampCrop(tr.cropLeft + dx, opposite: sym ? tr.cropRight + dx : tr.cropRight)
                if sym { tr.cropRight = clampCrop(tr.cropRight + dx, opposite: tr.cropLeft) }
                badgeText = "Left \(Int((tr.cropLeft * 100).rounded()))%"
            }
            badgePoint = v
            d.command = applyCrop(tr, on: &p, clip: d.clip)

        case .cropCorner(let corner):
            var tr = d.clip.transform
            let from = place.onPicture(a.x, a.y), to = place.onPicture(b.x, b.y)
            let dx = to.x - from.x, dy = to.y - from.y
            let sym = e.modifierFlags.contains(.option)
            if corner == 0 || corner == 3 {
                tr.cropLeft = clampCrop(tr.cropLeft + dx, opposite: tr.cropRight)
                if sym { tr.cropRight = clampCrop(tr.cropRight + dx, opposite: tr.cropLeft) }
            } else {
                tr.cropRight = clampCrop(tr.cropRight - dx, opposite: tr.cropLeft)
                if sym { tr.cropLeft = clampCrop(tr.cropLeft - dx, opposite: tr.cropRight) }
            }
            if corner == 0 || corner == 1 {
                tr.cropTop = clampCrop(tr.cropTop + dy, opposite: tr.cropBottom)
                if sym { tr.cropBottom = clampCrop(tr.cropBottom + dy, opposite: tr.cropTop) }
            } else {
                tr.cropBottom = clampCrop(tr.cropBottom - dy, opposite: tr.cropTop)
                if sym { tr.cropTop = clampCrop(tr.cropTop - dy, opposite: tr.cropBottom) }
            }
            let wPct = Int(((1 - tr.cropLeft - tr.cropRight) * 100).rounded())
            let hPct = Int(((1 - tr.cropTop - tr.cropBottom) * 100).rounded())
            badgeText = "\(wPct)% × \(hPct)%"
            badgePoint = v
            d.command = applyCrop(tr, on: &p, clip: d.clip)

        case .maskBody:
            guard var m = d.clip.mask else { return }
            var x = min(1, max(0, m.x + b.x - a.x))
            var y = min(1, max(0, m.y + b.y - a.y))
            if !e.modifierFlags.contains(.command) {
                if abs(x - 0.5) * canvasRect.width < 6 { x = 0.5 }
                if abs(y - 0.5) * canvasRect.height < 6 { y = 0.5 }
            }
            m.x = short(x); m.y = short(y)
            badgeText = "X \(Int((m.x * 100).rounded()))% · Y \(Int((m.y * 100).rounded()))%"
            badgePoint = v
            d.command = applyMask(m, keys: ["x": m.x, "y": m.y], on: &p, clip: d.clip)

        case .maskCorner:
            guard var m = d.clip.mask else { return }
            var nw = min(1.5, max(0.02, abs(b.x - m.x) * 2))
            var nh = min(1.5, max(0.02, abs(b.y - m.y) * 2))
            if e.modifierFlags.contains(.shift) {
                let k = max(nw / max(0.01, m.width), nh / max(0.01, m.height))
                nw = min(1.5, max(0.02, m.width * k))
                nh = min(1.5, max(0.02, m.height * k))
            }
            m.width = short(nw); m.height = short(nh)
            badgeText = "W \(Int((m.width * 100).rounded()))% · H \(Int((m.height * 100).rounded()))%"
            badgePoint = v
            d.command = applyMask(m, keys: ["width": m.width, "height": m.height], on: &p, clip: d.clip)

        case .maskRadius:
            guard var m = d.clip.mask else { return }
            let g = maskGeometry(m)
            let dist = max(0, min(v.x - g.rect.minX, v.y - g.rect.minY))
            let rad = min(0.5, max(0, Double(dist / max(1, min(g.rect.width, g.rect.height)))))
            m.radius = short(rad)
            badgeText = "Corners \(Int((m.radius * 100).rounded()))%"
            badgePoint = v
            d.command = applyMask(m, keys: ["radius": m.radius], on: &p, clip: d.clip)

        case .maskFeather:
            guard var m = d.clip.mask else { return }
            let g = maskGeometry(m)
            let dist = max(0, g.rect.minY - v.y)
            let f = min(0.3, max(0, Double(dist / max(1, canvasRect.width))))
            m.feather = short(f)
            badgeText = "Feather \(Int((m.feather * 100).rounded()))%"
            badgePoint = v
            d.command = applyMask(m, keys: ["feather": m.feather], on: &p, clip: d.clip)
        }

        owner.preview(p)
        show(p, at: d.time)
        drag = d
    }

    private func clampCrop(_ val: Double, opposite: Double) -> Double {
        let rounded = (val * 1000).rounded() / 1000
        return min(0.9, min(0.95 - opposite, max(0, rounded)))
    }

    private func applyCrop(_ tr: Transform, on p: inout Project, clip: Clip) -> (tool: String, args: [String: JSONValue])? {
        guard let (ti, ci) = try? p.locate(clip: clip.id) else { return nil }
        p.tracks[ti].clips[ci].transform = tr
        return ("clip.setTransform", [
            "ids": .array([.string(clip.id.raw)]),
            "cropLeft": .number(tr.cropLeft), "cropRight": .number(tr.cropRight),
            "cropTop": .number(tr.cropTop), "cropBottom": .number(tr.cropBottom),
        ])
    }

    private func applyMask(_ m: Mask, keys: [String: Double], on p: inout Project, clip: Clip) -> (tool: String, args: [String: JSONValue])? {
        guard let (ti, ci) = try? p.locate(clip: clip.id) else { return nil }
        p.tracks[ti].clips[ci].mask = m
        var args: [String: JSONValue] = ["ids": .array([.string(clip.id.raw)])]
        for (k, v) in keys { args[k] = .number(v) }
        return ("clip.setMask", args)
    }

    private func applyTransformDelta(_ set: [(KeyframeProperty, Double)], on p: inout Project, clip: Clip, time: Time, transform: Transform) -> (tool: String, args: [String: JSONValue])? {
        guard let (ti, ci) = try? p.locate(clip: clip.id) else { return nil }
        let id: JSONValue = .string(clip.id.raw)
        var commands: [JSONValue] = []
        var fixed: [String: JSONValue] = [:]
        for (k, value) in set {
            guard let ks = clip.keyframes[k.rawValue] else { fixed[k.rawValue] = .number(value); continue }
            let list = Self.setting(value, at: clip.sourceTime(at: time), in: ks)
            p.tracks[ti].clips[ci].keyframes[k.rawValue] = list
            commands.append(.object(["name": .string("clip.setKeyframes"), "args": .object([
                "clip": id, "property": .string(k.rawValue), "timeBase": .string("source"), "keyframes": .array(list.map(\.json))])]))
        }
        if !fixed.isEmpty {
            p.tracks[ti].clips[ci].transform = transform
            fixed["ids"] = .array([id])
            commands.append(.object(["name": .string("clip.setTransform"), "args": .object(fixed)]))
        }
        return ("batch.apply", ["commands": .array(commands)])
    }

    static func setting(_ v: Double, at t: Time, in ks: [Keyframe]) -> [Keyframe] {
        let near = ks.first { abs(($0.time - t).seconds) < 0.5 / 60 }
        return (ks.filter { $0 != near } + [Keyframe(time: near?.time ?? t, value: v, easing: near?.easing ?? .ease)]).sorted { $0.time < $1.time }
    }

    override func mouseUp(with e: NSEvent) {
        badgeText = nil
        badgePoint = nil
        guard let d = drag else { return }
        guard d.moved, let (tool, args) = d.command, let owner else {
            drag = nil
            needsDisplay = true
            if d.part == .clip, d.corner == nil, let id = clip(under: d.from), id != d.clip.id { select(id) }
            return
        }
        Task {
            await owner.runTool(tool, .object(args))
            if let s = await owner.runtime.editor.session { await owner.load(s) }
            drag = nil
            owner.endPreview()
            update()
        }
    }

    private func select(_ id: EntityID) {
        owner?.timeline.select([id])
    }

    /// Delete, with a cover taken hold of last.
    func removePicked() -> Bool {
        guard let id = picked, outlines.contains(where: { $0.part == .cover(id) }) else { return false }
        picked = nil
        Task { await owner?.runTool("cover.remove", .object(["ids": .array([.string(id.raw)])])) }
        return true
    }

    func clip(under v: CGPoint) -> EntityID? {
        guard let owner, let p = owner.project, !owner.runtime.player.isPlaying else { return nil }
        let t = owner.timeline.playhead, at = onCanvas(v)
        var best: (id: EntityID, area: Double)?
        for track in p.tracks.reversed() where track.kind != .audio && !track.hidden {
            guard let i = track.clipIndex(containing: t), case let c = track.clips[i], let place = place(c, p, at: t) else { continue }
            let q = place.onPicture(at.x, at.y), area = place.size.width * place.size.height
            if place.isOnCanvas(q.x, q.y), area < (best?.area ?? .infinity) * 0.98 { best = (c.id, area) }
        }
        return best?.id
    }

    override func resetCursorRects() {
        if mode == .crop {
            addCursorRect(bounds, cursor: .crosshair)
            return
        }
        if mode == .mask {
            addCursorRect(bounds, cursor: .openHand)
            return
        }
        for o in outlines where o.part != .clip {
            let xs = o.corners.map(\.x), ys = o.corners.map(\.y)
            let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).intersection(bounds)
            if !r.isNull && !r.isEmpty { addCursorRect(r, cursor: .openHand) }
        }
        if let rh = rotateHandlePoint {
            let r = CGRect(x: rh.x - 10, y: rh.y - 10, width: 20, height: 20).intersection(bounds)
            if !r.isNull && !r.isEmpty { addCursorRect(r, cursor: .pointingHand) }
        }
    }
}

private extension Keyframe {
    var json: JSONValue { .object(["time": .number(time.seconds), "value": .number(value), "easing": .string(easing.rawValue)]) }
}
