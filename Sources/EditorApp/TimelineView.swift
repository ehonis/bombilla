import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The timeline: a ruler, one row per track and the playhead.
///
/// Click or drag on the ruler to scrub. Click a clip to select it (Shift adds
/// or removes), drag over empty space to select what the box touches, drag a
/// clip to move it (starting with ⌥, a copy of it), drag an edge to trim or
/// extend it, its volume line or its fades to shape its sound. The blade cuts
/// where it is clicked. ⌥⌘ from the start slips the footage under a clip, ⇧⌘
/// slides the clip between its neighbors. A clip that is moved, or dropped from the library or
/// Finder, makes room between the others or covers them (see `Landing`): ⌘
/// does the one that is not set, ⌥ pressed on the way puts it in exactly at
/// the mouse, ⌃ stops it from catching on edges. When trimming (`HandEdit`) ⌥ changes what follows and ⌘
/// moves the cut between two clips. Escape cancels.
///
/// While the mouse moves the timeline shows the result of the edit itself,
/// made on a copy of the project; letting go applies that same command.
/// Cmd-scroll or pinch zooms.
@MainActor
final class TimelineView: NSView {
    weak var owner: MainWindowController?
    /// Redraw whole labels when the edge arrow moves, including when the
    /// timeline scrolls underneath it. A marker name can reach 220 points.
    var agentEdge: NSRect? {
        didSet {
            guard oldValue != agentEdge else { return }
            for rect in [oldValue, agentEdge].compactMap({ $0 }) {
                setNeedsDisplay(rect.insetBy(dx: -220, dy: -20))
            }
        }
    }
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
                    self?.hoverAgain()
                    self?.placeTips()
                    if self?.waiting != nil { self?.placeWaiting() }
                }
            }
        }
    }
    /// What the names' buttons say when the mouse rests on them, and where.
    var tips: [(rect: NSRect, says: String, tag: NSView.ToolTipTag)] = []
    private var scrollObserver: NSObjectProtocol?

    private(set) var project: Project? { didSet { scrubEdges = nil } }
    /// What the playhead catches on while it is dragged, in order; gathered once for a drag.
    var scrubEdges: [Time]?
    private(set) var selection = Set<EntityID>() {
        didSet { gapPicked = nil; if selection != oldValue { owner?.selectionChanged() } }
    }
    /// The gap that was clicked last. Ask `pickedGap`: it may be closed by now.
    var gapPicked: Gap? { didSet { if gapPicked != oldValue { needsDisplay = true } } }
    /// What the box being drawn picks: lit in place of the selection until it is let go.
    var boxed: Set<EntityID>?
    /// The blade cuts where it is clicked; everything else is the usual pointer.
    var tool = HandTool.select { didSet { if tool != oldValue { toolChanged() } } }
    /// Where the blade is about to cut.
    var aim: Aim?
    /// The key that brought the blade, until it is let go.
    var heldKey: HeldKey?
    /// The mouse over the timeline, in the window, with no button down.
    var hovering: NSPoint?
    /// Sound levels per media file (dB per 10 ms), loaded in the background.
    private(set) var waveforms: [EntityID: [Float]] = [:]
    private(set) var loading = Set<EntityID>()
    private var diskChange = 0
    /// Open comments where they are now.
    private(set) var comments: [(comment: Comment, range: TimeRange)] = []
    /// The render a layer's sound levels were read from.
    private var heard: [EntityID: URL] = [:]
    /// Pixels per second.
    private(set) var pps: CGFloat = 40
    /// Zoom limits: 6000 px a second shows a 60 fps frame 100 px wide;
    /// 0.02 px a second puts about 14 hours on a laptop screen.
    static let maxPPS: CGFloat = 6000
    static let minPPS: CGFloat = 0.02
    /// The track names' column, the plan's too.
    static let headerWidth: CGFloat = 108
    let header = TimelineView.headerWidth
    /// The times, and under them the lane of markers and comments (TimelineRuler.swift).
    let rulerHeight: CGFloat = 40
    /// The strip along the top of a clip that holds its name.
    let nameHeight: CGFloat = 16
    private let films = Filmstrips()
    /// The file each clip's pictures come from; for a layer, its renders.
    private var filmFiles: [EntityID: [(from: Double, to: Double, url: URL)]] = [:]
    /// The clip under the mouse shows where it can be taken.
    var hoveredClip: EntityID? { didSet { if hoveredClip != oldValue { needsDisplay = true } } }

    /// The self-test must catch even a move reversed by the next player tick.
    private(set) var playheadChanges = 0
    var rulerLabels: [NSRect] = []
    var playhead: Time = .zero {
        didSet {
            guard oldValue != playhead else { return }
            playheadChanges += 1
            // Only a label the cap has just entered or left needs a full redraw.
            let before = x(oldValue).rounded(), now = x(playhead).rounded()
            for room in rulerLabels where Self.coversLabel(before, room) != Self.coversLabel(now, room) {
                setNeedsDisplay(room)
            }
            setNeedsDisplay(stripRect(for: oldValue))
            setNeedsDisplay(stripRect(for: playhead))
        }
    }

    struct Row {
        var track: Track
        var y: CGFloat
        var height: CGFloat
    }
    var spoken: [TimelineElement.What: TimelineElement] = [:]
    private(set) var rows: [Row] = []

    /// The time between the in and out marks (I, O, or ⌥-dragging on the
    /// ruler), as much of it as the film still has. It stays until it is cleared
    /// or another film or version is shown; Delete with nothing selected and the
    /// range in view removes it from every track (timeline.deleteRange).
    var markedRange: (start: Time, end: Time)? {
        get {
            guard let m = marked, let end = project?.duration else { return nil }
            let a = Time.max(.zero, m.start), b = Time.min(m.end, end)
            return a < b ? (a, b) : nil
        }
        set { marked = newValue; needsDisplay = true }
    }
    private var marked: (start: Time, end: Time)?

    /// The marks were places in a film that is not shown any more. What is held goes back too:
    /// another version has clips with the same ids, and the drop would land in it.
    func forgetVersion() {
        owner?.planStrip.cancelCard()
        cancelOverwrite(explain: true)
        (markedRange, markedBefore) = (nil, nil)
        switch drag {
        case nil, .scrub: break
        default:
            if dragStarted { _ = cancelDrag() } else { dropDrag() }
            owner?.dropPair()
        }
    }

    /// The stretch playback repeats: a green bar on the ruler.
    var loop: TimeRange? { didSet { if loop != oldValue { needsDisplay = true } } }

    /// How far the render of each layer is, drawn on its clips.
    var layerStates: [EntityID: LayerHost.State] = [:] { didSet { if layerStates != oldValue { needsDisplay = true; loadWaveforms(); findFilms() } } }

    /// The film is running: the playhead glows.
    var playing = false {
        didSet {
            guard playing != oldValue else { return }
            films.playing = playing
            setNeedsDisplay(stripRect(for: playhead))
            // Stopped with an edge or a clip in the hand: its picture comes back.
            if !playing, dragStarted, drag?.framed != nil { updatePlan() }
        }
    }

    /// Clips an agent just made or changed: drawn with a sky name strip.
    var highlight = Set<EntityID>() { didSet { if highlight != oldValue { needsDisplay = true } } }

    /// `grab` is how far from the clip's start, or from the edge, the mouse
    /// took hold, so nothing jumps when a drag starts.
    enum Drag {
        case mark(from: Time)
        /// One end of the marked range; `other` is the one that stays.
        case markEdge(other: Time, grab: CGFloat)
        case scrub
        case marker(EntityID, grab: CGFloat)
        case move(clip: EntityID, grab: CGFloat)
        case trim(clip: EntityID, edge: TrimClip.Edge, grab: CGFloat)
        /// `kept`: selected before, with Shift.
        case box(from: CGPoint, kept: Set<EntityID>)
        case volume(clip: EntityID)
        case fade(clip: EntityID, edge: TrimClip.Edge, grab: CGFloat)
        case slip(clip: EntityID)
        case slide(clip: EntityID)
        /// A track by its name, and the line under one.
        case track(EntityID, grab: CGFloat)
        case height(EntityID, from: CGFloat)

        /// The clip that is held: a click on it selects it.
        var clip: EntityID? {
            switch self {
            case .move(let c, _), .volume(let c), .slip(let c), .slide(let c): c
            default: nil
            }
        }

        /// The clip whose frames are shown in place of the picture.
        var framed: EntityID? {
            switch self {
            case .trim(let c, _, _), .slip(let c), .slide(let c): c
            default: nil
            }
        }
    }
    var drag: Drag? { didSet { if drag == nil { scrubEdges = nil } } }
    /// ⌥ was down when the clip was picked up: a copy is dragged.
    private(set) var copying = false
    /// That ⌥ is still down, and does not mean "exactly here" as well.
    private(set) var optionCopies = false

    /// The edit a drag would make if the mouse were let go now.
    struct Plan {
        /// None: letting go here changes nothing.
        var commands: [any EditorCommand] = [] { didSet { follow = commands.follows } }
        /// What goes along with the shots they move.
        private(set) var follow = Follow()
        /// The project with them applied: what is drawn.
        var project: Project
        /// The clips that are held.
        var clips: Set<EntityID>
        /// They are moved or brought in, not trimmed or taken along by a marker.
        var lifted = false
        /// The one under the mouse: the label speaks of it first.
        var lead: EntityID?
        /// Where they are held, when that is not where they land.
        var hand: [Held] = []
        /// This clip and later ones on its track are drawn this much later:
        /// the edge being trimmed stays under the mouse.
        var shift: (from: EntityID, by: Time)?
        /// The edge or marker the drag snapped to.
        var snappedTo: Time?
        /// The track under the mouse, when it takes nothing.
        var refused: EntityID?
        /// What is cut away where they land. It is shown until the mouse lets go.
        var losses: [Landing.Loss] = []
        /// Where it lands, more about it, and what that does to the others.
        var label = "", note = "", cost = ""
        var limited = false

        init(project: Project, clips: Set<EntityID>, lifted: Bool = false) { (self.project, self.clips, self.lifted) = (project, clips, lifted) }

        /// The same once the mouse has let go.
        var landed: Plan {
            var p = self
            (p.hand, p.losses) = ([], [])
            return p
        }
    }
    /// Changed with `show`, which lets what moves glide.
    var plan: Plan?
    /// What is being dragged in from outside.
    var drop: Incoming?
    var pendingOverwrite: PendingOverwrite?
    /// Its question, while it waits for an answer.
    var waiting: WaitingLabel?
    /// The ids of what this drag makes.
    private(set) var ids = Landing.IDs()
    /// The new tracks this drag has shown.
    var openLanes = Set<TrackKind>()
    var clipGlide = Glide(), rowGlide = Glide(), ticker: CADisplayLink?
    /// Counts drags, so a finished edit clears its own plan and no later one.
    private(set) var dragCount = 0
    var modifiers: NSEvent.ModifierFlags = [] { didSet { if !modifiers.contains(.option) { optionCopies = false } } }
    /// The keys held during a drag from outside, which has no events of its own.
    var keysHeld: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    /// The project as shown: with the edit being dragged.
    var shown: Project? { plan?.project ?? project }
    private(set) var dragPoint: CGPoint = .zero
    private(set) var downPoint: CGPoint = .zero
    /// The mouse in the window: the view scrolls away under it.
    var mouseInWindow: NSPoint?
    private(set) var downInWindow: NSPoint = .zero
    /// The playhead when a scrub began: Escape goes back there.
    private var scrubbedFrom: Time = .zero
    /// The marks when a drag of them began.
    private var markedBefore: (start: Time, end: Time)?
    /// Track heights while they are changed, until they are saved.
    var resizing: [String: Double]?
    var keeping: Task<Void, Never>?
    /// The line under a track's name that the mouse is on.
    var litLine: EntityID?
    /// Tracks that cannot be heard now: muted, or another one is soloed.
    private(set) var unheard = Set<EntityID>()
    /// A move or trim starts only once the mouse has gone this far, so a
    /// click never shifts a clip by a frame or two.
    private let dragThreshold: CGFloat = 4
    private(set) var dragStarted = false
    /// Edges and the playhead pull a moved or trimmed edge within this distance.
    let snapDistance: CGFloat = 8
    /// Where a seek from scrubbing is going; until it lands the player's own
    /// time is behind and must not move the playhead back.
    private(set) var pendingSeek: Time?
    /// The ruler is being dragged.
    var isScrubbing: Bool { if case .scrub = drag { return true } else { return false } }

    /// Selects clips, as a click would (ui.select, the self-test).
    func select(_ ids: [EntityID]) {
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

    /// The tracks that hold the selected clips.
    var selectedTracks: [EntityID] {
        guard let p = project else { return [] }
        return p.tracks.filter { t in t.clips.contains { selection.contains($0.id) } }.map(\.id)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, MediaPoolPanel.fileType, MediaPoolPanel.layerType])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: data

    func setProject(_ p: Project?) {
        // Another project: what was let go over the last one is not shown here.
        if p?.id != project?.id, !isCarrying { plan = nil }
        if p == nil { forgetVersion() }
        let refresh = pendingOverwrite != nil && project != p
        project = p
        if refresh { refreshOverwrite() }
        if let p {
            let ids = Set(p.tracks.flatMap { $0.clips.map(\.id) })
            selection = selection.intersection(ids)
        } else {
            selection = []
        }
        let notes = p.map { p in p.comments.map { ($0, p.place(of: $0).range) } } ?? []
        comments = notes.filter { !$0.0.resolved }
        // Notes can be placed well after the last cut. Make them reachable even at a close zoom.
        lastNote = max(p?.markers.map(\.time).max() ?? .zero, notes.map { $0.1.start }.max() ?? .zero)
        // An edit by an agent in the middle of a drag: go on from the new state.
        if isCarrying { updatePlan() }
        relayoutRows()
        loadWaveforms()
        findFilms()
        needsDisplay = true
        // What lies under a mouse that stands still may be another clip now.
        hoverAgain()
    }

    /// Finds the files the clips' pictures are read from, off the main
    /// thread: a disk may be slow to answer.
    func findFilms() {
        guard let p = project, let owner else { filmFiles = [:]; return }
        if films.onNew == nil { films.onNew = { [weak self] in self?.needsDisplay = true } }
        let incoming = (drop ?? pendingOverwrite?.files)?.items.map(\.asset) ?? []
        let used = Set(p.tracks.filter { $0.kind != .audio }.flatMap { $0.clips.map(\.asset) } + incoming.map(\.id))
        let media = (p.media + incoming.filter { a in !p.media.contains { $0.id == a.id } }).filter { used.contains($0.id) && $0.info.video != nil && !$0.isHyperFrames }
        let package = owner.window?.representedURL, engine = owner.runtime.media
        finding?.cancel()
        finding = Task { [weak self] in
            let found: [EntityID: [(from: Double, to: Double, url: URL)]] = await Task.detached(priority: .utility) {
                var out: [EntityID: [(from: Double, to: Double, url: URL)]] = [:]
                for a in media {
                    if a.layer != nil {
                        guard let package else { continue }
                        let rate = max(1, a.info.video?.frameRate ?? 1)
                        out[a.id] = await engine.layers.pieces(a, in: p, package: package).compactMap { piece in
                            (piece.current ?? piece.stale).map { (Double(piece.from) / rate, Double(piece.to) / rate, $0) }
                        }
                    } else {
                        let path = a.here(package: package, small: true).path
                        if FileManager.default.fileExists(atPath: path) { out[a.id] = [(0, .infinity, URL(fileURLWithPath: path))] }
                    }
                }
                return out
            }.value
            guard let self, !Task.isCancelled else { return }
            filmFiles = found
            needsDisplay = true
        }
    }

    private var finding: Task<Void, Never>?

    func lookAgain() {
        diskChange += 1
        films.lookAgain()
        findFilms()
        loadWaveforms()
        needsDisplay = true
    }

    func loadWaveforms() {
        guard let p = project else { return }
        let used = Set(p.tracks.flatMap { $0.clips.map(\.asset) } + (drop?.items.map(\.asset.id) ?? [])), package = owner?.window?.representedURL
        for a in p.media where used.contains(a.id) && a.layer != nil && a.info.audio != nil { loadLayerSound(a, in: p) }
        for a in p.media where a.layer == nil && used.contains(a.id) && a.info.audio != nil && waveforms[a.id] == nil && !loading.contains(a.id) {
            loadWaveform(a, package: package)
        }
    }

    private func loadWaveform(_ a: MediaAsset, package: URL?) {
        loading.insert(a.id)
        let change = diskChange
        Task { [weak self] in
            let file = try? await MediaReads.files.run { a.here(package: package) }
            let e = try? await AnalysisTools.levels.envelope(for: file ?? a)
            guard let self else { return }
            loading.remove(a.id)
            if let e { waveforms[a.id] = e.rmsDB; needsDisplay = true }
            else if change != diskChange, let current = project?.media.first(where: { $0.id == a.id }) {
                // The disk changed while this id was still in loading. Retry once for that change.
                loadWaveform(current, package: owner?.window?.representedURL)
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

    /// Works out where the tracks are; `gliding` from where they are seen now.
    func relayoutRows(gliding now: CFTimeInterval? = nil) {
        let before = now == nil ? [] : rows
        rows = []
        guard let p = shown else { resize(); return }
        // Top layer first, as pictures stack; sound tracks below.
        var ordered = p.tracks.filter { $0.kind != .audio }.reversed() + p.tracks.filter { $0.kind == .audio }
        for kind in openLanes {
            let id = ids.track(kind)
            guard let i = ordered.firstIndex(where: { $0.id == id }) else {
                ordered.insert(Track(id: id, kind: kind, name: "New track"), at: kind == .audio ? ordered.count : 0)
                continue
            }
            if isCarrying { ordered[i].name = "New track" }
        }
        var y = rulerHeight + 4
        for t in ordered {
            let h = height(of: t)
            rows.append(Row(track: t, y: y, height: h))
            y += h + 3
        }
        if let now {
            for r in rows { if let was = before.first(where: { $0.track.id == r.track.id }), was.y != r.y { rowGlide.start(r.track.id, away: was.y - r.y + rowGlide.offset(r.track.id, now), now) } }
        }
        resize()
        placeTips()
    }

    /// The row where it is seen at `now`: tracks move over for a new one.
    func settled(_ r: Row, _ now: CFTimeInterval) -> Row {
        var r = r
        r.y += rowGlide.offset(r.track.id, now)
        return r
    }

    private var lastNote = Time.zero

    private func resize() {
        let duration = max(shown?.duration ?? .zero, owner?.planStrip.end ?? .zero).seconds
        let visible = scrollView?.contentSize ?? bounds.size
        let end = max(duration, lastNote.seconds)
        let width = max(visible.width, header + CGFloat(end + 10) * pps)
        let height = max(visible.height, (rows.last.map { $0.y + $0.height } ?? rulerHeight) + 20)
        setFrameSize(NSSize(width: width, height: height))
        owner?.planStrip.needsDisplay = true
    }

    // MARK: coordinates

    func x(_ t: Time) -> CGFloat { header + CGFloat(t.seconds) * pps }

    func time(atX x: CGFloat) -> Time {
        let rate = project?.settings.frameRate ?? .fps60
        return Time(seconds: max(0, Double((x - header) / pps))).snapped(to: rate)
    }

    /// The time at `x` on the project's frames, also left of 0 s: an edge
    /// can be pulled out past the start of the timeline.
    func freeTime(atX x: CGFloat) -> Time {
        Time(seconds: Double((x - header) / pps)).snapped(to: project?.settings.frameRate ?? .fps60)
    }

    private func stripRect(for t: Time) -> NSRect { NSRect(x: x(t) - 14, y: 0, width: 28, height: bounds.height) }

    func row(atY y: CGFloat) -> Row? { rows.first { y >= $0.y && y < $0.y + $0.height } }

    func clipRect(_ c: Clip, in r: Row) -> NSRect {
        NSRect(x: x(c.start), y: r.y + 2, width: max(1, CGFloat(c.duration.seconds) * pps), height: r.height - 4)
    }

    /// The clip edge the pointer can take hold of at `p`; the blade takes none. The zone reaches a
    /// little outside the clip where there is nothing, and shrinks on short
    /// clips so their middle can still be grabbed.
    func edge(at p: CGPoint) -> (Row, Clip, TrimClip.Edge)? {
        guard tool == .select, p.y >= rulerBottom, p.x >= visibleRect.minX + header, let r = row(atY: p.y), !r.track.locked else { return nil }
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

    func hit(_ p: CGPoint) -> (Row, Clip)? {
        // The track names cover the left of the visible area.
        guard p.y >= rulerBottom, let r = row(atY: p.y), p.x >= visibleRect.minX + header else { return nil }
        let t = Time(seconds: Double((p.x - header) / pps))
        guard let i = r.track.clipIndex(containing: t) else { return nil }
        return (r, r.track.clips[i])
    }

    // MARK: zoom and scrolling

    func zoom(by factor: CGFloat, anchorX: CGFloat? = nil) {
        guard let sv = scrollView else { return }
        let anchor = anchorX ?? zoomAnchor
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
        // From the top, or as far down as it takes to have the main track in view.
        let main = rows.first { $0.track.kind == .main }, low = main.map { $0.y + $0.height + 4 } ?? 0
        sv.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, low - sv.contentView.bounds.height), max(0, bounds.height - sv.contentView.bounds.height))))
        sv.reflectScrolledClipView(sv.contentView)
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

    /// The same after an edit that took the playhead along: it is in view
    /// too, with as much of what lies before it as fits.
    func reveal(_ ids: Set<EntityID>, upTo t: Time) {
        reveal(ids)
        guard let sv = scrollView else { return }
        let seen = sv.contentView.bounds, end = x(t)
        guard end > seen.maxX - 24 || end < seen.minX + header else { return }
        // Forward no further than it takes: what was pasted before stays in sight.
        let least = end - seen.width + 60
        let first = rows.flatMap { r in r.track.clips.filter { ids.contains($0.id) }.map { clipRect($0, in: r).minX } }.min() ?? end
        sv.contentView.scroll(to: NSPoint(x: max(0, end > seen.midX ? least : max(first - header - 40, least)), y: seen.origin.y))
        sv.reflectScrolledClipView(sv.contentView)
    }

    /// The part of the timeline in view.
    var visibleTimes: (start: Time, end: Time) {
        let v = visibleRect
        return (time(atX: v.minX + header), time(atX: v.maxX))
    }

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) {
            let dy = e.scrollingDeltaY
            guard dy != 0 else { return }
            let factor = e.hasPreciseScrollingDeltas ? exp(dy * 0.012) : (dy > 0 ? 1.1 : 1 / 1.1)
            zoom(by: factor, anchorX: convert(e.locationInWindow, from: nil).x)
        } else if e.modifierFlags.contains(.option), headerCursor(at: convert(e.locationInWindow, from: nil)) != nil {
            if e.scrollingDeltaY != 0 { scaleHeights(by: exp(Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.006 : 0.05))) }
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
        if p.y < rulerBottom, p.x < visibleRect.minX + header { return }
        // Inspect the proposed cut without starting an edit or replacing its plan.
        if pendingOverwrite != nil, p.y < rulerBottom {
            scrubbedFrom = playhead
            downPoint = p
            dragStarted = false
            drag = .scrub
            scrub(to: p.x)
            return
        }
        cancelOverwrite(explain: true)
        dragPoint = p
        downPoint = p
        downInWindow = e.locationInWindow
        mouseInWindow = e.locationInWindow
        dragStarted = false
        drag = nil
        if p.y >= rulerBottom, p.x < visibleRect.minX + header { return pressHeader(at: p, e) }
        endDrag()
        modifiers = e.modifierFlags
        if tool == .blade, p.y >= rulerBottom, hit(p) != nil { return cut(at: p) }
        beginDrag()
        (scrubbedFrom, markedBefore) = (playhead, markedRange)
        let fine = FineMove(e.modifierFlags)
        // A key of the selected clip: the playhead goes there, and nothing is picked up.
        if let t = keyframe(at: p) { return go(to: t) }
        let shape = soundHandle(at: p), edge = shape?.fade == nil ? edge(at: p) : nil
        if let (r, c) = edge.map({ ($0.0, $0.1) }) ?? (p.y >= rulerBottom ? hit(p) : nil) {
            if fine == nil, e.modifierFlags.contains(.shift) {
                if selection.contains(c.id) { selection.remove(c.id); needsDisplay = true; return }
                selection.insert(c.id)
            } else if !selection.contains(c.id) {
                selection = [c.id]
            }
            if let (_, _, side) = edge {
                drag = .trim(clip: c.id, edge: side, grab: p.x - x(side == .start ? c.start : c.end))
            } else if let fine {
                if r.track.locked { owner?.show("\(r.track.name) is locked") } else { drag = fine == .slip ? .slip(clip: c.id) : .slide(clip: c.id) }
            } else if let shape {
                drag = shape.fade.map { .fade(clip: c.id, edge: $0, grab: shape.grab) } ?? .volume(clip: c.id)
            } else if !r.track.locked {
                drag = .move(clip: c.id, grab: p.x - x(c.start))
                (copying, optionCopies) = (e.modifierFlags.contains(.option), e.modifierFlags.contains(.option))
                if copying { NSCursor.dragCopy.set() }
            }
        } else if p.y >= rulerBottom {
            // A click there is told from a box when the mouse comes up.
            drag = .box(from: p, kept: e.modifierFlags.contains(.shift) ? selection : [])
        } else if e.modifierFlags.contains(.option) {
            drag = .mark(from: time(atX: p.x))
        } else if let m = markedRange, let edge = markEdge(at: p) {
            drag = .markEdge(other: edge == .start ? m.end : m.start, grab: p.x - x(edge == .start ? m.start : m.end))
        } else {
            // The ruler only moves the playhead: what is picked stays picked.
            if let c = comment(at: p) {
                scrub(to: x(c.range.start))
                owner?.showComment(c.comment.id)
                return needsDisplay = true
            }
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

    /// A drag of its own: a new count, and new ids for what it makes.
    func beginDrag() {
        cancelOverwrite(explain: true)
        dragCount += 1
        (copying, optionCopies) = (false, false)
        ids = Landing.IDs()
    }

    override func mouseDragged(with e: NSEvent) {
        guard drag != nil else { return }
        mouseInWindow = e.locationInWindow
        modifiers = e.modifierFlags
        followMouse()
        // Held still at the edge of the view, the timeline goes on scrolling.
        if dragStarted { startTicking() }
    }

    func followMouse() {
        guard let mouseInWindow else { return }
        dragPoint = convert(mouseInWindow, from: nil)
        if drag != nil, !dragStarted, hypot(dragPoint.x - downPoint.x, dragPoint.y - downPoint.y) >= dragThreshold {
            dragStarted = true
            // Sideways it is the clip that is taken, not its volume.
            if case .volume(let id) = drag, abs(dragPoint.x - downPoint.x) > abs(dragPoint.y - downPoint.y), let c = clip(id) { drag = .move(clip: id, grab: downPoint.x - x(c.start)) }
            if case .move = drag, !copying { NSCursor.closedHand.set() }
            // What changes is looked at with the film standing. Played on with the clip in the hand, it runs.
            if let p = project, let id = drag?.framed, let (t, _) = try? p.locate(clip: id), p.tracks[t].kind != .audio, owner?.runtime.player.isPlaying == true {
                owner?.runtime.player.pause()
            }
        }
        switch drag {
        case .scrub: followScrub()
        case .mark(let from) where dragStarted:
            let t = snapped(time(atX: dragPoint.x), excluding: [], marks: false).time
            markedRange = t == from ? nil : (Time.min(from, t), Time.max(from, t))
        case .markEdge(let other, let grab): if dragStarted { followMark(other, grab) }
        case .move, .trim, .marker, .volume, .fade, .slip, .slide, .track: if dragStarted { updatePlan() }
        case .height(let id, let from): if dragStarted { followHeight(id, from: from) }
        case .mark: break
        case .box(let from, let kept): if dragStarted { followBox(from, kept) }
        case nil: if drop != nil { updatePlan() }
        }
        needsDisplay = true
    }

    /// Keys pressed or let go while something is held change what it does.
    override func flagsChanged(with e: NSEvent) {
        super.flagsChanged(with: e)
        guard drag != nil, dragStarted else { return hoverAgain(e.modifierFlags) }
        switch drag {
        case .scrub:
            modifiers = e.modifierFlags
            followScrub()
        case .trim, .move, .marker, .volume, .fade, .slide:
            modifiers = e.modifierFlags
            updatePlan()
            needsDisplay = true
        default: break
        }
    }

    /// Snapping or what a drop does was changed, perhaps in the middle of a drag.
    func settingsChanged() {
        needsDisplay = true
        if isCarrying { updatePlan() } else { relayoutRows() }
    }

    /// Escape: the drag never happened. False when there was none.
    func cancelDrag() -> Bool {
        guard drag != nil, dragStarted else { return putBladeAway() }
        switch drag {
        case nil: return false
        case .scrub: scrub(to: x(scrubbedFrom))
        case .mark, .markEdge: markedRange = markedBefore
        case .height: resizing = nil
        case .move, .trim, .marker, .box, .volume, .fade, .slip, .slide, .track: break
        }
        let last = mouseInWindow
        dropDrag()
        if let last, visibleRect.contains(convert(last, from: nil)) { hovering = last; hoverAgain() }
        else { NSCursor.arrow.set() }
        owner?.dropPair()
        return true
    }

    /// The timeline goes out of sight: whatever is held goes back, also what was only just taken
    /// hold of, so that letting go changes nothing nobody sees.
    /// The blade shows nothing in the picture any more; one that was chosen is still there later.
    func putBack() {
        owner?.planStrip.cancelCard()
        cancelOverwrite(explain: true)
        if drag != nil {
            if dragStarted { _ = cancelDrag() } else { dropDrag() }
        }
        cancelDrop()
        owner?.dropPair()
        lookedAway()
        NSCursor.arrow.set()
    }

    private func dropDrag() {
        drag = nil
        endDrag()
    }

    func endDrag() {
        mouseInWindow = nil
        openLanes = []
        boxed = nil
        // What was moved goes back, or is where it belongs by now.
        show(nil, glides: true)
        owner?.endTimelineFrame()
        owner?.dragSettingsChanged()
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let d = drag else { return }
        // Over what is under the mouse now, once this is done.
        if visibleRect.contains(convert(e.locationInWindow, from: nil)) {
            hovering = e.locationInWindow
            DispatchQueue.main.async { [weak self] in self?.hoverAgain() }
        } else { NSCursor.arrow.set() }
        if dragStarted, case .scrub = d {} else if dragStarted, let last = mouseInWindow, last != e.locationInWindow {
            mouseInWindow = e.locationInWindow
            modifiers = e.modifierFlags
            followMouse()
        }
        drag = nil
        if case .scrub = d, pendingOverwrite != nil { mouseInWindow = nil; return }
        if case .height = d { keepHeights() }
        if case .box = d { return endBox(adding: e.modifierFlags.contains(.shift)) }
        if !dragStarted, let id = d.clip, !e.modifierFlags.contains(.shift) {
            if case .volume = d, e.clickCount == 2 { return resetVolume(of: id) }
            selection = [id]
            if e.clickCount == 2 { owner?.showControls() }
        }
        guard dragStarted, let plan, !plan.commands.isEmpty, let owner else { return endDrag() }
        mouseInWindow = nil
        // The result stays on screen until the project has it.
        openLanes = []
        if case .move = d { show(plan.landed, glides: true) }
        needsDisplay = true
        let count = dragCount, session = owner.openSession, made = copying
        owner.start { [self] in
            let done = await owner.perform(plan.commands, in: session)
            if dragCount == count { endDrag() }
            if done, made { select(plan.clips.sorted()) }
        }
    }

    // MARK: what a drag does

    /// Works out the edit for where the mouse is now, on the project as it is now.
    func updatePlan() {
        guard let p = project else { plan = nil; return }
        let caught = plan?.snappedTo
        switch drag {
        case .trim(let id, let edge, let grab): show(trimPlan(id, edge, grab, p), glides: false)
        case .move(let id, let grab): show(movePlan(id, grab, p), glides: true)
        case .marker(let id, let grab): show(markerPlan(id, grab, p), glides: false)
        case .volume(let id): show(volumePlan(id, p), glides: false)
        case .fade(let id, let edge, let grab): show(fadePlan(id, edge, grab, p), glides: false)
        case nil where drop != nil: show(dropPlan(p), glides: true)
        case .slip(let id): show(slipPlan(id, p), glides: false)
        case .slide(let id): show(slidePlan(id, p), glides: false)
        case .track(let id, let grab): show(trackPlan(id, grab, p), glides: true)
        case .scrub, .mark, .markEdge, .box, .height, nil: return
        }
        if plan == nil { return dropDrag() }   // the clip is gone
        tickIfCaught(caught)
        owner?.dragSettingsChanged(updating: false)
    }

    /// A marker takes the clips anchored to it along.
    private func markerPlan(_ id: EntityID, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let m = p.markers.first(where: { $0.id == id }) else { return nil }
        let along = Set(p.tracks.flatMap(\.clips).filter { $0.anchor == id }.map(\.id))
        let (t, caught) = snapped(time(atX: dragPoint.x - grab), excluding: along, marker: id)
        var out = Plan(project: p, clips: along)
        if t != m.time {
            if let done = applied([SetMarker(id: id, time: t)], to: p) { (out.commands, out.project) = done } else { out.limited = true }
        }
        out.snappedTo = caught
        out.label = out.limited ? "no room for the clips that move with it" : MainWindowController.format(t) + (along.isEmpty ? "" : "  with \(along.count) clip\(along.count == 1 ? "" : "s")")
        return out
    }

    // MARK: cursors

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas where a.owner === self { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) {
        guard drag == nil else { return }
        hovering = e.locationInWindow
        hoverAgain(e.modifierFlags)
    }

    override func mouseExited(with e: NSEvent) {
        hovering = nil
        guard drag == nil else { return }
        hoverAgain()
        NSCursor.arrow.set()
    }

    private var scrubTask: Task<Void, Never>?
    func scrub(to px: CGFloat) { go(to: time(atX: px)) }

    /// The playhead goes to `t` at once, the player as soon as it can.
    func go(to t: Time) {
        playhead = t
        pendingSeek = t
        owner?.updateTransformFrame()
        scrubTask?.cancel()
        scrubTask = Task { [weak self] in
            await self?.owner?.runTool("player.seek", .object(["time": .number(t.seconds)]))
            // An older one may have gone to the same time, and ends while the newer one is on its way.
            if !Task.isCancelled { self?.pendingSeek = nil }
        }
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        Theme.pane.setFill()
        dirty.fill()
        guard let p = shown else { return }
        let visible = visibleRect
        let t0 = Time(seconds: max(0, Double((dirty.minX - header) / pps)))
        let t1 = Time(seconds: max(0, Double((dirty.maxX - header) / pps)) + 1)
        // Only a drawing of everything on screen says which pictures are needed.
        let whole = dirty.contains(visible)
        if whole { films.begin() }

        unheard = Set(p.tracks.filter { !p.hears($0) }.map(\.id))
        let now = CACurrentMediaTime(), reach = Time(seconds: clipGlide.reach)
        let rows = rowGlide.isMoving ? rows.map { settled($0, now) } : rows
        for r in rows where NSRect(x: dirty.minX, y: r.y, width: dirty.width, height: r.height).intersects(dirty) {
            if r.track.id == ids.overlay || r.track.id == ids.sound, isCarrying {
                drawNewLane(r)
            } else {
                Theme.raised.withAlphaComponent(r.track.kind == .main ? 0.85 : 0.5).setFill()
                NSRect(x: dirty.minX, y: r.y, width: dirty.width, height: r.height).fill()
            }
            // An edge being trimmed stays under the mouse; what follows it is drawn with it.
            let shift = plan?.shift.flatMap { s in r.track.clips.firstIndex { $0.id == s.from }.map { (from: $0, by: s.by) } }
            var i = r.track.firstClipIndex(endingAfter: Time.max(.zero, t0 - (plan?.shift?.by ?? .zero) - reach))
            var held: [Clip] = []
            while i < r.track.clips.count, r.track.clips[i].start < t1 + reach {
                var c = r.track.clips[i]
                if shift.map({ i >= $0.from }) ?? drawnLater(c), let by = plan?.shift?.by { c.start = c.start + by }
                i += 1
                if carried?.contains(c.id) == true { held.append(c) } else { drawClip(c, in: r, project: p, dirty: dirty, alpha: faded(r.track), away: clipGlide.offset(c.id, now)) }
            }
            // What goes looks out over what takes its place.
            let losses = plan?.losses.filter { $0.track == r.track.id } ?? []
            for l in losses { drawLoss(l, in: r, project: p) }
            // What is held lies over its neighbors.
            for c in held {
                var rect = clipRect(c, in: r).offsetBy(dx: CGFloat(clipGlide.offset(c.id, now)) * pps, dy: 0)
                if losses.contains(where: { $0.part.start < c.end && $0.part.end > c.start }) { (rect.origin.y, rect.size.height) = (rect.minY + lossHeight(r), rect.height - lossHeight(r)) }
                drawClip(c, in: r, project: p, dirty: dirty, held: true, at: rect)
            }
        }
        if p.tracks.allSatisfy(\.clips.isEmpty) { drawEmpty() }
        drawHand(now, dirty)
        drawRuler(dirty)
        drawLane(dirty, project: withMarkersDrawn(p))
        if let l = loop {
            let end = Time.min(l.end, Time.max(p.duration, l.start))
            Theme.you.setFill()
            NSBezierPath(roundedRect: NSRect(x: x(l.start), y: timesBottom - 3, width: x(end) - x(l.start), height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        }
        drawMarks()
        // Track names stay at the left edge while scrolling.
        Theme.pane.setFill()
        NSRect(x: visible.minX, y: dirty.minY, width: header, height: dirty.height).intersection(dirty).fill()
        Theme.line.setFill()
        NSRect(x: dirty.minX, y: rulerBottom - 1, width: dirty.width, height: 1).fill()
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: visible.minX, y: rulerBottom, width: visible.width, height: max(0, visible.height - rulerHeight)).clip()
        for r in rows where NSRect(x: visible.minX, y: r.y, width: header, height: r.height + 3).intersects(dirty) { drawHeader(r) }
        NSGraphicsContext.restoreGraphicsState()
        drawGap()
        drawPlan()
        drawPlayhead()
        drawAim()
        drawBox()
        // Nothing runs through what is to be read.
        drawLabel()
        if whole { films.end() }
    }

    private func faded(_ t: Track) -> CGFloat { t.hidden || t.kind == .audio && unheard.contains(t.id) ? 0.4 : 1 }

    /// The clips of a move or a drop, while and just after they are held.
    private var carried: Set<EntityID>? { plan?.lifted == true ? plan?.clips : nil }

    /// The playhead is yours: amber, and lit while the film runs.
    private func drawPlayhead() {
        let px = x(playhead).rounded()
        guard px >= visibleRect.minX + header - 1 else { return }
        if playing, !Accessibility.reduceMotion, let glow = NSGradient(colors: [Theme.you.withAlphaComponent(0), Theme.you.withAlphaComponent(0.3), Theme.you.withAlphaComponent(0)]) {
            glow.draw(in: NSRect(x: px - 11, y: rulerBottom, width: 22, height: bounds.height - rulerBottom), angle: 0)
        }
        NSColor.black.withAlphaComponent(0.35).setFill()
        NSRect(x: px - 2, y: rulerBottom, width: 4, height: bounds.height - rulerBottom).fill()
        Theme.you.setFill()
        NSRect(x: px - 1, y: rulerTop + 12, width: 2, height: bounds.height - rulerTop - 12).fill()
        let top = NSBezierPath()
        top.appendRoundedRect(NSRect(x: px - 6, y: rulerTop + 3, width: 12, height: 11), xRadius: 3.5, yRadius: 3.5)
        top.move(to: NSPoint(x: px - 5.5, y: rulerTop + 11))
        top.line(to: NSPoint(x: px, y: rulerTop + 19))
        top.line(to: NSPoint(x: px + 5.5, y: rulerTop + 11))
        top.close()
        top.fill()
    }

    /// An empty timeline says what to do with it.
    private func drawEmpty() {
        guard let r = rows.first(where: { $0.track.kind == .main }) else { return }
        let lane = NSRect(x: visibleRect.minX + header + 6, y: r.y + 6, width: visibleRect.width - header - 18, height: r.height - 12)
        let shape = NSBezierPath(roundedRect: lane, xRadius: 9, yRadius: 9)
        shape.setLineDash([5, 4], count: 2, phase: 0)
        shape.lineWidth = 1.5
        Theme.controlHover.setStroke()
        shape.stroke()
        let importKey = (NSApp.delegate as? AppDelegate)?.menuItem(for: #selector(AppDelegate.importMedia(_:))).flatMap(KeyChord.glyphs)
        let s = NSAttributedString(string: "Drop footage here, or \(importKey.map { "press \($0)" } ?? "use File › Import Media") to choose some", attributes: [.foregroundColor: Theme.quiet, .font: Theme.font(13, .medium)])
        s.draw(at: NSPoint(x: lane.midX - s.size().width / 2, y: lane.midY - s.size().height / 2))
    }

    /// `away` seconds from its place while it glides there; `at` a place of its
    /// own. While clips are held only their landing place, `held`, is lit.
    func drawClip(_ c: Clip, in r: Row, project p: Project, dirty: NSRect, alpha: CGFloat = 1, away: Double = 0, held: Bool = false, at place: NSRect? = nil) {
        let slot = place ?? clipRect(c, in: r).offsetBy(dx: CGFloat(away) * pps, dy: 0)
        // A hair of the lane between neighbors, so every cut can be seen.
        let rect = slot.width > 6 ? NSRect(x: slot.minX + 0.5, y: slot.minY, width: slot.width - 1, height: slot.height) : slot
        guard rect.maxX > dirty.minX - 2, rect.minX < dirty.maxX + 2 else { return }
        if alpha < 1 {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setAlpha(alpha)
        }
        defer { if alpha < 1 { NSGraphicsContext.restoreGraphicsState() } }
        let asset = try? p.asset(c.asset), hf = asset?.isHyperFrames == true, sound = r.track.kind == .audio
        let made = !sound && (hf || asset?.layer != nil)
        let (base, light) = sound ? (Theme.sound, Theme.soundLight) : made ? (Theme.layer, Theme.layerLight) : (Theme.footage, Theme.footageLight)
        let radius = min(7, rect.width / 3), path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let picked = held || carried == nil && (boxed ?? selection).contains(c.id), agent = carried == nil && highlight.contains(c.id)

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        base.setFill()
        rect.fill()
        if !sound, let asset {
            let body = NSRect(x: rect.minX, y: rect.minY + nameHeight, width: rect.width, height: rect.height - nameHeight)
            if !(made && drawLayerBody(asset, in: p, rect: body)), rect.width > 8 {
                drawFilm(c, asset, in: body, dirty: dirty, made: made)
            }
        }
        drawWaveform(c, in: rect, sound: sound, light, heard: sound || !unheard.contains(r.track.id))
        let silent = c.muted && asset?.info.audio != nil
        if asset?.info.audio != nil { drawFades(c, in: soundArea(rect, sound: sound), light) }
        if silent, sound {
            Theme.pane.withAlphaComponent(0.5).setFill()
            rect.fill()
        }
        let trouble = asset.map { drawLayerState(layerStates[$0.id], in: rect) } ?? nil
        if picked || agent {
            (picked ? Theme.you : Theme.agent).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: nameHeight).fill()
        }
        if r.track.locked {
            Theme.pane.withAlphaComponent(0.45).setFill()
            rect.fill()
        }
        if rect.width > 26 {
            let ink = picked || agent ? Theme.onYou : light
            let file = asset?.name ?? c.asset.raw, name = asset?.layer == nil && !hf ? (file as NSString).deletingPathExtension : file
            let text = NSMutableAttributedString(string: (trouble.map { "\($0) · " } ?? "") + name, attributes: [.foregroundColor: ink, .font: Theme.font(10.5, .medium)])
            if abs(c.speed - 1) > 0.001 {
                text.insert(NSAttributedString(string: "\(EffectsInspectorView.format(c.speed))×  ", attributes: [.foregroundColor: ink, .font: Theme.digits(10, .bold)]), at: 0)
            }
            // The name stays in sight while a long clip scrolls past the edge.
            var left = max(rect.minX, min(visibleRect.minX + header, rect.maxX - 60)) + 7
            if silent { left += drawMute(at: NSPoint(x: left, y: rect.minY + nameHeight / 2), ink) }
            text.draw(with: NSRect(x: left, y: rect.minY + 1.5, width: max(0, rect.maxX - left - 5), height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        NSGraphicsContext.restoreGraphicsState()

        // An agent's clips keep their name strip; the ring is a moment's (`AgentPresence`).
        if picked {
            let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: max(0, radius - 1), yRadius: max(0, radius - 1))
            Theme.you.setStroke()
            ring.lineWidth = 2
            ring.stroke()
        }
        if (picked || hoveredClip == c.id), rect.width > 40, !r.track.locked, carried == nil, boxed == nil, tool == .select {
            drawHandles(rect, picked ? Theme.you : .white)
            if asset?.info.audio != nil { drawSoundHandles(c, in: rect, sound: sound) }
        }
        if picked, carried == nil { drawKeyframes(c, in: rect) }
    }

    /// The ends of a clip, where it is trimmed.
    private func drawHandles(_ rect: NSRect, _ color: NSColor) {
        let h = min(22, (rect.height - nameHeight) * 0.5), y = rect.minY + nameHeight + (rect.height - nameHeight - h) / 2
        for x in [rect.minX + 4, rect.maxX - 7] {
            NSColor.black.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: NSRect(x: x - 1, y: y - 1, width: 5, height: h + 2), xRadius: 2.5, yRadius: 2.5).fill()
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 3, height: h), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    /// The clip's own pictures, side by side. Every one stays with its moment
    /// when an edge moves.
    private func drawFilm(_ c: Clip, _ a: MediaAsset, in rect: NSRect, dirty: NSRect, made: Bool) {
        guard let files = filmFiles[a.id], !files.isEmpty, let context = NSGraphicsContext.current?.cgContext, rect.height > 8 else {
            if made, rect.width > 30, let i = Theme.symbol(Self.symbol(a), 13, Theme.layerLight.withAlphaComponent(0.7)) {
                i.draw(in: NSRect(x: rect.minX + 8, y: rect.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return
        }
        let still = a.isImage || a.layer?.output == .still, video = a.info.video
        let shape = films.aspect(files[0].url) ?? CGFloat(video?.width ?? 16) / CGFloat(max(1, video?.height ?? 9))
        let w = min(rect.height * 8, max(12, (rect.height * shape).rounded())), seconds = Double(w / pps) * c.speed, level = Filmstrips.level(seconds)
        let seen = rect.intersection(dirty).intersection(visibleRect)
        guard seen.width > 0 else { return }
        // Counted from the start of the file, not of the clip: trimming the
        // start uncovers or hides pictures and never slides them.
        let zero = rect.minX - CGFloat(c.sourceStart.seconds / c.speed) * pps
        var k = ((seen.minX - zero) / w).rounded(.down)
        context.interpolationQuality = .medium
        while zero + k * w < seen.maxX {
            let t = max(c.sourceStart.seconds, (Double(k) + 0.5) * seconds)
            if let file = files.first(where: { t >= $0.from && t < $0.to }) ?? files.last, let i = films.picture(file.url, at: max(0, t - file.from), level: level, still: still) {
                let tile = NSRect(x: zero + k * w, y: rect.minY, width: w, height: rect.height)
                // Cut to fill the tile, upright in a view that counts down.
                let part = films.part(file.url), own = CGFloat(i.width) * part.width / max(1, CGFloat(i.height) * part.height), wide = own > w / rect.height
                // Footage fills its tile; a layer is shown whole.
                let shown = wide != made ? NSSize(width: rect.height * own, height: rect.height) : NSSize(width: w, height: w / own)
                let fit = NSSize(width: shown.width / part.width, height: shown.height / part.height)
                context.saveGState()
                context.clip(to: tile)
                context.translateBy(x: tile.midX, y: tile.midY)
                context.scaleBy(x: 1, y: -1)
                context.draw(i, in: CGRect(x: -fit.width * part.midX, y: -fit.height * (1 - part.midY), width: fit.width, height: fit.height))
                context.restoreGState()
            }
            k += 1
        }
    }

    private static func symbol(_ a: MediaAsset) -> String {
        guard let l = a.layer else { return "sparkles.rectangle.stack" }
        return l.isNative ? (l.params.contains { $0.name == "font" } ? "textformat" : "square.on.circle") : "curlybraces"
    }

    /// A layer whose render is not ready: a bar that fills while it renders,
    /// stripes when it failed or may not run. Returns the word for it.
    private func drawLayerState(_ s: LayerHost.State?, in rect: NSRect) -> String? {
        let word: String, color: NSColor
        switch s {
        case nil, .ready: return nil
        case .rendering(let f):
            NSColor(white: 0, alpha: 0.45).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 8, y: rect.maxY - 9, width: max(0, rect.width - 16), height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            Theme.layerLight.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 8, y: rect.maxY - 9, width: max(0, rect.width - 16) * max(0.04, f), height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            return "Rendering \(Int(f * 100))%"
        case .failed: (word, color) = ("Failed", Theme.wrong)
        case .notAllowed: (word, color) = ("Not allowed yet", Theme.you)
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
        color.withAlphaComponent(0.4).setStroke()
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
    private func drawWaveform(_ c: Clip, in rect: NSRect, sound: Bool, _ light: NSColor, heard: Bool) {
        guard let db = waveforms[c.asset], !db.isEmpty else { return }
        let visible = rect.intersection(visibleRect).insetBy(dx: 0, dy: 0)
        guard visible.width > 1 else { return }
        let bar: CGFloat = 2, gap: CGFloat = 1
        let area = soundArea(rect, sound: sound), body = NSRect(x: rect.minX, y: rect.minY + nameHeight, width: rect.width, height: rect.height - nameHeight)
        guard area.height > 2 else { return }
        let hop = 0.01
        if !sound, body.height > 20 {
            // The pictures go dark behind their sound.
            NSGradient(starting: .black.withAlphaComponent(0), ending: .black.withAlphaComponent(0.6))?.draw(in: NSRect(x: visible.minX, y: area.minY - 6, width: visible.width, height: body.maxY - area.minY + 6), angle: 90)
        }
        light.withAlphaComponent(c.muted || !heard ? 0.3 : sound ? 0.85 : 0.9).setFill()
        let gain = Float(c.gainDB), fades = c.fadeIn > .zero || c.fadeOut > .zero
        let path = NSBezierPath()
        var x = rect.minX + floor((visible.minX - rect.minX) / (bar + gap)) * (bar + gap)
        while x < visible.maxX {
            let t0 = c.sourceStart.seconds + Double((x - rect.minX) / pps) * c.speed
            let t1 = t0 + Double((bar + gap) / pps) * c.speed
            let i0 = max(0, Int(t0 / hop)), i1 = min(db.count, max(i0 + 1, Int(ceil(t1 / hop))))
            if i0 < db.count {
                var level = (db[i0..<i1].max() ?? -120) + gain
                if fades { level += fadeLevel(c, at: Double((x - rect.minX) / pps)) }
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

    /// The x of a timeline time in this view.
    func xPosition(_ t: Time) -> CGFloat { x(t) }

    private func rename(_ m: Marker) { beginInlineRename(of: m) }
    func rename(_ t: Track) { beginInlineRename(of: t) }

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
        let marks = markers(at: p)
        for mk in marks {
            // Two on one frame: each under its own name.
            if marks.count > 1 { m.addItem(.sectionHeader(title: mk.name.isEmpty ? "Marker" : mk.name)) }
            item("Go to Marker", #selector(menuGoToMarker(_:)), mk.id.raw)
            item("Rename…", #selector(menuRenameMarker(_:)), mk.id.raw)
            if !selection.isEmpty { item("Move Selected Clips With It", #selector(menuAnchor(_:)), mk.id.raw) }
            item("Remove Marker", #selector(menuRemoveMarker(_:)), mk.id.raw)
        }
        if !marks.isEmpty { return m }
        if p.y < rulerBottom {
            item("Add Marker Here", #selector(menuAddMarker(_:)))
            item("Comment Here…", #selector(menuComment(_:)))
            m.addItem(.separator())
            item("Mark In Here", #selector(menuMark(_:)), "in")
            item("Mark Out Here", #selector(menuMark(_:)), "out")
            if markedRange != nil { item("Clear Marks", #selector(menuMark(_:)), "clear") }
            return m
        }
        if p.x < visibleRect.minX + header, let r = row(atY: p.y) {
            let t = r.track
            item("Rename…", #selector(menuRenameTrack(_:)), t.id.raw)
            for f in Self.flags(t) { item(Self.word(f, t), #selector(menuToggleTrack(_:)), "\(t.id.raw)|\(f.rawValue)") }
            m.addItem(.separator())
            if t.kind != .main {
                for (name, up) in [("Move Up", true), ("Move Down", false)] where project?.trackIndex(t.id, up: up) != nil {
                    item(name, #selector(menuMoveTrack(_:)), "\(t.id.raw)|\(up ? "up" : "down")")
                }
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
            item("Cut", #selector(menuBinding(_:)), "cut")
            item("Copy", #selector(menuBinding(_:)), "copy")
            item("Duplicate", #selector(menuBinding(_:)), "duplicate")
            item("Delete", #selector(menuBinding(_:)), "delete")
            if let a = try? project?.asset(c.asset), a.layer?.isNative == false { item("Edit Code…", #selector(menuEditCode(_:)), a.id.raw) }
            m.addItem(.separator())
            item("Comment…", #selector(menuComment(_:)), c.id.raw)
            if let cards = project?.plan.filter({ $0.suggested == nil }), !cards.isEmpty {
                let sub = NSMenu(), top = NSMenuItem(title: "Attach to Shot", action: nil, keyEquivalent: "")
                // What the menu was opened for, whatever is open or selected when it is chosen.
                let session = owner?.openSession, film = owner?.film, clips = JSONValue.array(selection.sorted().map { .string($0.raw) })
                let mine = project?.cardsByClip()[c.id]
                for (i, card) in cards.enumerated() {
                    let e = ShotAction("\(i + 1)  \(card.what)") { [weak self] in
                        guard let session else { return }
                        self?.owner?.start(for: film) { _ = await self?.owner?.callTool("plan.attach", in: session, .object(["card": .string(card.id.raw), "clips": clips])) }
                    }
                    e.state = card.id == mine ? .on : .off
                    sub.addItem(e)
                }
                top.submenu = sub
                m.addItem(top)
            }
            m.addItem(.separator())
            owner?.addGradeItems(to: m)
            m.addItem(.separator())
            if (try? project?.asset(c.asset))?.info.audio != nil { item(c.muted ? "Unmute" : "Mute", #selector(menuBinding(_:)), c.muted ? "unmute" : "mute") }
            item("Extract Audio", #selector(menuBinding(_:)), "extractAudio")
            item("Freeze Frame at Playhead", #selector(menuBinding(_:)), "freeze")
            if abs(c.speed - 1) > 0.001 { item("Normal Speed", #selector(menuBinding(_:)), "speed1") }
            addReveal(c, to: m)
            return m
        }
        if let g = gap(at: p) {
            select([])
            gapPicked = g
            item("Close This Gap", #selector(menuCloseGap(_:)))
            m.addItem(.separator())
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
        let ids = JSONValue.array(selection.sorted().map { .string($0.raw) })
        owner?.start { [weak owner] in await owner?.runTool("clip.setAnchor", .object(["ids": ids, "marker": .string(id)])) }
    }
    @objc private func menuRemoveMarker(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        owner?.start { [weak owner] in await owner?.runTool("marker.remove", .object(["ids": .array([.string(id)])])) }
    }
    @objc private func menuAddMarker(_ i: NSMenuItem) {
        let t = time(atX: menuPoint.x)
        owner?.start { [weak owner] in await owner?.runTool("marker.add", .object(["time": .number(t.seconds)])) }
    }
    @objc private func menuMark(_ i: NSMenuItem) {
        guard let what = i.representedObject as? String else { return }
        let args: [String: JSONValue] = what == "clear" ? ["clear": .bool(true)] : [what: .number(time(atX: menuPoint.x).seconds)]
        Task { await owner?.runTool("ui.mark", .object(args)) }
    }
    @objc private func menuComment(_ i: NSMenuItem) {
        owner?.askForComment(at: time(atX: menuPoint.x), clip: (i.representedObject as? String).map { EntityID($0) })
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
        guard let (id, dir) = split(i.representedObject), let to = project?.trackIndex(id, up: dir == "up") else { return }
        owner?.start { [weak owner] in await owner?.runTool("track.reorder", .object(["id": .string(id.raw), "index": .number(Double(to))])) }
    }
    @objc private func menuAddTrack(_ i: NSMenuItem) {
        guard let kind = i.representedObject as? String else { return }
        owner?.start { [weak owner] in await owner?.runTool("track.add", .object(["kind": .string(kind)])) }
    }
    @objc private func menuCloseGaps(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        owner?.start { [weak owner] in await owner?.runTool("timeline.closeGaps", .object(["track": .string(id)])) }
    }
    @objc private func menuRemoveTrack(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let t = project?.tracks.first(where: { $0.id.raw == id }) else { return }
        owner?.start { [self] in
            // Asked again when an agent changed its clips while the question was up.
            var asked = Set<EntityID>(), now = t
            while Set(now.clips.map(\.id)) != asked {
                asked = Set(now.clips.map(\.id))
                let n = asked.count
                guard await Sheets.sure("Remove the track \"\(now.name)\" and its \(n) clip\(n == 1 ? "" : "s")?", "Undo brings \(n == 1 ? "it" : "them") back.", "Remove", on: self.window, about: owner),
                      let again = await owner?.runtime.editor.session?.project.tracks.first(where: { $0.id.raw == id }) else { return }
                now = again
            }
            await owner?.runTool("track.remove", .object(["id": .string(id), "force": .bool(!asked.isEmpty)]))
        }
    }
    @objc private func menuEditCode(_ i: NSMenuItem) {
        if let id = i.representedObject as? String { owner?.editCode(EntityID(id)) }
    }
    @objc private func menuBinding(_ i: NSMenuItem) {
        guard let what = i.representedObject as? String, let owner else { return }
        switch what {
        case "split": owner.runBinding(tool: "ui.split", args: nil)
        case "copy": owner.runBinding(tool: "ui.copy", args: nil)
        case "cut": owner.cut(nil)
        case "duplicate": owner.runBinding(tool: "ui.duplicate", args: nil)
        case "mute", "unmute": owner.runBinding(tool: "clip.setAudio", args: .object(["ids": .string("$selection"), "muted": .bool(what == "mute")]))
        case "delete": owner.runBinding(tool: "clip.remove", args: .object(["ids": .string("$selection")]))
        case "extractAudio": owner.runBinding(tool: "clip.detachAudio", args: .object(["ids": .string("$selection")]))
        case "freeze": owner.runBinding(tool: "clip.freezeFrame", args: .object(["time": .string("$playhead")]))
        case "speed1": owner.runBinding(tool: "clip.setSpeed", args: .object(["ids": .string("$selection"), "speed": .number(1)]))
        case "paste": owner.runBinding(tool: "ui.paste", args: nil)
        case "marker": owner.runBinding(tool: "marker.add", args: .object(["time": .string("$playhead")]))
        default: break
        }
    }
}
