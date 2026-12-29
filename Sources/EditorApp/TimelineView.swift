import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The timeline: a ruler, one row per track and the playhead.
///
/// Click or drag on the ruler or empty space to scrub. Click a clip to select
/// it (Shift adds or removes), drag it to move it, drag an edge to trim or
/// extend it. On the main track clips change places and the rest follows; on
/// other tracks a clip goes where it is dropped (see `HandEdit`). ⌥ swaps the
/// two when trimming, ⌘ moves the cut between two clips, Escape cancels.
///
/// While the mouse moves the timeline shows the result of the edit itself,
/// made on a copy of the project; letting go applies that same command.
/// Cmd-scroll or pinch zooms.
@MainActor
final class TimelineView: NSView {
    weak var owner: MainWindowController?
    weak var scrollView: NSScrollView? {
        didSet {
            // The track header is pinned to the visible left edge. A scroll
            // copies the old pixels sideways and redraws only the new strip,
            // which left copies of the header across the clips; redraw the
            // whole visible area on every scroll instead.
            guard let clip = scrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            if let o = scrollObserver { NotificationCenter.default.removeObserver(o) }
            scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setNeedsDisplay(self?.visibleRect ?? .zero)
                    self?.owner?.planStrip.needsDisplay = true
                }
            }
        }
    }
    private var scrollObserver: NSObjectProtocol?

    private(set) var project: Project?
    private(set) var selection = Set<EntityID>() {
        didSet { if selection != oldValue { owner?.selectionChanged() } }
    }
    /// Sound levels per media file (dB per 10 ms), loaded in the background.
    private var waveforms: [EntityID: [Float]] = [:]
    private var loading = Set<EntityID>()
    /// Open comments where they are now.
    private var comments: [(comment: Comment, range: TimeRange)] = []
    static let commentColor = NSColor.systemTeal
    /// The render a layer's sound levels were read from.
    private var heard: [EntityID: URL] = [:]
    /// Pixels per second.
    private var pps: CGFloat = 40
    /// Zoom limits: 6000 px a second shows a 60 fps frame 100 px wide;
    /// 0.02 px a second puts about 14 hours on a laptop screen.
    static let maxPPS: CGFloat = 6000
    static let minPPS: CGFloat = 0.02
    private let header: CGFloat = 96
    private let rulerHeight: CGFloat = 26

    var playhead: Time = .zero {
        didSet {
            guard oldValue != playhead else { return }
            setNeedsDisplay(stripRect(for: oldValue))
            setNeedsDisplay(stripRect(for: playhead))
        }
    }

    private struct Row {
        var track: Track
        var y: CGFloat
        var height: CGFloat
    }
    private var rows: [Row] = []

    /// A time range marked by ⌥-dragging on the ruler; Delete removes it
    /// from every track (timeline.deleteRange).
    var markedRange: (start: Time, end: Time)? { didSet { needsDisplay = true } }

    /// The stretch playback repeats: a green bar on the ruler.
    var loop: TimeRange? { didSet { if loop != oldValue { needsDisplay = true } } }

    /// How far the render of each layer is, drawn on its clips.
    var layerStates: [EntityID: LayerHost.State] = [:] { didSet { if layerStates != oldValue { needsDisplay = true; loadWaveforms() } } }

    /// Clips an agent just made or changed: drawn with a ring.
    var highlight = Set<EntityID>() { didSet { if highlight != oldValue { needsDisplay = true } } }

    /// `grab` is how far from the clip's start, or from the edge, the mouse
    /// took hold, so nothing jumps when a drag starts.
    private enum Drag {
        case mark(from: Time)
        case scrub
        case marker(EntityID, grab: CGFloat)
        case move(clip: EntityID, grab: CGFloat)
        case trim(clip: EntityID, edge: TrimClip.Edge, grab: CGFloat)
    }
    private var drag: Drag?

    /// The edit a drag would make if the mouse were let go now.
    private struct Plan {
        /// Nil: letting go here changes nothing.
        var command: (any EditorCommand)?
        /// The project with it applied: what is drawn.
        var project: Project
        var clips: Set<EntityID>
        /// The clips are drawn at the mouse too, over the place they will take.
        var floats = false
        /// This clip and later ones on its track are drawn this much later:
        /// the edge being trimmed stays under the mouse.
        var shift: (from: EntityID, by: Time)?
        /// The edge or marker the drag snapped to.
        var snappedTo: Time?
        var label = ""
        var limited = false
    }
    private var plan: Plan?
    /// Counts drags, so a finished edit clears its own plan and no later one.
    private var dragCount = 0
    private var modifiers: NSEvent.ModifierFlags = []
    /// The project as shown: with the edit being dragged.
    var shown: Project? { plan?.project ?? project }
    private var dragPoint: CGPoint = .zero
    private var downPoint: CGPoint = .zero
    /// A move or trim starts only once the mouse has gone this far, so a
    /// click never shifts a clip by a frame or two.
    private let dragThreshold: CGFloat = 4
    private var dragStarted = false
    /// Edges and the playhead pull a moved or trimmed edge within this distance.
    private let snapDistance: CGFloat = 8
    /// Where a seek from scrubbing is going; until it lands the player's own
    /// time is behind and must not move the playhead back.
    private(set) var pendingSeek: Time?
    /// The ruler is being dragged.
    var isScrubbing: Bool { if case .scrub = drag { return true } else { return false } }

    /// Selects clips, as a click would (ui.select, the self-test).
    func select(_ ids: [EntityID]) {
        if ids.isEmpty { markedRange = nil }
        selection = Set(ids)
        needsDisplay = true
    }

    /// Pixels per second, and setting it keeps the playhead in place.
    var pixelsPerSecond: CGFloat {
        get { pps }
        set { zoom(by: newValue / pps) }
    }

    /// Where a time on a track is in this view (for the self-test and
    /// tools that point at the timeline); nil when the track is not shown.
    func point(at t: Time, track: EntityID) -> NSPoint? {
        guard let r = rows.first(where: { $0.track.id == track }) else { return nil }
        return NSPoint(x: x(t), y: r.y + r.height / 2)
    }

    var rulerY: CGFloat { rulerHeight / 2 }

    /// The tracks that hold the selected clips.
    var selectedTracks: [EntityID] {
        guard let p = project else { return [] }
        return p.tracks.filter { t in t.clips.contains { selection.contains($0.id) } }.map(\.id)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, MediaPoolPanel.layerType])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: data

    func setProject(_ p: Project?) {
        project = p
        if let p {
            let ids = Set(p.tracks.flatMap { $0.clips.map(\.id) })
            selection = selection.intersection(ids)
        } else {
            selection = []
        }
        comments = p.map { p in p.comments.filter { !$0.resolved }.map { ($0, p.place(of: $0).range) } } ?? []
        // An edit by an agent in the middle of a drag: go on from the new state.
        if drag != nil, dragStarted { updatePlan() }
        relayoutRows()
        loadWaveforms()
        needsDisplay = true
    }

    private func loadWaveforms() {
        guard let p = project else { return }
        let used = Set(p.tracks.flatMap { $0.clips.map(\.asset) }), package = owner?.window?.representedURL
        for a in p.media where used.contains(a.id) && a.layer != nil && a.info.audio != nil { loadLayerSound(a, in: p) }
        for a in p.media where a.layer == nil && used.contains(a.id) && a.info.audio != nil && waveforms[a.id] == nil && !loading.contains(a.id) {
            loading.insert(a.id)
            Task { [weak self] in
                let e = try? await AnalysisTools.levels.envelope(for: a.here(package: package))
                await MainActor.run {
                    self?.loading.remove(a.id)
                    if let e { self?.waveforms[a.id] = e.rmsDB; self?.needsDisplay = true }
                }
            }
        }
    }

    /// Sound made by a layer: read again whenever it renders again.
    private func loadLayerSound(_ a: MediaAsset, in p: Project) {
        guard layerStates[a.id] == .ready, !loading.contains(a.id), let owner, let package = owner.window?.representedURL else { return }
        loading.insert(a.id)
        Task { [weak self] in
            let url = await owner.runtime.media.layers.pieces(a, in: p, package: package).first?.current
            var file = a
            file.path = url?.path ?? ""
            file.fingerprint = file.path
            let new = url != nil && url != self?.heard[a.id], e = new ? try? await AnalysisTools.levels.envelope(for: file) : nil
            guard let self else { return }
            loading.remove(a.id)
            if let e { waveforms[a.id] = e.rmsDB; heard[a.id] = url; needsDisplay = true }
        }
    }

    private func relayoutRows() {
        rows = []
        guard let p = shown else { resize(); return }
        // Top layer first, as pictures stack; sound tracks below.
        let ordered = p.tracks.filter { $0.kind != .audio }.reversed() + p.tracks.filter { $0.kind == .audio }
        var y = rulerHeight
        for t in ordered {
            let h: CGFloat = t.kind == .main ? 70 : 46
            rows.append(Row(track: t, y: y, height: h))
            y += h + 2
        }
        resize()
    }

    private func resize() {
        let duration = max(shown?.duration ?? .zero, owner?.planStrip.end ?? .zero).seconds
        let visible = scrollView?.contentSize ?? bounds.size
        let width = max(visible.width, header + CGFloat(duration + 10) * pps)
        let height = max(visible.height, (rows.last.map { $0.y + $0.height } ?? rulerHeight) + 20)
        setFrameSize(NSSize(width: width, height: height))
        owner?.planStrip.needsDisplay = true
    }

    // MARK: coordinates

    private func x(_ t: Time) -> CGFloat { header + CGFloat(t.seconds) * pps }

    private func time(atX x: CGFloat) -> Time {
        let rate = project?.settings.frameRate ?? .fps60
        return Time(seconds: max(0, Double((x - header) / pps))).snapped(to: rate)
    }

    /// The time at `x` on the project's frames, also left of 0 s: an edge
    /// can be pulled out past the start of the timeline.
    private func freeTime(atX x: CGFloat) -> Time {
        Time(seconds: Double((x - header) / pps)).snapped(to: project?.settings.frameRate ?? .fps60)
    }

    private func stripRect(for t: Time) -> NSRect { NSRect(x: x(t) - 8, y: 0, width: 16, height: bounds.height) }

    private func row(atY y: CGFloat) -> Row? { rows.first { y >= $0.y && y < $0.y + $0.height } }

    private func clipRect(_ c: Clip, in r: Row) -> NSRect {
        NSRect(x: x(c.start), y: r.y + 3, width: max(1, CGFloat(c.duration.seconds) * pps), height: r.height - 6)
    }

    /// The clip edge the mouse can take hold of at `p`. The zone reaches a
    /// little outside the clip where there is nothing, and shrinks on short
    /// clips so their middle can still be grabbed.
    private func edge(at p: CGPoint) -> (Row, Clip, TrimClip.Edge)? {
        guard p.y >= rulerHeight, p.x >= visibleRect.minX + header, let r = row(atY: p.y), !r.track.locked else { return nil }
        if let (r, c) = hit(p) {
            let rect = clipRect(c, in: r), zone = min(8, rect.width / 4)
            if p.x - rect.minX < zone { return (r, c, .start) }
            if rect.maxX - p.x < zone { return (r, c, .end) }
            return nil
        }
        let i = r.track.firstClipIndex(endingAfter: Time(seconds: Double((p.x - header) / pps)))
        let next = r.track.clips.indices.contains(i) ? r.track.clips[i] : nil
        let previous = i > 0 ? r.track.clips[i - 1] : nil
        let toNext = next.map { x($0.start) - p.x } ?? .infinity, toPrevious = previous.map { p.x - x($0.end) } ?? .infinity
        guard min(toNext, toPrevious) <= 6 else { return nil }
        return toNext < toPrevious ? (r, next!, .start) : (r, previous!, .end)
    }

    private func hit(_ p: CGPoint) -> (Row, Clip)? {
        // The track names cover the left of the visible area.
        guard let r = row(atY: p.y), p.x >= visibleRect.minX + header else { return nil }
        let t = Time(seconds: Double((p.x - header) / pps))
        guard let i = r.track.clipIndex(containing: t) else { return nil }
        return (r, r.track.clips[i])
    }

    // MARK: zoom and scrolling

    func zoom(by factor: CGFloat, anchorX: CGFloat? = nil) {
        guard let sv = scrollView else { return }
        let anchor = anchorX ?? x(playhead)
        let anchorTime = Double((anchor - header) / pps)
        let screenOffset = anchor - sv.contentView.bounds.origin.x
        // From a whole frame many pixels wide down to hours on one screen.
        pps = min(Self.maxPPS, max(Self.minPPS, pps * factor))
        resize()
        let newX = header + CGFloat(anchorTime) * pps - screenOffset
        sv.contentView.scroll(to: NSPoint(x: max(0, newX), y: sv.contentView.bounds.origin.y))
        sv.reflectScrolledClipView(sv.contentView)
        needsDisplay = true
    }

    func zoomToFit() {
        guard let sv = scrollView, let d = project.map({ max($0.duration, owner?.planStrip.end ?? .zero).seconds }), d > 0 else { return }
        pps = min(Self.maxPPS, max(Self.minPPS, (sv.contentSize.width - header - 30) / CGFloat(d)))
        resize()
        sv.contentView.scroll(to: .zero)
        needsDisplay = true
    }

    /// Scrolls to the first of these clips when none of them is in view.
    func reveal(_ ids: Set<EntityID>) {
        guard let sv = scrollView else { return }
        let rects = rows.flatMap { r in r.track.clips.filter { ids.contains($0.id) }.map { clipRect($0, in: r) } }
        var seen = visibleRect
        seen.origin.x += header
        seen.size.width -= header
        guard let first = rects.min(by: { $0.minX < $1.minX }), !rects.contains(where: seen.intersects) else { return }
        sv.contentView.scroll(to: NSPoint(x: max(0, first.minX - header - 40), y: sv.contentView.bounds.origin.y))
        sv.reflectScrolledClipView(sv.contentView)
    }

    /// The part of the timeline in view.
    var visibleTimes: (start: Time, end: Time) {
        let v = visibleRect
        return (time(atX: v.minX + header), time(atX: v.maxX))
    }

    func keepPlayheadVisible() {
        guard let sv = scrollView else { return }
        let visible = sv.contentView.bounds
        let px = x(playhead)
        if px > visible.maxX - 40 || px < visible.minX + header {
            sv.contentView.scroll(to: NSPoint(x: max(0, px - header - 40), y: visible.origin.y))
            sv.reflectScrolledClipView(sv.contentView)
        }
    }

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) {
            zoom(by: e.scrollingDeltaY > 0 ? 1.1 : 1 / 1.1, anchorX: convert(e.locationInWindow, from: nil).x)
        } else {
            super.scrollWheel(with: e)
        }
    }

    override func magnify(with e: NSEvent) {
        zoom(by: 1 + e.magnification, anchorX: convert(e.locationInWindow, from: nil).x)
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        dragPoint = p
        downPoint = p
        dragStarted = false
        drag = nil
        if p.y >= rulerHeight, p.x < visibleRect.minX + header {
            // The track header: its lock, mute and hide buttons; a double
            // click on the name renames the track.
            guard let r = row(atY: p.y) else { return }
            if let b = headerButtons(r).first(where: { $0.1.insetBy(dx: -3, dy: -3).contains(p) }) {
                toggle(b.0, of: r.track)
            } else if e.clickCount == 2 {
                rename(r.track)
            }
            return
        }
        dragCount += 1
        plan = nil
        modifiers = e.modifierFlags
        let edge = edge(at: p)
        if let (r, c) = edge.map({ ($0.0, $0.1) }) ?? (p.y >= rulerHeight ? hit(p) : nil) {
            if e.modifierFlags.contains(.shift) {
                if selection.contains(c.id) { selection.remove(c.id); needsDisplay = true; return }
                selection.insert(c.id)
            } else if !selection.contains(c.id) {
                selection = [c.id]
            }
            if let (_, _, side) = edge {
                drag = .trim(clip: c.id, edge: side, grab: p.x - x(side == .start ? c.start : c.end))
            } else if !r.track.locked {
                drag = .move(clip: c.id, grab: p.x - x(c.start))
            }
        } else if p.y < rulerHeight, e.modifierFlags.contains(.option) {
            let t = time(atX: p.x)
            drag = .mark(from: t)
            markedRange = nil
        } else {
            if !e.modifierFlags.contains(.shift) { selection = [] }
            if let c = comment(at: p) {
                scrub(to: x(c.range.start))
                owner?.showComment(c.comment.id)
                return needsDisplay = true
            }
            markedRange = nil
            if let m = marker(at: p) {
                if e.clickCount == 2 { return rename(m) }
                drag = .marker(m.id, grab: p.x - x(m.time))
                scrub(to: x(m.time))
            } else {
                drag = .scrub
                scrub(to: p.x)
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard drag != nil else { return }
        lastDrag = e
        modifiers = e.modifierFlags
        followMouse()
        autoscroll(with: e)
        // Held still past the edge of the view, the timeline goes on scrolling.
        if scrollTimer == nil {
            scrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let e = self.lastDrag, self.drag != nil,
                          !self.visibleRect.insetBy(dx: 0, dy: -10_000).contains(self.convert(e.locationInWindow, from: nil)) else { return }
                    if self.autoscroll(with: e) { self.followMouse() }
                }
            }
        }
    }

    private var lastDrag: NSEvent?
    private var scrollTimer: Timer?

    private func followMouse() {
        guard let e = lastDrag else { return }
        dragPoint = convert(e.locationInWindow, from: nil)
        if !dragStarted, hypot(dragPoint.x - downPoint.x, dragPoint.y - downPoint.y) >= dragThreshold { dragStarted = true }
        switch drag {
        case .scrub: scrub(to: dragPoint.x)
        case .mark(let from):
            let t = snapped(time(atX: dragPoint.x), excluding: [])
            markedRange = t == from ? nil : (Time.min(from, t), Time.max(from, t))
        case .move, .trim, .marker: if dragStarted { updatePlan(); relayoutRows() }
        case nil: break
        }
        needsDisplay = true
    }

    /// ⌥ and ⌘ pressed or let go while an edge is held change what it does.
    override func flagsChanged(with e: NSEvent) {
        super.flagsChanged(with: e)
        guard case .trim = drag, dragStarted else { return }
        modifiers = e.modifierFlags
        updatePlan()
        relayoutRows()
        needsDisplay = true
    }

    /// Escape: the drag never happened. False when there was none.
    func cancelDrag() -> Bool {
        guard drag != nil, dragStarted, plan != nil else { return false }
        dropDrag()
        return true
    }

    private func dropDrag() {
        drag = nil
        endDrag()
    }

    private func endDrag() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        lastDrag = nil
        plan = nil
        owner?.endPreview()
        relayoutRows()
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let d = drag else { return }
        if dragStarted, case .scrub = d {} else if dragStarted, let last = lastDrag, last.locationInWindow != e.locationInWindow {
            lastDrag = e
            modifiers = e.modifierFlags
            followMouse()
        }
        drag = nil
        if !dragStarted, case .move(let id, _) = d, !e.modifierFlags.contains(.shift) {
            selection = [id]
            if e.clickCount == 2 { owner?.showControls() }
        }
        guard dragStarted, let command = plan?.command, let owner else { return endDrag() }
        scrollTimer?.invalidate()
        scrollTimer = nil
        lastDrag = nil
        // The result stays on screen until the project has it.
        plan?.floats = false
        let count = dragCount
        Task {
            await owner.perform(command)
            if dragCount == count || drag == nil { endDrag() }
        }
    }

    // MARK: what a drag does

    /// Works out the edit for where the mouse is now, on the project as it is now.
    private func updatePlan() {
        guard let p = project else { plan = nil; return }
        switch drag {
        case .trim(let id, let edge, let grab): plan = trimPlan(id, edge, grab, p)
        case .move(let id, let grab): plan = movePlan(id, grab, p)
        case .marker(let id, let grab): plan = markerPlan(id, grab, p)
        case .scrub, .mark, nil: return
        }
        if plan == nil { dropDrag() }   // the clip is gone
    }

    /// `command` on a copy of the project; nil when it cannot be done.
    private func applied(_ command: any EditorCommand, to p: Project) -> (command: any EditorCommand, project: Project)? {
        var c = command, q = p
        do {
            try c.prepare(in: q)
            try c.apply(to: &q)
        } catch { return nil }
        return (c, q)
    }

    /// A marker takes the clips anchored to it along.
    private func markerPlan(_ id: EntityID, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let m = p.markers.first(where: { $0.id == id }) else { return nil }
        let along = Set(p.tracks.flatMap(\.clips).filter { $0.anchor == id }.map(\.id))
        let wanted = time(atX: dragPoint.x - grab), t = snapped(wanted, excluding: along, marker: id)
        var out = Plan(command: nil, project: p, clips: along)
        if t != m.time {
            if let done = applied(SetMarker(id: id, time: t), to: p) { (out.command, out.project) = (done.command, done.project) } else { out.limited = true }
        }
        if t != wanted { out.snappedTo = t }
        out.label = out.limited ? "no room for the clips that move with it" : MainWindowController.format(t) + (along.isEmpty ? "" : "  with \(along.count) clip\(along.count == 1 ? "" : "s")")
        return out
    }

    private func trimPlan(_ id: EntityID, _ edge: TrimClip.Edge, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let (ti, ci) = try? p.locate(clip: id) else { return nil }
        let c = p.tracks[ti].clips[ci]
        let other = modifiers.contains(.option), roll = modifiers.contains(.command)
        let mouse = freeTime(atX: dragPoint.x - grab)
        guard let first = try? HandEdit.trim(id, edge, to: mouse, other: other, roll: roll, in: p) else { return nil }
        // Clips that will follow the edge are no place to snap to.
        let following = first.mode == .ripple ? Set(p.tracks[ti].clips[ci...].map(\.id)) : [id]
        let wanted = snapped(mouse, excluding: following)
        guard let t = try? HandEdit.trim(id, edge, to: wanted, other: other, roll: roll, in: p) else { return nil }
        let longer = edge == .end ? t.by : .zero - t.by
        var out = Plan(command: nil, project: p, clips: [id], limited: t.limited)
        if t.by != .zero, let done = applied(TrimClip(id: id, edge: edge, by: t.by, mode: t.mode), to: p) {
            out.command = done.command
            out.project = done.project
        }
        if t.mode == .ripple, edge == .start, t.by > .zero { out.shift = (id, t.by) }
        if wanted != mouse, !t.limited { out.snappedTo = wanted }
        out.label = String(format: "%+.2f s   %.2f s", longer.seconds, (c.duration + longer).seconds)
        if t.limited, longer >= .zero, let room = try? p.room(c), longer >= (edge == .end ? room.end : room.start) {
            out.label += edge == .end ? "   end of the file" : "   start of the file"
        }
        if t.mode == .roll { out.label = String(format: "cut %+.2f s", t.by.seconds) }
        owner?.previewEdge(of: c, edge, by: t.by)
        return out
    }

    private func movePlan(_ id: EntityID, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let (ti, ci) = try? p.locate(clip: id) else { return nil }
        let from = p.tracks[ti], c = from.clips[ci]
        var ids: Set<EntityID> = [id]
        if selection.contains(id) {
            // Several clips move together: on the main track in its order, elsewhere in time.
            for t in p.tracks where !t.locked && (from.kind == .main ? t.id == from.id : t.kind != .main) {
                ids.formUnion(t.clips.lazy.map(\.id).filter(selection.contains))
            }
        }
        let still = Plan(command: nil, project: p, clips: ids)
        let mouse = freeTime(atX: dragPoint.x - grab)
        let start = Time.max(.zero, movedStart(c, wanted: mouse, moving: ids))

        if from.kind != .main, ids.count > 1 {
            let frames = Int((start - c.start).ticks / p.settings.frameRate.frameDuration.ticks)
            guard frames != 0 else { return still }
            // Where they do not fit they stay where they last did.
            guard let done = applied(NudgeClips(ids: ids.sorted(), frames: frames), to: p) else {
                return plan.map { $0.command is NudgeClips && $0.clips == ids ? $0 : still } ?? still
            }
            return Plan(command: done.command, project: done.project, clips: ids, snappedTo: start == mouse ? nil : start,
                        label: MainWindowController.format(start))
        }

        func onto(_ t: Track) -> Plan? {
            if t.kind == .main {
                let before = HandEdit.dropBefore(time(atX: dragPoint.x), on: t, dragging: ids)
                guard let done = applied(ReorderClips(ids: ids.sorted(), before: before, track: t.id), to: p) else { return nil }
                var out = still
                out.floats = true
                if done.project.tracks.map({ $0.clips.map(\.id) }) != p.tracks.map({ $0.clips.map(\.id) }) {
                    out.command = done.command
                    out.project = done.project
                }
                return out
            }
            guard ids.count == 1 else { return nil }
            let free = HandEdit.freeStart(near: start, length: c.duration, on: t, ignoring: ids)
            guard t.id != from.id || free != c.start else { return still }
            guard let done = applied(MoveClip(id: id, start: free, track: t.id == from.id ? nil : t.id), to: p) else { return nil }
            return Plan(command: done.command, project: done.project, clips: ids, snappedTo: free == start && start != mouse ? free : nil,
                        label: MainWindowController.format(free))
        }
        // A track that cannot take the clip (locked, or sound over picture): its own.
        let under = row(atY: dragPoint.y).flatMap { r in p.tracks.first { $0.id == r.track.id } }
        return under.flatMap(onto) ?? onto(from) ?? still
    }

    // MARK: cursors

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas where a.owner === self { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) {
        guard drag == nil else { return }
        (edge(at: convert(e.locationInWindow, from: nil)) == nil ? NSCursor.arrow : .resizeLeftRight).set()
    }

    override func mouseExited(with e: NSEvent) { if drag == nil { NSCursor.arrow.set() } }

    private var scrubTask: Task<Void, Never>?
    private func scrub(to px: CGFloat) {
        let t = time(atX: px)
        playhead = t
        pendingSeek = t
        scrubTask?.cancel()
        scrubTask = Task { [weak self] in
            await self?.owner?.runTool("player.seek", .object(["time": .number(t.seconds)]))
            if self?.pendingSeek == t { self?.pendingSeek = nil }
        }
    }

    /// `t`, pulled to the nearest clip edge, marker or the playhead when it is close on screen.
    private func snapped(_ t: Time, excluding ids: Set<EntityID>, marker: EntityID? = nil) -> Time {
        guard let p = project else { return t }
        let reach = Time(seconds: Double(snapDistance / pps)).ticks
        var best = t, distance = reach + 1
        func offer(_ x: Time) {
            let d = abs((x - t).ticks)
            if d < distance { (best, distance) = (x, d) }
        }
        offer(playhead)
        offer(.zero)
        for m in p.markers where m.id != marker { offer(m.time) }
        for track in p.tracks { for c in track.clips where !ids.contains(c.id) { offer(c.start); offer(c.end) } }
        return best
    }

    /// Where a dragged clip starts: its start or its end snaps, whichever is closer.
    private func movedStart(_ c: Clip, wanted start: Time, moving: Set<EntityID>) -> Time {
        let byStart = snapped(start, excluding: moving)
        let byEnd = snapped(start + c.duration, excluding: moving) - c.duration
        let ds = abs(byStart.seconds - start.seconds), de = abs(byEnd.seconds - start.seconds)
        if byStart != start, ds <= de || byEnd == start { return byStart }
        if byEnd != start, byEnd.ticks >= 0 { return byEnd }
        return start
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        NSColor(white: 0.12, alpha: 1).setFill()
        dirty.fill()
        guard let p = shown else {
            let s = NSAttributedString(string: "No project open", attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 13)])
            s.draw(at: NSPoint(x: 20, y: 40))
            return
        }
        let visible = visibleRect
        let t0 = Time(seconds: max(0, Double((dirty.minX - header) / pps)))
        let t1 = Time(seconds: max(0, Double((dirty.maxX - header) / pps)) + 1)

        for r in rows where NSRect(x: dirty.minX, y: r.y, width: dirty.width, height: r.height).intersects(dirty) {
            NSColor(white: r.track.kind == .main ? 0.17 : 0.15, alpha: 1).setFill()
            NSRect(x: dirty.minX, y: r.y, width: dirty.width, height: r.height).fill()
            // An edge being trimmed stays under the mouse; what follows it is drawn with it.
            let shift = plan?.shift.flatMap { s in r.track.clips.firstIndex { $0.id == s.from }.map { (from: $0, by: s.by) } }
            var i = r.track.firstClipIndex(endingAfter: Time.max(.zero, t0 - (shift?.by ?? .zero)))
            while i < r.track.clips.count, r.track.clips[i].start < t1 {
                var c = r.track.clips[i]
                if let shift, i >= shift.from { c.start = c.start + shift.by }
                drawClip(c, in: r, project: p, alpha: plan?.floats == true && plan!.clips.contains(c.id) ? 0.3 : 1)
                i += 1
            }
        }
        drawFloating(p)
        drawRuler(dirty, project: p)
        drawMarkers(dirty, project: p)
        drawComments(dirty)
        if let l = loop {
            NSColor.systemGreen.setFill()
            NSRect(x: x(l.start), y: 0, width: x(Time.min(l.end, Time.max(p.duration, l.start))) - x(l.start), height: 3).fill()
        }
        if let m = markedRange {
            let rect = NSRect(x: x(m.start), y: 0, width: x(m.end) - x(m.start), height: bounds.height)
            NSColor.systemBlue.withAlphaComponent(0.18).setFill()
            rect.fill()
            NSColor.systemBlue.setFill()
            NSRect(x: rect.minX, y: 0, width: rect.width, height: 4).fill()
        }
        // Track names stay at the left edge while scrolling.
        for r in rows {
            let h = NSRect(x: visible.minX, y: r.y, width: header, height: r.height)
            guard h.intersects(dirty) else { continue }
            NSColor(white: 0.1, alpha: 1).setFill()
            h.fill()
            let label = NSAttributedString(string: r.track.name, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11, weight: .medium)])
            label.draw(with: NSRect(x: h.minX + 8, y: h.minY + 5, width: header - 14, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            for (flag, rect) in headerButtons(r) { drawHeaderButton(flag, on: r.track, in: rect) }
        }
        drawPlan()
        // Playhead
        let px = x(playhead)
        NSColor.white.setFill()
        NSRect(x: px - 0.5, y: 0, width: 1.5, height: bounds.height).fill()
        let tri = NSBezierPath()
        tri.move(to: NSPoint(x: px - 6, y: 0))
        tri.line(to: NSPoint(x: px + 6, y: 0))
        tri.line(to: NSPoint(x: px, y: 9))
        tri.close()
        tri.fill()
    }

    private func drawClip(_ c: Clip, in r: Row, project p: Project, alpha: CGFloat = 1, at place: NSRect? = nil) {
        let rect = place ?? clipRect(c, in: r)
        if alpha < 1 {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setAlpha(alpha)
        }
        defer { if alpha < 1 { NSGraphicsContext.restoreGraphicsState() } }
        let asset = try? p.asset(c.asset), hf = asset?.isHyperFrames == true
        let base: NSColor = switch r.track.kind {
        case _ where hf || (asset?.layer != nil && r.track.kind != .audio): NSColor(calibratedRed: 0.72, green: 0.33, blue: 0.48, alpha: 1)
        case .main: NSColor(calibratedRed: 0.25, green: 0.45, blue: 0.75, alpha: 1)
        case .overlay: NSColor(calibratedRed: 0.55, green: 0.38, blue: 0.75, alpha: 1)
        case .audio: NSColor(calibratedRed: 0.25, green: 0.6, blue: 0.45, alpha: 1)
        }
        let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        (r.track.locked ? base.withAlphaComponent(0.5) : base).setFill()
        path.fill()
        if selection.contains(c.id) {
            NSColor.white.setStroke()
            path.lineWidth = 2
            path.stroke()
        } else {
            NSColor(white: 0, alpha: 0.35).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        if highlight.contains(c.id) {
            // Made by an agent: a ring inside the clip, apart from the selection's.
            let ring = NSBezierPath(roundedRect: rect.insetBy(dx: min(3, rect.width / 3), dy: 3), xRadius: 3, yRadius: 3)
            Self.agentColor.setStroke()
            ring.lineWidth = 2
            ring.stroke()
        }
        drawWaveform(c, in: rect, sound: r.track.kind == .audio)
        let trouble = asset.map { drawLayerState(layerStates[$0.id], in: rect) } ?? nil
        guard rect.width > 34 else { return }
        let name = (try? p.asset(c.asset).name) ?? c.asset.raw
        var text = trouble.map { "\($0) · \(name)" } ?? (hf ? "HyperFrames · \(name)" : name)
        if abs(c.speed - 1) > 0.001 { text += String(format: "  %.2f×", c.speed) }
        let label = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor(white: 1, alpha: 0.9), .font: NSFont.systemFont(ofSize: 10)])
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect.insetBy(dx: 4, dy: 2)).addClip()
        label.draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 4))
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A layer whose render is not ready: a bar that fills while it renders,
    /// stripes when it failed or may not run. Returns the word for it.
    private func drawLayerState(_ s: LayerHost.State?, in rect: NSRect) -> String? {
        let word: String, color: NSColor
        switch s {
        case nil, .ready: return nil
        case .rendering(let f):
            NSColor(white: 0, alpha: 0.5).setFill()
            NSRect(x: rect.minX + 3, y: rect.maxY - 6, width: max(0, rect.width - 6), height: 3).fill()
            NSColor.white.setFill()
            NSRect(x: rect.minX + 3, y: rect.maxY - 6, width: max(0, rect.width - 6) * max(0.04, f), height: 3).fill()
            return "Rendering \(Int(f * 100))%"
        case .failed: (word, color) = ("Failed", .systemRed)
        case .notAllowed: (word, color) = ("Not allowed yet", .systemYellow)
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
        color.withAlphaComponent(0.55).setStroke()
        let stripes = NSBezierPath(), seen = rect.intersection(visibleRect)
        stripes.lineWidth = 4
        var x = rect.minX + floor((seen.minX - rect.minX) / 14) * 14 - rect.height
        while x < seen.maxX {
            stripes.move(to: NSPoint(x: x, y: rect.maxY))
            stripes.line(to: NSPoint(x: x + rect.height, y: rect.minY))
            x += 14
        }
        stripes.stroke()
        NSGraphicsContext.restoreGraphicsState()
        return word
    }

    /// Sound level as bars, CapCut-style: 2 px bars with a 1 px gap, each
    /// the loudest 10 ms block it covers. Sound clips get them across their
    /// height, mirrored about the middle; picture clips in a strip along the
    /// bottom. -50 dB and below draws nothing.
    private func drawWaveform(_ c: Clip, in rect: NSRect, sound: Bool) {
        guard let db = waveforms[c.asset], !db.isEmpty else { return }
        let visible = rect.intersection(visibleRect).insetBy(dx: 0, dy: 0)
        guard visible.width > 1 else { return }
        let bar: CGFloat = 2, gap: CGFloat = 1
        let area = sound ? rect.insetBy(dx: 0, dy: 14).offsetBy(dx: 0, dy: 6) : NSRect(x: rect.minX, y: rect.maxY - rect.height * 0.38 - 2, width: rect.width, height: rect.height * 0.38)
        guard area.height > 2 else { return }
        let hop = 0.01
        NSColor(white: 1, alpha: sound ? 0.55 : 0.4).setFill()
        let path = NSBezierPath()
        var x = rect.minX + floor((visible.minX - rect.minX) / (bar + gap)) * (bar + gap)
        while x < visible.maxX {
            let t0 = c.sourceStart.seconds + Double((x - rect.minX) / pps) * c.speed
            let t1 = t0 + Double((bar + gap) / pps) * c.speed
            let i0 = max(0, Int(t0 / hop)), i1 = min(db.count, max(i0 + 1, Int(ceil(t1 / hop))))
            if i0 < db.count {
                let level = db[i0..<i1].max() ?? -120
                let f = CGFloat(max(0, min(1, (level + 50) / 50)))
                let h = max(f > 0 ? 1 : 0, f * area.height)
                if h > 0 {
                    let r = sound ? NSRect(x: x, y: area.midY - h / 2, width: bar, height: h) : NSRect(x: x, y: area.maxY - h, width: bar, height: h)
                    path.appendRoundedRect(r, xRadius: 0.8, yRadius: 0.8)
                }
            }
            x += bar + gap
        }
        path.fill()
    }

    /// What agents did is marked in this colour.
    static let agentColor = NSColor(calibratedRed: 1, green: 0.72, blue: 0.3, alpha: 1)

    /// The clips being moved in the main track's order, at the mouse.
    private func drawFloating(_ p: Project) {
        guard let plan, plan.floats, case .move(let id, let grab) = drag,
              let r = rows.first(where: { r in r.track.clips.contains { $0.id == id } }) else { return }
        var at = dragPoint.x - grab
        let moving = r.track.clips.filter { plan.clips.contains($0.id) }
        for c in moving.prefix(while: { $0.id != id }) { at -= CGFloat(c.duration.seconds) * pps }
        for c in moving {
            var rect = clipRect(c, in: r)
            rect.origin.x = at
            at += rect.width
            drawClip(c, in: r, project: p, alpha: 0.85, at: rect.offsetBy(dx: 0, dy: -3))
        }
    }

    /// The line where a drag snapped and the label next to the mouse.
    private func drawPlan() {
        guard let plan, drag != nil else { return }
        if let t = plan.snappedTo {
            NSColor.systemYellow.setFill()
            NSRect(x: x(t) - 0.5, y: rulerHeight, width: 1, height: bounds.height - rulerHeight).fill()
        }
        guard !plan.label.isEmpty else { return }
        let text = NSAttributedString(string: plan.label, attributes: [
            .foregroundColor: plan.limited ? NSColor.systemOrange : NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)])
        let size = text.size()
        var box = NSRect(x: dragPoint.x + 14, y: dragPoint.y - 26, width: size.width + 14, height: size.height + 6)
        box.origin.x = max(visibleRect.minX + header + 4, min(box.minX, visibleRect.maxX - box.width - 4))
        box.origin.y = max(visibleRect.minY + 2, box.minY)
        NSColor(white: 0, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        text.draw(at: NSPoint(x: box.minX + 7, y: box.minY + 3))
    }

    // MARK: track header buttons

    enum TrackFlag: String { case locked, muted, hidden }

    /// The header's buttons, left to right: lock, then sound (main and
    /// audio tracks), then picture (picture tracks).
    private func headerButtons(_ r: Row) -> [(TrackFlag, NSRect)] {
        var flags: [TrackFlag] = [.locked]
        if r.track.kind != .overlay { flags.append(.muted) }
        if r.track.kind != .audio { flags.append(.hidden) }
        let size: CGFloat = 16, y = r.y + r.height - size - 5
        return flags.enumerated().map { i, f in (f, NSRect(x: visibleRect.minX + 8 + CGFloat(i) * (size + 6), y: y, width: size, height: size)) }
    }

    /// Where a track's lock, mute or hide button is (the self-test clicks it).
    func headerButtonPoint(_ track: EntityID, _ f: TrackFlag) -> NSPoint? {
        guard let r = rows.first(where: { $0.track.id == track }), let b = headerButtons(r).first(where: { $0.0 == f }) else { return nil }
        return NSPoint(x: b.1.midX, y: b.1.midY)
    }

    /// The x of a timeline time in this view.
    func xPosition(_ t: Time) -> CGFloat { x(t) }

    private func drawHeaderButton(_ f: TrackFlag, on t: Track, in rect: NSRect) {
        let on: Bool = switch f { case .locked: t.locked; case .muted: t.muted; case .hidden: t.hidden }
        let name: String = switch f {
        case .locked: on ? "lock.fill" : "lock.open"
        case .muted: on ? "speaker.slash.fill" : "speaker.wave.2"
        case .hidden: on ? "eye.slash.fill" : "eye"
        }
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: f.rawValue)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular)) else { return }
        let tint = on ? NSColor.systemOrange : NSColor(white: 0.55, alpha: 1)
        let tinted = NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r)
            tint.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let s = tinted.size
        tinted.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
    }

    /// Flips a track's lock, mute or hide through track.set.
    func toggle(_ f: TrackFlag, of t: Track) {
        let value: Bool = switch f { case .locked: !t.locked; case .muted: !t.muted; case .hidden: !t.hidden }
        Task { await owner?.runTool("track.set", .object(["id": .string(t.id.raw), f.rawValue: .bool(value)])) }
    }

    private func rename(_ m: Marker) {
        guard let name = Ask.text("Name of the marker", m.name) else { return }
        Task { await owner?.runTool("marker.set", .object(["id": .string(m.id.raw), "name": .string(name)])) }
    }

    private func rename(_ t: Track) {
        guard let name = Ask.text("Rename track", t.name) else { return }
        Task { await owner?.runTool("track.set", .object(["id": .string(t.id.raw), "name": .string(name)])) }
    }

    // MARK: markers

    /// The marker drawn near `p` in the ruler, if any.
    private func marker(at p: CGPoint) -> Marker? {
        guard p.y < rulerHeight, let ms = project?.markers else { return nil }
        return ms.min { abs(x($0.time) - p.x) < abs(x($1.time) - p.x) }.flatMap { abs(x($0.time) - p.x) <= 6 ? $0 : nil }
    }

    private func drawMarkers(_ dirty: NSRect, project p: Project) {
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.systemYellow, .font: NSFont.systemFont(ofSize: 9, weight: .semibold)]
        for m in p.markers {
            let mx = x(m.time)
            guard mx > dirty.minX - 120, mx < dirty.maxX + 6 else { continue }
            NSColor.systemYellow.setFill()
            let flag = NSBezierPath()
            flag.move(to: NSPoint(x: mx, y: rulerHeight))
            flag.line(to: NSPoint(x: mx, y: rulerHeight - 12))
            flag.line(to: NSPoint(x: mx + 7, y: rulerHeight - 9))
            flag.line(to: NSPoint(x: mx, y: rulerHeight - 6))
            flag.close()
            flag.fill()
            NSColor.systemYellow.withAlphaComponent(0.35).setFill()
            NSRect(x: mx, y: rulerHeight, width: 1, height: bounds.height - rulerHeight).fill()
            if !m.name.isEmpty { NSAttributedString(string: m.name, attributes: attrs).draw(at: NSPoint(x: mx + 9, y: rulerHeight - 14)) }
        }
    }

    // MARK: comments

    private func comment(at p: CGPoint) -> (comment: Comment, range: TimeRange)? {
        guard p.y < 13 else { return nil }
        return comments.last { abs(x($0.range.start) - p.x) <= 8 }
    }

    /// Where a comment's bubble is (the self-test clicks it).
    func commentPoint(_ id: EntityID) -> NSPoint? { comments.first { $0.comment.id == id }.map { NSPoint(x: x($0.range.start), y: 6) } }

    private func drawComments(_ dirty: NSRect) {
        for (c, range) in comments {
            let a = x(range.start), b = x(range.end)
            guard b > dirty.minX - 10, a < dirty.maxX + 10 else { continue }
            let color = c.by == nil ? Self.commentColor : Self.agentColor
            color.setFill()
            if b > a { NSRect(x: a, y: rulerHeight - 2, width: b - a, height: 2).fill() }
            NSBezierPath(roundedRect: NSRect(x: a - 6, y: 1, width: 12, height: 9), xRadius: 2.5, yRadius: 2.5).fill()
            let tail = NSBezierPath()
            tail.move(to: NSPoint(x: a - 2.5, y: 9.5))
            tail.line(to: NSPoint(x: a + 2.5, y: 9.5))
            tail.line(to: NSPoint(x: a, y: 13))
            tail.close()
            tail.fill()
            NSColor(white: 0.1, alpha: 1).setFill()
            for k in 0..<3 { NSBezierPath(ovalIn: NSRect(x: a - 4 + CGFloat(k) * 3, y: 4.5, width: 2, height: 2)).fill() }
        }
    }

    // MARK: right-click menus

    private var menuPoint: CGPoint = .zero

    override func menu(for e: NSEvent) -> NSMenu? {
        let p = convert(e.locationInWindow, from: nil)
        menuPoint = p
        let m = NSMenu()
        func item(_ t: String, _ a: Selector, _ obj: Any? = nil) {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: "")
            i.target = self
            i.representedObject = obj
            m.addItem(i)
        }
        if let mk = marker(at: p) {
            item("Go to Marker", #selector(menuGoToMarker(_:)), mk.id.raw)
            item("Rename…", #selector(menuRenameMarker(_:)), mk.id.raw)
            if !selection.isEmpty { item("Move Selected Clips With It", #selector(menuAnchor(_:)), mk.id.raw) }
            item("Remove Marker", #selector(menuRemoveMarker(_:)), mk.id.raw)
            return m
        }
        if p.y < rulerHeight {
            item("Add Marker Here", #selector(menuAddMarker(_:)))
            item("Comment Here…", #selector(menuComment(_:)))
            return m
        }
        if p.x < visibleRect.minX + header, let r = row(atY: p.y) {
            let t = r.track
            item("Rename…", #selector(menuRenameTrack(_:)), t.id.raw)
            item(t.locked ? "Unlock" : "Lock", #selector(menuToggleTrack(_:)), "\(t.id.raw)|locked")
            if t.kind != .overlay { item(t.muted ? "Unmute" : "Mute", #selector(menuToggleTrack(_:)), "\(t.id.raw)|muted") }
            if t.kind != .audio { item(t.hidden ? "Show" : "Hide", #selector(menuToggleTrack(_:)), "\(t.id.raw)|hidden") }
            m.addItem(.separator())
            if t.kind != .main {
                item("Move Up", #selector(menuMoveTrack(_:)), "\(t.id.raw)|up")
                item("Move Down", #selector(menuMoveTrack(_:)), "\(t.id.raw)|down")
            }
            item("Add Overlay Track", #selector(menuAddTrack(_:)), "overlay")
            item("Add Audio Track", #selector(menuAddTrack(_:)), "audio")
            item("Close Gaps", #selector(menuCloseGaps(_:)), t.id.raw)
            if t.kind != .main {
                m.addItem(.separator())
                item("Remove Track…", #selector(menuRemoveTrack(_:)), t.id.raw)
            }
            return m
        }
        if let (_, c) = hit(p) {
            if !selection.contains(c.id) { selection = [c.id]; needsDisplay = true }
            item("Split at Playhead", #selector(menuBinding(_:)), "split")
            item("Copy", #selector(menuBinding(_:)), "copy")
            item("Duplicate", #selector(menuBinding(_:)), "duplicate")
            item("Delete", #selector(menuBinding(_:)), "delete")
            if let a = try? project?.asset(c.asset), a.layer?.isNative == false { item("Edit Code…", #selector(menuEditCode(_:)), a.id.raw) }
            m.addItem(.separator())
            item("Comment…", #selector(menuComment(_:)), c.id.raw)
            if let cards = project?.plan.filter({ $0.suggested == nil }), !cards.isEmpty {
                let sub = NSMenu(), top = NSMenuItem(title: "Attach to Card", action: nil, keyEquivalent: "")
                let mine = project?.cardsByClip()[c.id]
                for (i, card) in cards.enumerated() {
                    let e = NSMenuItem(title: "\(i + 1)  \(card.what)", action: #selector(menuAttach(_:)), keyEquivalent: "")
                    e.target = self
                    e.representedObject = card.id.raw
                    e.state = card.id == mine ? .on : .off
                    sub.addItem(e)
                }
                top.submenu = sub
                m.addItem(top)
            }
            m.addItem(.separator())
            item("Extract Audio", #selector(menuBinding(_:)), "extractAudio")
            item("Freeze Frame at Playhead", #selector(menuBinding(_:)), "freeze")
            if abs(c.speed - 1) > 0.001 { item("Normal Speed", #selector(menuBinding(_:)), "speed1") }
            return m
        }
        item("Paste at Playhead", #selector(menuBinding(_:)), "paste")
        item("Add Marker at Playhead", #selector(menuBinding(_:)), "marker")
        return m
    }

    private func split(_ obj: Any?) -> (EntityID, String)? {
        guard let s = obj as? String, let bar = s.firstIndex(of: "|") else { return nil }
        return (EntityID(String(s[..<bar])), String(s[s.index(after: bar)...]))
    }

    @objc private func menuGoToMarker(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let mk = project?.markers.first(where: { $0.id.raw == id }) else { return }
        scrub(to: x(mk.time))
    }
    @objc private func menuRenameMarker(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let mk = project?.markers.first(where: { $0.id.raw == id }) else { return }
        rename(mk)
    }
    @objc private func menuAnchor(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        Task { await owner?.runTool("clip.setAnchor", .object(["ids": .array(selection.sorted().map { .string($0.raw) }), "marker": .string(id)])) }
    }
    @objc private func menuRemoveMarker(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        Task { await owner?.runTool("marker.remove", .object(["ids": .array([.string(id)])])) }
    }
    @objc private func menuAddMarker(_ i: NSMenuItem) {
        let t = time(atX: menuPoint.x)
        Task { await owner?.runTool("marker.add", .object(["time": .number(t.seconds)])) }
    }
    @objc private func menuComment(_ i: NSMenuItem) {
        owner?.askForComment(at: time(atX: menuPoint.x), clip: (i.representedObject as? String).map { EntityID($0) })
    }
    @objc private func menuAttach(_ i: NSMenuItem) {
        guard let card = i.representedObject as? String else { return }
        Task { await owner?.runTool("plan.attach", .object(["card": .string(card), "clips": .array(selection.sorted().map { .string($0.raw) })])) }
    }
    @objc private func menuRenameTrack(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let t = project?.tracks.first(where: { $0.id.raw == id }) else { return }
        rename(t)
    }
    @objc private func menuToggleTrack(_ i: NSMenuItem) {
        guard let (id, f) = split(i.representedObject), let t = project?.tracks.first(where: { $0.id == id }), let flag = TrackFlag(rawValue: f) else { return }
        toggle(flag, of: t)
    }
    @objc private func menuMoveTrack(_ i: NSMenuItem) {
        guard let (id, dir) = split(i.representedObject), let p = project, let idx = p.tracks.firstIndex(where: { $0.id == id }) else { return }
        // Pictures stack bottom to top (higher index draws on top, shown higher);
        // sound tracks are listed in index order downwards.
        let visualUp = dir == "up"
        let delta = p.tracks[idx].kind == .audio ? (visualUp ? -1 : 1) : (visualUp ? 1 : -1)
        let to = max(0, min(p.tracks.count - 1, idx + delta))
        guard to != idx else { return }
        Task { await owner?.runTool("track.reorder", .object(["id": .string(id.raw), "index": .number(Double(to))])) }
    }
    @objc private func menuAddTrack(_ i: NSMenuItem) {
        guard let kind = i.representedObject as? String else { return }
        Task { await owner?.runTool("track.add", .object(["kind": .string(kind)])) }
    }
    @objc private func menuCloseGaps(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        Task { await owner?.runTool("timeline.closeGaps", .object(["track": .string(id)])) }
    }
    @objc private func menuRemoveTrack(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let t = project?.tracks.first(where: { $0.id.raw == id }) else { return }
        var force = false
        if !t.clips.isEmpty {
            let a = NSAlert()
            a.messageText = "Remove the track \"\(t.name)\" and its \(t.clips.count) clips?"
            a.informativeText = "Undo brings them back."
            a.addButton(withTitle: "Remove")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            force = true
        }
        Task { await owner?.runTool("track.remove", .object(["id": .string(id), "force": .bool(force)])) }
    }
    @objc private func menuEditCode(_ i: NSMenuItem) {
        if let id = i.representedObject as? String { owner?.editCode(EntityID(id)) }
    }
    @objc private func menuBinding(_ i: NSMenuItem) {
        guard let what = i.representedObject as? String, let owner else { return }
        switch what {
        case "split": owner.runBinding(tool: "timeline.split", args: .object(["time": .string("$playhead"), "tracks": .string("$selectedTracks")]))
        case "copy": owner.runBinding(tool: "ui.copy", args: nil)
        case "duplicate": owner.runBinding(tool: "clip.duplicate", args: .object(["ids": .string("$selection")]))
        case "delete": owner.runBinding(tool: "clip.remove", args: .object(["ids": .string("$selection")]))
        case "extractAudio": owner.runBinding(tool: "clip.detachAudio", args: .object(["ids": .string("$selection")]))
        case "freeze": owner.runBinding(tool: "clip.freezeFrame", args: .object(["time": .string("$playhead")]))
        case "speed1": owner.runBinding(tool: "clip.setSpeed", args: .object(["ids": .string("$selection"), "speed": .number(1)]))
        case "paste": owner.runBinding(tool: "clip.copyTo", args: .object(["ids": .string("$copied"), "start": .string("$playhead")]))
        case "marker": owner.runBinding(tool: "marker.add", args: .object(["time": .string("$playhead")]))
        default: break
        }
    }

    // MARK: dropping files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || sender.draggingPasteboard.types?.contains(MediaPoolPanel.layerType) == true ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let layers = (sender.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: MediaPoolPanel.layerType) }.compactMap { try? project?.asset(EntityID($0)) }
        guard !urls.isEmpty || !layers.isEmpty, let owner, let project else { return false }
        let p = convert(sender.draggingLocation, from: nil)
        let t = time(atX: max(header, p.x))
        let track = row(atY: p.y)?.track.id
        Task {
            if !layers.isEmpty { await owner.place(layers, in: project, at: t, track: track) }
            if !urls.isEmpty { await owner.importAndAppend(urls, at: t, track: track) }
        }
        return true
    }

    private func drawRuler(_ dirty: NSRect, project p: Project) {
        let r = NSRect(x: dirty.minX, y: 0, width: dirty.width, height: rulerHeight)
        NSColor(white: 0.08, alpha: 1).setFill()
        r.fill()
        // Pick a label step that keeps labels about 80 px apart.
        let steps: [Double] = [1.0 / 60, 1.0 / 30, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400]
        let step = steps.first { $0 * Double(pps) >= 80 } ?? 14400
        var t = (Double((dirty.minX - header) / pps) / step).rounded(.down) * step
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.tertiaryLabelColor,
                                                    .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)]
        while header + CGFloat(t) * pps < dirty.maxX {
            if t >= 0 {
                let px = header + CGFloat(t) * pps
                NSColor(white: 0.35, alpha: 1).setFill()
                NSRect(x: px, y: rulerHeight - 8, width: 1, height: 8).fill()
                NSAttributedString(string: MainWindowController.format(Time(seconds: t)), attributes: attrs)
                    .draw(at: NSPoint(x: px + 3, y: 4))
            }
            t += step
        }
    }
}
