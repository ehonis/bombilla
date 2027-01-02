import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The handles on the picture while paused. Normally: move, scale and turn the
/// clip, and move its face covers. In crop mode the clip stands still and whole
/// (`CropStage`) and the crop is a box over it; in mask mode the mask has
/// handles. A drag shows on the picture as it goes and is one command when it
/// is let go.
@MainActor
final class PictureOverlay: NSView, TakesKeys {
    weak var owner: MainWindowController?
    /// Called when the mode changes, or whether one could be entered.
    var onModeChange: (() -> Void)?

    enum Mode: Equatable { case transform, crop, mask }
    /// A mode the clip cannot be in is not entered.
    var mode: Mode = .transform {
        didSet {
            if mode != .transform, problem(mode) != nil { mode = .transform }
            guard mode != oldValue else { return }
            let held = drag.map { !$0.isSet } ?? false
            dropDrag()
            // Where the picture is bare, the handles show for as long as the mode is on.
            owner?.stage.handles = mode != .transform
            modeClip = mode == .transform ? nil : owner?.timeline.selection.first
            if oldValue == .crop {
                stage = nil
                stagedFor = nil
            }
            if oldValue == .crop || held { InspectorEdits.cancelPreview(in: owner) }
            needsDisplay = true
            update()
            window?.invalidateCursorRects(for: self)
            onModeChange?()
        }
    }
    /// The clip crop or mask mode is about: another one leaves the mode.
    private var modeClip: EntityID?
    var isCropping: Bool { mode == .crop }
    var isEditingMask: Bool { mode == .mask }

    /// Why a mode cannot be entered now, or nil when it can.
    func problem(_ m: Mode, of shown: EntityID? = nil) -> String? {
        guard m != .transform else { return nil }
        guard let owner, let p = owner.project else { return "Open a project first" }
        guard let id = owner.timeline.selection.first ?? shown, let (ti, ci) = try? p.locate(clip: id) else { return "Select the clip first" }
        guard owner.timeline.selection.count <= 1 else { return "Works on one clip at a time" }
        let track = p.tracks[ti], c = track.clips[ci], t = owner.timeline.playhead
        if track.locked { return "Its track is locked" }
        if track.hidden { return "Its track is hidden" }
        if track.kind == .audio { return "It has no picture" }
        if t < c.start || t >= c.end { return "Move the playhead onto the clip" }
        if m == .mask, c.mask == nil { return "It has no mask" }
        return nil
    }

    func toggleCropMode() { toggle(.crop) }
    func toggleMaskMode() { toggle(.mask) }

    private func toggle(_ m: Mode) {
        guard mode != m else { mode = .transform; return }
        if owner?.runtime.player.isPlaying == true { owner?.runtime.player.pause() }
        mode = m
        if mode == m { window?.makeFirstResponder(self) }
    }

    func exitSpecialMode() { mode = .transform }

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

