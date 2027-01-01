import AppKit
import EditorCore

/// Things on their way to a new place: neighbors that part for a clip, tracks
/// that move down for a new one. Each is drawn `offset` away from where it
/// belongs, less and less. A change on the way goes on from where it is.
struct Glide {
    static let seconds = 0.14
    private var moves: [EntityID: (from: Double, since: CFTimeInterval)] = [:]
    /// The furthest anything is away: what is drawn must be looked for this much wider.
    private(set) var reach = 0.0

    var isMoving: Bool { !moves.isEmpty }

    func offset(_ id: EntityID, _ now: CFTimeInterval) -> Double {
        guard let m = moves[id] else { return 0 }
        let left = 1 - (now - m.since) / Self.seconds
        return left <= 0 ? 0 : m.from * left * left * left
    }

    /// `id` belongs somewhere else now: it is seen `away` from its new place.
    mutating func start(_ id: EntityID, away: Double, _ now: CFTimeInterval) {
        moves[id] = (away, now)
        reach = max(reach, abs(away))
    }

    mutating func forget(_ ids: Set<EntityID>) { for id in ids { moves[id] = nil } }

    /// Lets go of what has arrived.
    mutating func settle(_ now: CFTimeInterval) {
        moves = moves.filter { now - $0.value.since < Self.seconds }
        if moves.isEmpty { reach = 0 }
    }
}

extension TimelineView {
    /// Shows another plan, or none, and lets what it moves glide there.
    /// Trims do not glide: what follows an edge stays with the mouse.
    func show(_ new: Plan?, glides: Bool) {
        let old = shown, seen = plan?.hand ?? [], held = (plan?.clips ?? []).union(new?.clips ?? [])
        plan = new
        guard glides, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let old, let now = shown else {
            relayoutRows()
            return
        }
        let t = CACurrentMediaTime()
        relayoutRows(gliding: t)
        for track in now.tracks {
            guard let was = old.tracks.first(where: { $0.id == track.id }) else { continue }
            var places: [EntityID: Time] = [:]
            if was.clips != track.clips { for c in was.clips { places[c.id] = c.start } }
            for c in track.clips {
                // What is held stays with the mouse; let go, it settles from there.
                if held.contains(c.id) {
                    clipGlide.forget([c.id])
                    if new?.hand.isEmpty ?? true, let h = seen.first(where: { $0.clip.id == c.id && $0.track == track.id }) {
                        clipGlide.start(c.id, away: (h.clip.start - c.start).seconds, t)
                    }
                    continue
                }
                guard let p = places[c.id], p != c.start else { continue }
                clipGlide.start(c.id, away: (p - c.start).seconds + clipGlide.offset(c.id, t), t)
            }
        }
        if clipGlide.isMoving || rowGlide.isMoving { startTicking() }
    }

    // MARK: the clock of a drag

    /// Runs while something glides or a drag is near an edge.
    func startTicking() {
        guard ticker == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        ticker = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        step(min(0.05, max(0.004, link.targetTimestamp - link.timestamp)))
        if !clipGlide.isMoving, !rowGlide.isMoving, !isCarrying {
            link.invalidate()
            ticker = nil
        }
    }

    /// One frame of `seconds`: glides go on and the view scrolls when the mouse is at its edge.
    func step(_ seconds: Double) {
        let now = CACurrentMediaTime()
        if clipGlide.isMoving || rowGlide.isMoving {
            clipGlide.settle(now)
            rowGlide.settle(now)
            needsDisplay = true
        }
        if isCarrying { scrollAtEdge(seconds) }
    }

    /// Something is dragged, here or from outside.
    var isCarrying: Bool { (drag != nil && dragStarted) || drop != nil }

    /// It is clips that will land on others; anything else that is held has no use for the switch.
    var isLanding: Bool { if case .move = drag { dragStarted } else { drop != nil } }

    // MARK: scrolling at the edges

    /// Points a second for a mouse `in` this far into an edge's zone.
    private static func speed(_ depth: CGFloat) -> CGFloat { depth <= 0 ? 0 : 120 + min(depth, 90) * 18 }

    /// Scrolls when the mouse is held near an edge of the tracks, faster the
    /// further it goes, and takes what is held along.
    private func scrollAtEdge(_ seconds: Double) {
        guard let sv = scrollView, let mouse = mouseInWindow else { return }
        let seen = visibleRect, p = convert(mouse, from: nil)
        var zone: CGFloat = 32, up: CGFloat = 20
        switch drag {
        // Scrubbing goes right up to the edge; only past it the view follows.
        // What is held by a name, or stays where it is, has nowhere to scroll to.
        case .slip, .height: return
        case .scrub, .mark, .markEdge: (zone, up) = (0, -.infinity)
        case .trim, .marker, .slide: up = -.infinity
        default: break
        }
        // Taken hold of near an edge, it scrolls only once it goes further out.
        var left = seen.minX + header + zone, right = seen.maxX - zone
        if drag != nil {
            let from = convert(downInWindow, from: nil).x
            left = min(left, from - 6)
            right = max(right, from + 6)
        }
        var by = CGPoint(x: Self.speed(p.x - right) - Self.speed(left - p.x), y: 0)
        if case .track = drag { by.x = 0 }
        if up > 0, bounds.height > seen.height + 1 { by.y = Self.speed((p.y - seen.maxY + up) * 2) - Self.speed((seen.minY + up - p.y) * 2) }
        guard by != .zero else { return }
        let clip = sv.contentView, now = clip.bounds.origin
        let to = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: now.x + by.x * seconds, y: now.y + by.y * seconds), size: clip.bounds.size)).origin
        guard to != now else { return }
        clip.scroll(to: to)
        sv.reflectScrolledClipView(clip)
        followMouse()
    }
}
