import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// What can be taken hold of on the picture itself while it stands still: the
/// covers of the clip in the Clip panel, and the clip that is selected. Drag
/// to move, drag a corner to resize. A cover changes at the playhead and the
/// frames around it follow; a clip changes as a whole, or gets a keyframe
/// where it already has some.
@MainActor
final class PictureOverlay: NSView {
    weak var owner: MainWindowController?

    enum Part: Equatable {
        case cover(EntityID)
        case clip
    }

    /// The outline of one thing, as corners in this view: top left, top right, bottom right, bottom left.
    struct Outline {
        var part: Part
        var corners: [CGPoint]
        var name: String
    }

    /// Set while the picture is outlined: the clip, and whether it can be moved itself.
    private(set) var clip: Clip?
    private var movable = false
    private(set) var outlines: [Outline] = []
    /// Something else is in place of the picture, so there is nothing to outline.
    var covered = false { didSet { if covered != oldValue { update() } } }
    /// The cover last touched: Delete removes it.
    var picked: EntityID? { didSet { if picked != oldValue { needsDisplay = true } } }

    /// On-picture tool mode (implemented in full in the next commit).
    enum Mode: Equatable { case transform, crop, mask }
    var mode: Mode = .transform { didSet { if mode != oldValue { needsDisplay = true } } }
    var isCropping: Bool { mode == .crop }
    var isEditingMask: Bool { mode == .mask }
    func toggleCropMode() { mode = mode == .crop ? .transform : .crop }
    func toggleMaskMode() { mode = mode == .mask ? .transform : .mask }
    func exitSpecialMode() { mode = .transform }

    private struct Drag {
        var part: Part
        var corner: Int?
        var from: CGPoint
        var project: Project
        var clip: Clip
        /// The time the change belongs to.
        var time: Time
        var moved = false
        var command: (tool: String, args: [String: JSONValue])?
    }
    private var drag: Drag?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// Works out what to outline. Called when the project, the selection or
    /// the frame on screen changes.
    func update() {
        guard drag == nil else { return }
        show(owner?.project, at: owner?.timeline.playhead ?? .zero)
    }

    private func show(_ p: Project?, at t: Time) {
        let had = !outlines.isEmpty
        outlines = []
        clip = nil
        defer { if had || !outlines.isEmpty { needsDisplay = true } }
        guard !covered, let p, let owner, !owner.runtime.player.isPlaying, let id = owner.lastPanelTarget.first, let (ti, ci) = try? p.locate(clip: id) else { return }
        let c = p.tracks[ti].clips[ci]
        guard p.tracks[ti].kind != .audio, !p.tracks[ti].hidden, t >= c.start, t < c.end, let place = place(c, p, at: t) else { return }
        clip = c
        movable = owner.timeline.selection == [id] && !p.tracks[ti].locked
        if movable {
            let tr = c.animated(at: t).transform
            outlines.append(Outline(part: .clip, corners: corners(Box(x: (1 + tr.cropLeft - tr.cropRight) / 2, y: (1 + tr.cropTop - tr.cropBottom) / 2,
                                                                      width: 1 - tr.cropLeft - tr.cropRight, height: 1 - tr.cropTop - tr.cropBottom), place), name: ""))
        }
        let s = c.sourceTime(at: t)
        for v in p.covers(on: c) {
            if let b = v.box(at: s) { outlines.append(Outline(part: .cover(v.id), corners: corners(b, place), name: v.name)) }
        }
    }

    private func place(_ c: Clip, _ p: Project, at t: Time) -> PicturePlace? {
        guard let v = p.media.first(where: { $0.id == c.asset })?.info.video else { return nil }
        return PicturePlace(c.animated(at: t).transform, aspect: Double(v.width) / Double(max(1, v.height)), canvas: p.settings)
    }

    /// Where the canvas is in this view.
    private var canvasRect: CGRect { (superview as? PlayerView)?.pictureRect ?? bounds }

    private func corners(_ b: Box, _ place: PicturePlace) -> [CGPoint] {
        let r = canvasRect, up = (superview as? PlayerView)?.isFlipped == true ? r.minY : bounds.height - r.maxY
        return [(b.left, b.top), (b.right, b.top), (b.right, b.bottom), (b.left, b.bottom)].map { x, y in
            let c = place.onCanvas(x, y)
            return CGPoint(x: r.minX + c.x * r.width, y: up + c.y * r.height)
        }
    }