        func diagonal(_ i: Int) -> NSCursor.FrameResizePosition {
            let a = corners[i], b = corners[(i + 2) % 4]
            return (a.x - b.x) * (a.y - b.y) > 0 ? .topLeft : .topRight
        }
    }

    private(set) var clip: Clip?
    private var movable = false
    private(set) var outlines: [Outline] = []
    /// What crop mode shows.
    private(set) var stage: CropStage?
    /// The moment and size `stage` was last drawn for.
    private var stagedFor: (project: Project, time: Time, size: CGSize)?
    /// The whole picture's corners in this view, in crop mode.
    private(set) var wholeCorners: [CGPoint] = []
    /// Where the rotate handle is, and the middle of the edge it belongs to.
    private(set) var rotateHandlePoint: CGPoint?
    private(set) var rotateAnchorPoint: CGPoint?
    /// The value being dragged, written beside the pointer.
    private(set) var badge: (text: String, at: CGPoint)?
    private var couldEnter: [Bool] = []

    /// Something else is in place of the picture, so there is nothing to outline.
    var covered = false { didSet { if covered != oldValue { update() } } }
    /// The cover last touched: Delete removes it.
    var picked: EntityID? { didSet { if picked != oldValue { needsDisplay = true } } }

    struct Drag {
        var part: Part
        var corner: Int?
        var from: CGPoint
        /// The clip as it was when the drag began, and where its picture was.
        var clip: Clip
        var place: PicturePlace
        var time: Time
        var keys: KeyframeNavigation
        var easing: Keyframe.Easing
        var id = UUID()
        var moved = false
        /// Let go, and on its way to the project.
        var isSet = false
        /// How far the clip was turned, and the pointer's last angle.
        var turned = 0.0
        var angle: Double?
        /// A cover as it was.
        var box: Box?
        var command: (tool: String, args: [String: JSONValue])?
    }
    private(set) var drag: Drag?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // A clip larger than the canvas has its outline cut at the player's
        // edge, not drawn over the buttons under it.
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Works out what to outline. Called when the project, the selection or the frame on screen changes.
    func update() {
        if mode != .transform, problem(mode) != nil || owner?.runtime.player.isPlaying == true || modeClip != owner?.timeline.selection.first {
            mode = .transform   // which updates again
            return
        }
        let shown = owner?.lastPanelTarget.first, could = [problem(.crop, of: shown) == nil, problem(.mask, of: shown) == nil]
        if could != couldEnter { couldEnter = could; onModeChange?() }
        guard drag == nil else { return }
        let t = owner?.timeline.playhead ?? .zero
        show(owner?.project, at: t)
        // The clip, its looks or the moment changed: crop mode draws it again.
        if mode == .crop, let owner, let p = owner.project, let clip, let next = CropStage(p, clip: clip.id, at: t, room: stageRoom),
           next.project != stagedFor?.project || stagedFor?.time != t || stagedFor?.size != bounds.size {
            stagedFor = (next.project, t, bounds.size)
            owner.preview(p)
        }
    }

    /// The project to draw for a preview of `p`: in crop mode the clip on its stage.
    func staged(_ p: Project) -> Project {
        guard mode == .crop, let id = modeClip, let owner else { return p }
        if drag == nil { show(p, at: owner.timeline.playhead) }
        return stage?.project ?? CropStage(p, clip: id, at: owner.timeline.playhead, room: stageRoom)?.project ?? p
    }

    /// Enough for the handles at the sides and the hint above.
    private var stageRoom: CGSize {
        CGSize(width: min(0.2, 18 / max(1, canvasRect.width)), height: min(0.2, 38 / max(1, canvasRect.height)))
    }

    private func show(_ p: Project?, at t: Time) {
        let had = !outlines.isEmpty || rotateHandlePoint != nil
        outlines = []
        wholeCorners = []
        rotateHandlePoint = nil
        rotateAnchorPoint = nil
        clip = nil
        defer {
            if had || !outlines.isEmpty || rotateHandlePoint != nil { needsDisplay = true; window?.invalidateCursorRects(for: self) }
        }

        guard !covered, let p, let owner, !owner.runtime.player.isPlaying, let id = owner.lastPanelTarget.first, let (ti, ci) = try? p.locate(clip: id) else { return }
        let c = p.tracks[ti].clips[ci]
        guard p.tracks[ti].kind != .audio, !p.tracks[ti].hidden, t >= c.start, t < c.end, let place = place(c, p, at: t) else { return }
        clip = c
        movable = owner.timeline.selection == [id] && !p.tracks[ti].locked
        let tr = c.transform
        let box = Box(x: (1 + tr.cropLeft - tr.cropRight) / 2, y: (1 + tr.cropTop - tr.cropBottom) / 2,
                      width: 1 - tr.cropLeft - tr.cropRight, height: 1 - tr.cropTop - tr.cropBottom)
        if mode == .crop {
            stage = CropStage(p, clip: id, at: t, room: stageRoom)
            guard let stage else { return }
            outlines = [Outline(part: .clip, corners: corners(box, stage.place), name: "")]
            wholeCorners = corners(Box(x: 0.5, y: 0.5, width: 1, height: 1), stage.place)
            return
        }
        if movable {
            let cs = corners(box, place)
            outlines.append(Outline(part: .clip, corners: cs, name: ""))
            placeRotateHandle(cs)
        }
        if mode == .transform {
            let s = c.sourceTime(at: t)
            for v in p.covers(on: c) {
                if let b = v.box(at: s) { outlines.append(Outline(part: .cover(v.id), corners: corners(b, place), name: v.name)) }
            }
        }
    }

    /// Above the clip; inside it when there is no room above; and when even
    /// its top edge is out of view, as far up as the view goes.
    private func placeRotateHandle(_ cs: [CGPoint]) {
        guard cs.count == 4 else { return }
        let top = CGPoint(x: (cs[0].x + cs[1].x) / 2, y: (cs[0].y + cs[1].y) / 2)
        let middle = CGPoint(x: (cs[0].x + cs[2].x) / 2, y: (cs[0].y + cs[2].y) / 2)
        let length = max(1, hypot(cs[1].x - cs[0].x, cs[1].y - cs[0].y))
        // Out of the top edge, with y going down.
        let up = CGVector(dx: (cs[1].y - cs[0].y) / length, dy: -(cs[1].x - cs[0].x) / length)
        func at(_ d: CGFloat) -> CGPoint { CGPoint(x: top.x + up.dx * d, y: top.y + up.dy * d) }
        let safe = bounds.insetBy(dx: 14, dy: 14)
        // A player still without a size, or too small for a handle.
        guard !safe.isEmpty else { return }
        rotateAnchorPoint = top
        if safe.contains(at(22)) { rotateHandlePoint = at(22); return }
        if safe.contains(at(-18)) { rotateHandlePoint = at(-18); return }
        let from = CGPoint(x: min(safe.maxX, max(safe.minX, middle.x)), y: min(safe.maxY, max(safe.minY, middle.y)))
        let across = abs(up.dx) < 0.001 ? .infinity : ((up.dx > 0 ? safe.maxX : safe.minX) - from.x) / up.dx
        let along = abs(up.dy) < 0.001 ? .infinity : ((up.dy > 0 ? safe.maxY : safe.minY) - from.y) / up.dy
        let far = max(0, min(across, along))
        rotateHandlePoint = CGPoint(x: from.x + up.dx * far, y: from.y + up.dy * far)
    }

    private func place(_ c: Clip, _ p: Project, at t: Time) -> PicturePlace? {
        guard let v = p.media.first(where: { $0.id == c.asset })?.info.video else { return nil }
        return PicturePlace(c.animated(at: t).transform, aspect: Double(v.width) / Double(max(1, v.height)), canvas: p.settings)
    }

    var canvasRect: CGRect { (superview as? PlayerView)?.pictureRect ?? bounds }

    var canvasTopY: CGFloat {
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

    struct MaskGeometry {
        var rect: CGRect
        /// Where the soft edge ends: the shader fades over half the feather each way.
        var soft: CGRect
        var corners: [CGPoint]
        var radius: CGFloat
        var radiusHandle: CGPoint
        var featherHandle: CGPoint
        /// Whether the feather handle is on the lower edge, the upper one being out of view.
        var featherBelow: Bool
    }

    func maskGeometry(_ m: Mask) -> MaskGeometry {
        let r = canvasRect
        let w = max(12, m.width * r.width), h = max(12, m.height * r.height)
        let rect = CGRect(x: r.minX + m.x * r.width - w / 2, y: canvasTopY + m.y * r.height - h / 2, width: w, height: h)
        let reach = m.feather * r.width / 2, soft = rect.insetBy(dx: -reach, dy: -reach)
        let radius = m.radius * min(w, h), inset = max(12, radius)
        let below = soft.minY < 8 && soft.maxY < bounds.maxY - 8
        return MaskGeometry(rect: rect, soft: soft,
                            corners: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                                      CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)],
                            radius: radius, radiusHandle: CGPoint(x: rect.minX + inset, y: rect.minY + inset),
                            featherHandle: CGPoint(x: soft.midX, y: below ? soft.maxY : max(8, soft.minY)), featherBelow: below)
    }

    // MARK: hit testing

    /// On a small box the corners leave its middle free, to move it by.
    private func handleRect(_ p: CGPoint, of corners: [CGPoint]) -> CGRect {
        let c = handleCenter(p), box = corners.count == 4 ? min(hypot(corners[1].x - corners[0].x, corners[1].y - corners[0].y), hypot(corners[2].x - corners[1].x, corners[2].y - corners[1].y)) : 30
        let side = min(18, 0.6 * box)
        return CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side)
    }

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
            // On a small picture a handle's hit area can cover the crosshair.
            // Let the closer one take the drag.
            let center = hypot(g.rect.midX - v.x, g.rect.midY - v.y)
            if hypot(g.featherHandle.x - v.x, g.featherHandle.y - v.y) <= min(11, center) { return (.maskFeather, nil) }
            if m.shape == .rectangle, hypot(g.radiusHandle.x - v.x, g.radiusHandle.y - v.y) <= min(10, center) { return (.maskRadius, nil) }
            for (i, c) in g.corners.enumerated() where hypot(c.x - v.x, c.y - v.y) <= min(11, center) {
                return (.maskCorner(i), i)
            }
            if g.rect.insetBy(dx: -6, dy: -6).contains(v) { return (.maskBody, nil) }
            return nil

        case .transform:
            if let rh = rotateHandlePoint, hypot(rh.x - v.x, rh.y - v.y) <= 11 {
                return (.rotateHandle, nil)
            }
            for o in outlines.reversed() {
                if let k = o.corners.indices.first(where: { handleRect(o.corners[$0], of: o.corners).contains(v) }) { return (o.part, k) }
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
    override func menu(for e: NSEvent) -> NSMenu? { superview?.menu(for: e) }

    // MARK: mouse & keyboard

    func takes(_ key: String) -> Bool {
        key == "escape" && (drag != nil || mode != .transform) || key == "return" && mode != .transform
    }

    /// Esc takes back a drag; without one, Esc and Return leave crop and mask mode.
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53, drag != nil {
            dropDrag()
            InspectorEdits.cancelPreview(in: owner)
            update()
        } else if mode != .transform, e.keyCode == 53 || e.keyCode == 36 || e.keyCode == 76 {
            mode = .transform
        } else {
            super.keyDown(with: e)
        }
    }

    /// The picture goes elsewhere: what is held goes back, and nothing is set.
    func putBack() {
        guard let drag, !drag.isSet else { return }
        dropDrag()
        InspectorEdits.cancelPreview(in: owner)
        update()
    }

    /// A drag that is held shows once more on the picture.
    func showAgain() {
        if let drag, !drag.isSet, let (tool, args) = drag.command { InspectorEdits.preview(tool, args, in: owner) }
    }

    private func dropDrag() {
        drag = nil
        badge = nil
        needsDisplay = true
    }

    override func mouseDown(with e: NSEvent) {
        let v = convert(e.locationInWindow, from: nil)
        // First, so a number still being typed is set for the clip it was typed for.
        window?.makeFirstResponder(self)
        guard let owner, let p = owner.project else { return }
        guard let clip, let (part, corner) = part(at: v), let place = stage?.place ?? place(clip, p, at: owner.timeline.playhead) else {
            picked = nil
            if mode == .transform, let id = self.clip(under: v) { select(id) }
            return
        }
        if case .cover(let id) = part { picked = id } else { picked = nil }
        let time = owner.timeline.playhead
        drag = Drag(part: part, corner: corner, from: v, clip: clip, place: place, time: time,
                    keys: KeyframeNavigation([clip], at: time, rate: p.settings.frameRate), easing: owner.effectsPanel.easing)
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard var d = drag, let owner, let p = owner.project else { return }
        let v = convert(e.locationInWindow, from: nil)
        guard d.moved || hypot(v.x - d.from.x, v.y - d.from.y) > 2 else { return }
        d.moved = true
        guard let (tool, args, says) = command(&d, to: v, e.modifierFlags, p) else { drag = d; return }
        d.command = (tool, args)
        badge = says.map { ($0, v) }
        drag = d
        guard let next = InspectorEdits.result(of: tool, args, on: p) else { return }
        // Cropping moves only the box: the picture under it is the same.
        if mode != .crop { owner.preview(next) }
        show(next, at: d.time)
    }

    /// What a drag to `v` does, and what to write beside the pointer. Only what
    /// the drag changes is in it, so an edit made meanwhile stays.
    private func command(_ d: inout Drag, to v: CGPoint, _ keys: NSEvent.ModifierFlags, _ p: Project) -> (String, [String: JSONValue], String?)? {
        let a = onCanvas(d.from), b = onCanvas(v)
        func short(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        func percent(_ v: Double) -> String { "\(ControlDraw.format(v * 100, decimals: 1))%" }
        let ids: JSONValue = .array([.string(d.clip.id.raw)])

        switch d.part {
        case .cover(let id):
            guard let box = p.covers.first(where: { $0.id == id })?.box(at: d.clip.sourceTime(at: d.time)) else { return nil }
            let from = d.place.onPicture(a.x, a.y), to = d.place.onPicture(b.x, b.y)
            let start = d.box ?? box
            d.box = start
            var args: [String: JSONValue] = ["id": .string(id.raw), "time": .number(d.time.seconds), "clip": .string(d.clip.id.raw)]
            if d.corner != nil {
                var (w, h) = (max(0.01, abs(to.x - start.x) * 2), max(0.01, abs(to.y - start.y) * 2))
                if keys.contains(.shift) {
                    let k = max(w / start.width, h / start.height)
                    (w, h) = (start.width * k, start.height * k)
                }
                (args["width"], args["height"]) = (.number(short(w)), .number(short(h)))
            } else {
                (args["x"], args["y"]) = (.number(short(start.x + to.x - from.x)), .number(short(start.y + to.y - from.y)))
            }
            return ("cover.pin", args, nil)

        case .rotateHandle:
            let tr = d.clip.animated(at: d.time).transform
            let center = viewPoint(canvasX: tr.x, canvasY: tr.y)
            func angle(_ q: CGPoint) -> Double { atan2(q.y - center.y, q.x - center.x) * 180 / .pi }
            var step = angle(v) - (d.angle ?? angle(d.from))
            step -= (step / 360).rounded() * 360
            d.angle = angle(v)
            d.turned += keys.contains(.option) ? step * 0.1 : step
            // Counted on from the angle it has: a clip that turned twice around stays so.
            let start = d.keys.value(.rotation, of: d.clip, animated: tr.rotation)
            var turn = start + d.turned
            if keys.contains(.shift) {
                turn = (turn / 15).rounded() * 15
            } else if keys.isDisjoint(with: [.command, .option]), abs(turn - (turn / 90).rounded() * 90) < 1 {
                turn = (turn / 90).rounded() * 90
            }
            turn = abs(d.turned) < 1e-9 ? start : (turn * 10).rounded() / 10
            var shown = turn - (turn / 360).rounded() * 360
            if shown == -180 { shown = 180 }
            return place([(.rotation, turn)], d, "\(ControlDraw.format(shown, decimals: 1))°")

        case .clip:
            let tr = d.clip.animated(at: d.time).transform
            if d.corner != nil {
                let w = d.place.canvas.width, h = d.place.canvas.height
                func far(_ q: (x: Double, y: Double)) -> Double { hypot((q.x - tr.x) * w, (q.y - tr.y) * h) }
                let start = d.keys.value(.scale, of: d.clip, animated: tr.scale)
                let scale = v == d.from ? start : short(min(50, max(0.02, start * far(b) / max(1, far(a)))))
                return place([(.scale, scale)], d, percent(scale))
            }
            // Footage filling the picture is not moved by a click that slips.
            if tr.scale == 1, tr.x == 0.5, tr.y == 0.5, let (ti, _) = try? p.locate(clip: d.clip.id), p.tracks[ti].kind == .main { return nil }
            func moved(_ axis: KeyframeProperty, _ animated: Double, by delta: Double, across length: CGFloat) -> Double {
                let start = d.keys.value(axis, of: d.clip, animated: animated)
                guard v != d.from else { return start }
                let value = start + delta
                if !keys.contains(.command), abs(value - 0.5) * length < 6 { return 0.5 }
                // Held straight: this axis stays where it was, to the last digit.
                if delta == 0 { return start }
                return short(value)
            }
            let x = moved(.x, tr.x, by: b.x - a.x, across: canvasRect.width)
            let y = moved(.y, tr.y, by: b.y - a.y, across: canvasRect.height)
            return place([(.x, x), (.y, y)], d, nil)

        case .cropEdge, .cropCorner:
            let from = d.place.onPicture(a.x, a.y), to = d.place.onPicture(b.x, b.y)
            let dx = to.x - from.x, dy = to.y - from.y, both = keys.contains(.option), old = d.clip.transform
            var new = old
            let sides: [Int]
            switch d.part {
            case .cropEdge(let i): sides = [i]
            case .cropCorner(let i): sides = [i < 2 ? 0 : 2, i == 0 || i == 3 ? 3 : 1]
            default: sides = []
            }
            for side in sides {
                switch side {
                case 0: (new.cropTop, new.cropBottom) = CropStage.moved(old.cropTop, old.cropBottom, by: dy, both: both)
                case 1: (new.cropRight, new.cropLeft) = CropStage.moved(old.cropRight, old.cropLeft, by: -dx, both: both)
                case 2: (new.cropBottom, new.cropTop) = CropStage.moved(old.cropBottom, old.cropTop, by: -dy, both: both)
                default: (new.cropLeft, new.cropRight) = CropStage.moved(old.cropLeft, old.cropRight, by: dx, both: both)
                }
            }
            var args = ["ids": ids]
            for (key, side) in [("cropTop", \Transform.cropTop), ("cropRight", \.cropRight), ("cropBottom", \.cropBottom), ("cropLeft", \.cropLeft)]
            where new[keyPath: side] != old[keyPath: side] { args[key] = .number(short(new[keyPath: side])) }
            let says: String
            switch sides {
            case [0]: says = "Top " + percent(short(new.cropTop))
            case [1]: says = "Right " + percent(short(new.cropRight))
            case [2]: says = "Bottom " + percent(short(new.cropBottom))
            case [3]: says = "Left " + percent(short(new.cropLeft))
            default: says = percent(short(1 - new.cropLeft - new.cropRight)) + " × " + percent(short(1 - new.cropTop - new.cropBottom))
            }
            return ("clip.setTransform", args, says)

        case .maskBody, .maskCorner, .maskRadius, .maskFeather:
            guard let m = d.clip.mask, let (values, says) = maskValues(m, d, a, b, v, keys) else { return nil }
            var args = ["ids": ids]
            for (k, v) in values { args[k] = .number(short(v)) }
            return ("clip.setMask", args, says)
        }
    }

    private func maskValues(_ m: Mask, _ d: Drag, _ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ v: CGPoint,
                            _ keys: NSEvent.ModifierFlags) -> ([String: Double], String)? {
        func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
        let g = maskGeometry(m)
        switch d.part {
        case .maskBody:
            var x = min(max(1, m.x), max(min(0, m.x), m.x + b.x - a.x)), y = min(max(1, m.y), max(min(0, m.y), m.y + b.y - a.y))
            if !keys.contains(.command) {
                if abs(x - 0.5) * canvasRect.width < 6 { x = 0.5 }
                if abs(y - 0.5) * canvasRect.height < 6 { y = 0.5 }
            }
            return (["x": x, "y": y], "X \(percent(x)) · Y \(percent(y))")
        case .maskCorner(let i):
            // Its middle stays, so each side goes twice as far; the corner keeps its distance to the pointer.
            let right = i == 1 || i == 2, low = i > 1
            var w = min(max(1.5, m.width), max(0.02, m.width + (right ? 2 : -2) * (b.x - a.x)))
            var h = min(max(1.5, m.height), max(0.02, m.height + (low ? 2 : -2) * (b.y - a.y)))
            if keys.contains(.shift) {
                let k = max(w / max(0.01, m.width), h / max(0.01, m.height))
                (w, h) = (m.width * k, m.height * k)
            }
            return (["width": w, "height": h], "W \(percent(w)) · H \(percent(h))")
        case .maskRadius:
            let by = ((v.x - d.from.x) + (v.y - d.from.y)) / 2 / max(1, min(g.rect.width, g.rect.height))
            let r = min(0.5, max(0, m.radius + by))
            return (["radius": r], "Corners \(percent(r))")
        case .maskFeather:
            // The ring is at half the feather, so the feather grows twice as fast as it.
            let out = g.featherBelow ? v.y - d.from.y : d.from.y - v.y
            let f = min(max(0.3, m.feather), max(0, m.feather + 2 * out / max(1, canvasRect.width)))
            return (["feather": f], "Soft edge \(percent(f))")
        default: return nil
        }
    }

    /// Sets places of the clip: one keyframe at the playhead for what is
    /// animated, the value itself for the rest.
    private func place(_ set: [(KeyframeProperty, Double)], _ d: Drag, _ says: String?) -> (String, [String: JSONValue], String?) {
        let id: JSONValue = .string(d.clip.id.raw)
        var commands: [JSONValue] = [], fixed: [String: JSONValue] = [:]
        for (k, value) in set {
            guard d.clip.keyframes[k.rawValue] != nil else { fixed[k.rawValue] = .number(value); continue }
            let args = d.keys.keyframe(value, k, of: d.clip, easing: d.easing)
            commands.append(.object(["name": .string("clip.setKeyframes"), "args": .object(args)]))
        }
        if !fixed.isEmpty {
            fixed["ids"] = .array([id])
            commands.append(.object(["name": .string("clip.setTransform"), "args": .object(fixed)]))
        }
        return ("batch.apply", ["commands": .array(commands)], says)
    }

    override func mouseUp(with e: NSEvent) {
        badge = nil
        needsDisplay = true
        guard let d = drag else { return }
        guard d.moved, let (tool, args) = d.command, let owner else {
            drag = nil
            if d.part == .clip, d.corner == nil, let id = clip(under: d.from), id != d.clip.id { select(id) }
            return
        }
        drag?.isSet = true
        // The handles stay where they were let go until the project has the change.
        Task {
            _ = await InspectorEdits.commit(tool, args, in: owner).value
            if let s = await owner.runtime.editor.session { await owner.load(s) }
            guard drag?.id == d.id else { return }
            drag = nil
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
            guard let cs = outlines.first?.corners, cs.count == 4 else { return }
            for i in 0..<4 {
                let a = cs[i], b = cs[(i + 1) % 4]
                let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -8, dy: -8)
                addCursor(r, abs(a.x - b.x) > abs(a.y - b.y) ? .resizeUpDown : .resizeLeftRight)
            }
            return
        }
        if mode == .mask {
            guard let m = clip?.mask else { return }
            addCursor(maskGeometry(m).rect, .openHand)
            return
        }
        for o in outlines where o.part != .clip {
            let xs = o.corners.map(\.x), ys = o.corners.map(\.y)
            let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            addCursor(r, .openHand)
        }
        for outline in outlines where outline.corners.count == 4 {
            for i in outline.corners.indices {
                addCursor(handleRect(outline.corners[i], of: outline.corners), .frameResize(position: outline.diagonal(i), directions: .all))
            }
        }
        if let rh = rotateHandlePoint {
            addCursor(CGRect(x: rh.x - 10, y: rh.y - 10, width: 20, height: 20), .pointingHand)
        }
    }

    /// The cursor over the part of `r` that is in view. Nothing is in view of a
    /// shape outside the player, and AppKit ends the app for a null rect.
    private func addCursor(_ r: CGRect, _ cursor: NSCursor) {
        let seen = r.intersection(bounds)
        if !seen.isEmpty { addCursorRect(seen, cursor: cursor) }
    }
}
