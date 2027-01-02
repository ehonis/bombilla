import AppKit
import EditorCore
import EditorKit

/// Where an agent is working while its run is in flight: a second playhead in
/// the agent's color that glides to each change as it lands, a ring on the
/// clips the change touched for about a second, and the pill naming the last
/// change. Nothing of it goes into the project or the journal. It never moves
/// the person's playhead, scroll position or selection, and never plays or
/// seeks the picture; only a click on the pill or the edge mark scrolls.
///
/// A run is what `EditorSession.agentRun()` says: the agent's steps on top of
/// the undo history. It is in flight from a change by the agent until the
/// person changes something, the pill is closed, or the agent has been quiet
/// for `quiet`. Two agents at once: there is one agent playhead, and it
/// follows whichever changed the project last, as the pill does.
@MainActor
final class AgentPresence: NSObject {
    private weak var owner: MainWindowController?
    let view = AgentPresenceView()

    /// The app sees an agent's changes, not its thinking between them, so a
    /// run stays in flight over the usual pause between two tool calls.
    var quiet: TimeInterval = 10
    /// Motion that explains a change: 120 to 180 ms (DESIGN 6).
    static let glide = 0.15, appear = 0.12, fade = 0.18
    /// A touched clip's ring comes in, holds and lets go: about a second.
    static let ringLife = 1.1, ringFade = 0.4

    /// The self-test's Reduce Motion (it runs in release builds too), so it
    /// does not touch the Mac's setting.
    var reduceMotionForTest: Bool?
    #if DEBUG
    /// Shows nothing, for a measure of the window without it.
    var hiddenForTest = false
    #endif
    var reduceMotion: Bool { reduceMotionForTest ?? Accessibility.reduceMotion }

    /// Everything that must go together on a change of run, version or session.
    private struct Activity {
        var group: Int?, version: EntityID?
        var landed = Date.distantPast
        var head: (from: Double, to: Double, since: CFTimeInterval, length: Double)?
        var appeared: CFTimeInterval = 0, ended: CFTimeInterval?
        var rings: [EntityID: CFTimeInterval] = [:]
        var held: ChangeSpot?
        var places: [EntityID: (track: EntityID, clip: Clip)] = [:]
    }
    private var live = Activity()
    private var spoken = Set<Int>()
    var run: Int? { live.group }
    var rings: [EntityID: CFTimeInterval] { live.rings }
    var lastGlide: Double { live.head?.length ?? 0 }
    // The committed preview stays until the person's edit has reached the window.
    var dragging: Bool { owner?.timeline.isCarrying == true || owner?.timeline.plan != nil }
    /// How many times VoiceOver was told: once per run.
    private(set) var announced = 0
    private var link: CADisplayLink?

    init(owner: MainWindowController) {
        self.owner = owner
        super.init()
        view.onClick = { [weak self] in self?.goThere() }
    }

    // MARK: what happened

    /// Called for every opening, even when the close notification was skipped.
    func reset() {
        spoken.removeAll()
        finish()
    }

    func finish() {
        live = Activity()
        owner?.agentPill.live(nil)
        owner?.topRow.needsLayout = true
        stop()
    }

    func saw(_ state: EditorSession.WindowState, since prior: Int, run: AgentRun?) {
        #if DEBUG
        if hiddenForTest { return }
        #endif
        guard let owner, let run, let last = state.last, Date().timeIntervalSince(last.at) < quiet else { return finish() }
        let edits = state.edits.drop { $0.record.revision <= prior }
        guard let first = edits.first else { return finish() }
        if live.group != run.id || live.version != state.project.version || first.record.revision != prior + 1 {
            finish()
        }
        live.group = run.id
        live.version = state.project.version
        live.landed = last.at
        let words = owner.historyList.words(last)
        if spoken.insert(run.id).inserted { announce(run, words.full) }
        owner.agentPill.live(words)
        let now = CACurrentMediaTime()
        // The incoming edit can itself end a drag by removing the held clip.
        landHeld(now)
        for edit in edits where edit.before.version == edit.after.version {
            guard let spot = ChangeSpot(from: edit.before, to: edit.after) else { continue }
            if dragging {
                live.held = ChangeSpot(time: spot.time, clips: (live.held?.clips ?? []).union(spot.clips))
            } else {
                land(spot, now)
            }
        }
        live.places.removeAll(keepingCapacity: true)
        for t in state.project.tracks {
            for c in t.clips where live.rings[c.id] != nil || live.held?.clips.contains(c.id) == true {
                live.places[c.id] = (t.id, c)
            }
        }
        start()
    }

    private func landHeld(_ now: CFTimeInterval) {
        guard !dragging, let spot = live.held else { return }
        live.held = nil
        land(spot, now)
    }

    private func land(_ spot: ChangeSpot, _ now: CFTimeInterval) {
        let s = spot.time.seconds
        if let at = headTime(now) {
            live.head = (at, s, now, reduceMotion ? 0 : Self.glide)
        } else {
            live.head = (s, s, now, 0)
            live.appeared = now
        }
        for id in spot.clips {
            // Resume at the strength it has, even on the way out.
            live.rings[id] = now - Double(ringAlpha(id, now)) * Self.appear
        }
    }

    /// VoiceOver hears of a run once, not of every change in it.
    private func announce(_ run: AgentRun, _ doing: String?) {
        announced += 1
        let who = run.agent ?? "An agent"
        let what = run.title ?? doing
        let text = what.map { "\(who) is editing: \($0)" } ?? "\(who) is editing the timeline"
        Accessibility.announce(text, in: owner?.window, priority: .high)
    }

    // MARK: where it is now

    /// The agent's playhead is on screen or on its way there.
    var isLive: Bool { run != nil && live.head != nil }