    /// A point of this view in fractions of the canvas.
    private func onCanvas(_ v: CGPoint) -> (x: Double, y: Double) {
        let r = canvasRect, up = bounds.height - r.maxY
        return ((v.x - r.minX) / max(1, r.width), (v.y - up) / max(1, r.height))
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        for o in outlines {
            let path = NSBezierPath()
            path.move(to: o.corners[0])
            for c in o.corners.dropFirst() { path.line(to: c) }
            path.close()
            let isPicked = o.part == .clip || o.part == picked.map(Part.cover)
            // Dark under light, so the line shows on any picture.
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
            guard !o.name.isEmpty, let top = o.corners.min(by: { $0.y < $1.y }) else { continue }
            let text = NSAttributedString(string: o.name, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white])
            let at = CGPoint(x: o.corners.map(\.x).min()!, y: max(0, top.y - 20)), size = text.size()
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(roundedRect: CGRect(x: at.x, y: at.y, width: size.width + 10, height: size.height + 4), xRadius: 4, yRadius: 4).fill()
            text.draw(at: CGPoint(x: at.x + 5, y: at.y + 2))
        }
    }

    // MARK: the mouse

    /// What is under a point: corners before insides, covers before the clip.
    func part(at v: CGPoint) -> (Part, corner: Int?)? {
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

    /// Black bars and a playing picture leave the mouse alone.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = convert(point, from: superview)
        return drag != nil || !covered && (part(at: v) != nil || clip(under: v) != nil) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        let v = convert(e.locationInWindow, from: nil)
        guard let owner, let p = owner.project else { return }
        guard let clip, let (part, corner) = part(at: v) else {
            picked = nil
            if let id = self.clip(under: v) { select(id) }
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
        func short(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        switch d.part {
        case .cover(let id):
            guard let box = p.covers.first(where: { $0.id == id })?.box(at: d.clip.sourceTime(at: d.time)) else { return }
            let from = place.onPicture(a.x, a.y), to = place.onPicture(b.x, b.y)
            var n = box
            if d.corner != nil {
                // From the middle, as the box sits around a head; Shift keeps its shape.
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
        case .clip:
            var tr = d.clip.animated(at: d.time).transform
            // The shot that fills the picture is not pushed aside by a slip of the hand.
            if d.corner == nil, tr.scale == 1, tr.x == 0.5, tr.y == 0.5, let (ti, _) = try? p.locate(clip: d.clip.id), p.tracks[ti].kind == .main { return }
            var set: [(KeyframeProperty, Double)]
            if d.corner != nil {
                let s = d.project.settings, w = Double(s.width), h = Double(s.height)
                func far(_ q: (x: Double, y: Double)) -> Double { hypot((q.x - tr.x) * w, (q.y - tr.y) * h) }
                set = [(.scale, min(50, max(0.02, tr.scale * far(b) / max(1, far(a)))))]
            } else {
                var x = tr.x + b.x - a.x, y = tr.y + b.y - a.y
                // Rests on the middle of the picture; Command lets go of it.
                if !e.modifierFlags.contains(.command) {
                    if abs(x - 0.5) * canvasRect.width < 6 { x = 0.5 }
                    if abs(y - 0.5) * canvasRect.height < 6 { y = 0.5 }
                }
                set = [(.x, x), (.y, y)]
            }
            set = set.map { ($0.0, short($0.1)) }
            for (k, value) in set { switch k { case .x: tr.x = value; case .y: tr.y = value; default: tr.scale = value } }
            guard let (ti, ci) = try? p.locate(clip: d.clip.id) else { return }
            let id: JSONValue = .string(d.clip.id.raw)
            // One step, whatever it is made of.
            var commands: [JSONValue] = []
            var fixed: [String: JSONValue] = [:]
            for (k, value) in set {
                guard let ks = d.clip.keyframes[k.rawValue] else { fixed[k.rawValue] = .number(value); continue }
                let list = Self.setting(value, at: d.clip.sourceTime(at: d.time), in: ks)
                p.tracks[ti].clips[ci].keyframes[k.rawValue] = list
                commands.append(.object(["name": .string("clip.setKeyframes"), "args": .object([
                    "clip": id, "property": .string(k.rawValue), "timeBase": .string("source"), "keyframes": .array(list.map(\.json))])]))
            }
            if !fixed.isEmpty {
                p.tracks[ti].clips[ci].transform = tr
                fixed["ids"] = .array([id])
                commands.append(.object(["name": .string("clip.setTransform"), "args": .object(fixed)]))
            }
            d.command = ("batch.apply", ["commands": .array(commands)])
        }
        owner.preview(p)
        show(p, at: d.time)
        drag = d
    }

    static func setting(_ v: Double, at t: Time, in ks: [Keyframe]) -> [Keyframe] {
        let near = ks.first { abs(($0.time - t).seconds) < 0.5 / 60 }
        return (ks.filter { $0 != near } + [Keyframe(time: near?.time ?? t, value: v, easing: near?.easing ?? .ease)]).sorted { $0.time < $1.time }
    }

    override func mouseUp(with e: NSEvent) {
        guard let d = drag else { return }
        guard d.moved, let (tool, args) = d.command, let owner else {
            drag = nil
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

    /// The clip a click on the picture means: the smallest one under it, and
    /// of two as large, the one on top.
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
        for o in outlines where o.part != .clip {
            let xs = o.corners.map(\.x), ys = o.corners.map(\.y)
            addCursorRect(CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).intersection(bounds), cursor: .openHand)
        }
    }
}

private extension Keyframe {
    var json: JSONValue { .object(["time": .number(time.seconds), "value": .number(value), "easing": .string(easing.rawValue)]) }
}