    /// Where the agent's playhead is seen at `now`, in seconds; nil when there is none.
    func headTime(_ now: CFTimeInterval) -> Double? {
        guard let h = live.head else { return nil }
        let u = reduceMotion || h.length <= 0 ? 1 : min(1, max(0, (now - h.since) / h.length))
        return h.from + (h.to - h.from) * (1 - pow(1 - u, 3))
    }

    /// Where it is going.
    var target: Double? { live.head?.to }

    func headAlpha(_ now: CFTimeInterval) -> CGFloat {
        guard live.head != nil, !dragging else { return 0 }
        if let end = live.ended { return reduceMotion ? 0 : max(0, 1 - (now - end) / Self.fade) }
        return reduceMotion ? 1 : min(1, max(0, (now - live.appeared) / Self.appear))
    }

    /// How lit a touched clip's ring is at `now`: 0 once it has let go.
    func ringAlpha(_ id: EntityID, _ now: CFTimeInterval) -> CGFloat {
        guard let t0 = rings[id] else { return 0 }
        let age = now - t0
        guard age >= 0, age < Self.ringLife else { return 0 }
        if reduceMotion { return 1 }
        return CGFloat(min(1, age / Self.appear, (Self.ringLife - age) / Self.ringFade))
    }

    // MARK: going there

    /// Scrolls the timeline to the agent's playhead (a click on the pill or
    /// the edge mark). False when no run is in flight.
    @discardableResult
    func goThere() -> Bool {
        guard isLive, let t = target, let owner else { return false }
        guard owner.window?.attachedSheet == nil, owner.go(to: .edit), let sv = owner.timeline.scrollView else { return false }
        sv.layoutSubtreeIfNeeded()
        let clip = sv.contentView, seen = clip.bounds, x = owner.timeline.x(Time(seconds: t))
        let left = seen.minX + TimelineView.headerWidth
        guard x < left + 24 || x > seen.maxX - 24 else { return true }
        let wanted = NSRect(origin: NSPoint(x: max(0, x - TimelineView.headerWidth - (seen.width - TimelineView.headerWidth) * 0.4), y: seen.minY), size: seen.size)
        let to = clip.constrainBoundsRect(wanted).origin
        if reduceMotion {
            clip.scroll(to: to)
            sv.reflectScrolledClipView(clip)
        } else {
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = Self.glide
                c.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(to)
            }, completionHandler: { MainActor.assumeIsolated { sv.reflectScrolledClipView(clip) } })
        }
        return true
    }

    // MARK: the clock

    private func start() {
        guard let owner, let sv = owner.timeline.scrollView else { return }
        if view.superview !== sv {
            view.removeFromSuperview()
            view.frame = sv.contentView.frame
            view.autoresizingMask = [.width, .height]
            sv.addSubview(view, positioned: .above, relativeTo: sv.contentView)
        }
        view.isHidden = false
        tick(nil)
        guard link == nil, run != nil else { return }
        // The top row stays attached when the person leaves Edit.
        let l = owner.topRow.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stop() {
        link?.invalidate()
        link = nil
        view.show(.none)
        owner?.timeline.agentEdge = nil
        view.isHidden = true
    }

    @objc private func tick(_ l: CADisplayLink?) {
        let now = CACurrentMediaTime()
        landHeld(now)
        live.rings = rings.filter { now - $0.value < Self.ringLife }
        if run != nil, Date().timeIntervalSince(live.landed) >= quiet {
            live.group = nil
            live.ended = now
            live.held = nil
            owner?.agentPill.live(nil)
            owner?.topRow.needsLayout = true
        }
        if run == nil, headAlpha(now) == 0 { return finish() }
        view.show(view.window == nil ? .none : picture(now))
        if let timeline = owner?.timeline {
            timeline.agentEdge = view.covered.map { timeline.convert($0, from: view) }
        }
    }

    /// What the view draws at `now`.
    func picture(_ now: CFTimeInterval) -> AgentPresenceView.Picture {
        guard let tl = owner?.timeline, !dragging else { return .none }
        if let sv = tl.scrollView, view.frame != sv.contentView.frame { view.frame = sv.contentView.frame }
        var out = AgentPresenceView.Picture.none
        out.top = view.convert(NSPoint(x: 0, y: tl.rulerTop), from: tl).y
        out.ruler = tl.rulerHeight
        out.live = isLive
        let person = view.convert(NSPoint(x: tl.x(tl.playhead), y: 0), from: tl).x.rounded()
        if person >= TimelineView.headerWidth - 1, person <= view.bounds.maxX { out.person = person }
        if let t = headTime(now) {
            out.head = view.convert(NSPoint(x: tl.x(Time(seconds: t)), y: 0), from: tl).x
            out.alpha = headAlpha(now)
        }
        for id in rings.keys.sorted() {
            let a = ringAlpha(id, now)
            guard a > 0, let place = live.places[id], let row = tl.rows.first(where: { $0.track.id == place.track }) else { continue }
            let offset = tl.clipGlide.offset(id, now) * tl.pps
            var r = tl.clipRect(place.clip, in: tl.settled(row, now)).offsetBy(dx: offset, dy: 0)
            if r.width > 6 { r = NSRect(x: r.minX + 0.5, y: r.minY, width: r.width - 1, height: r.height) }
            if tl.selection.contains(id) { r = r.insetBy(dx: 3, dy: 3) }
            guard r.width >= 3 else { continue }
            let rect = view.convert(r, from: tl)
            guard rect.intersects(view.bounds) else { continue }
            out.rings.append(.init(rect: rect, radius: min(7, rect.width / 3), alpha: a))
        }
        return out
    }
}
