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
    /// While the person drags, the agent's playhead steps back to this and waits.
    static let underDrag: CGFloat = 0.35

    /// The self-test's Reduce Motion (it runs in release builds too), so it
    /// does not touch the Mac's setting.
    var reduceMotionForTest: Bool?
    #if DEBUG
    /// Shows nothing, for a measure of the window without it.
    var hiddenForTest = false
    #endif
    var reduceMotion: Bool { reduceMotionForTest ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The run in flight.
    private(set) var run: Int?
    /// The project as last seen, to tell what the next change did.
    private var seen: (project: Project, revision: Int)?
    /// When the last change of the run landed (wall clock, for `quiet`).
    private(set) var landed = Date.distantPast
    /// The agent's playhead, in seconds of the timeline: gliding from `from` to `to`.
    private var head: (from: Double, to: Double, since: CFTimeInterval, length: Double)?
    private var appeared: CFTimeInterval = 0
    private var ended: CFTimeInterval?
    /// When each touched clip's ring began.
    private(set) var rings: [EntityID: CFTimeInterval] = [:]
    /// What landed while the person was dragging: shown once they let go.
    private var held: (time: Time?, clips: Set<EntityID>)?
    private(set) var dragging = false
    /// Where each clip is, for the rings.
    private var places: (revision: Int, clips: [EntityID: (track: EntityID, clip: Clip)])?
    /// How many times VoiceOver was told: once per run.
    private(set) var announced = 0
    /// How long the last move of the playhead glides: 0 when it jumped.
    private(set) var lastGlide = 0.0
    private var link: CADisplayLink?

    init(owner: MainWindowController) {
        self.owner = owner
        super.init()
        view.onClick = { [weak self] in self?.goThere() }
    }

    // MARK: what happened

    /// The window shows a new state of the project. `last` is the newest
    /// change in the history, `run` the agent's run the pill shows (nil when
    /// there is none or the person closed it).
    func saw(_ p: Project, revision: Int, last: HistoryRecord?, run: AgentRun?) {
        let before = seen
        seen = (p, revision)
        #if DEBUG
        if hiddenForTest { return }
        #endif
        guard let run, let last, last.by == .agent, last.revision >= revision else { return finish() }
        // The first look at a project is not a change landing, nor is the same state again.
        guard let before, before.project.id == p.id, before.revision != revision, Date().timeIntervalSince(last.at) < quiet else { return }
        land(run, words(last), ChangeSpot(from: before.project, to: p))
    }

    /// The run is over: the playhead fades away.
    func finish() {
        held = nil
        guard run != nil else { return }
        run = nil
        ended = CACurrentMediaTime()
        owner?.agentPill.live(nil)
        owner?.topRow.needsLayout = true
        start()
    }

    private func land(_ run: AgentRun, _ doing: String?, _ spot: ChangeSpot?) {
        let now = CACurrentMediaTime()
        if run.id != self.run { announce(run, doing) }
        self.run = run.id
        landed = Date()
        owner?.agentPill.live(doing ?? owner?.agentPill.doing)
        if let e = ended {
            // Back before it had gone: on from the light it still had.
            let a = Self.headAlpha(now - e, ended: true, reduce: reduceMotion)
            ended = nil
            if a > 0 { appeared = now - Double(a) * Self.appear } else { head = nil }
        }
        if let spot {
            if dragging {
                held = (spot.time, (held?.clips ?? []).union(spot.clips))
            } else {
                go(to: spot.time, now)
                mark(spot.clips, now)
            }
        }
        start()
    }

    private func go(to t: Time, _ now: CFTimeInterval) {
        let s = t.seconds
        guard let at = headTime(now) else {
            head = (s, s, now, 0)
            appeared = now
            lastGlide = 0
            return
        }
        // A change on the way goes on from where the playhead is seen.
        lastGlide = reduceMotion ? 0 : Self.glide
        head = (at, s, now, lastGlide)
    }

    private func mark(_ clips: Set<EntityID>, _ now: CFTimeInterval) {
        for id in clips {
            // Lit again while it still shows: it stays lit, it never blinks.
            rings[id] = ringAlpha(id, now) > 0 && !reduceMotion ? now - Self.appear : now
        }
    }

    /// VoiceOver hears of a run once, not of every change in it.
    private func announce(_ run: AgentRun, _ doing: String?) {
        announced += 1
        let who = run.agent ?? "An agent"
        let what = run.title ?? doing
        let text = what.map { "\(who) is editing: \($0)" } ?? "\(who) is editing the timeline"
        NSAccessibility.post(element: owner?.window ?? NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The change in the words History uses.
    private func words(_ r: HistoryRecord) -> String? {
        guard let owner else { return nil }
        let said = HistoryList.words((r.commands ?? []).map(\.name)) { owner.runtime.tool($0)?.summary }
        if r.op == .apply { return said.isEmpty ? nil : said }
        return said.isEmpty ? r.op.rawValue.capitalized : "\(r.op.rawValue.capitalized): \(said)"
    }

    // MARK: where it is now

    /// The agent's playhead is on screen or on its way there.
    var isLive: Bool { run != nil && head != nil }

    /// Where the agent's playhead is seen at `now`, in seconds; nil when there is none.
    func headTime(_ now: CFTimeInterval) -> Double? {
        guard let h = head else { return nil }
        let u = h.length <= 0 ? 1 : min(1, max(0, (now - h.since) / h.length))
        return h.from + (h.to - h.from) * (1 - pow(1 - u, 3))
    }

    /// Where it is going.
    var target: Double? { head?.to }

    func headAlpha(_ now: CFTimeInterval) -> CGFloat {
        guard head != nil else { return 0 }
        let a = ended.map { Self.headAlpha(now - $0, ended: true, reduce: reduceMotion) } ?? Self.headAlpha(now - appeared, ended: false, reduce: reduceMotion)
        return dragging ? a * Self.underDrag : a
    }

    static func headAlpha(_ age: Double, ended: Bool, reduce: Bool) -> CGFloat {
        if reduce { return ended ? 0 : 1 }
        return CGFloat(ended ? max(0, 1 - age / fade) : min(1, max(0, age / appear)))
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
        guard let sv = owner?.timeline.scrollView else { return }
        if view.superview !== sv {
            view.removeFromSuperview()
            view.frame = sv.contentView.frame
            view.autoresizingMask = [.width, .height]
            sv.addSubview(view, positioned: .above, relativeTo: sv.contentView)
        }
        view.isHidden = false
        guard link == nil else { return }
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        tick(nil)
    }

    private func stop() {
        link?.invalidate()
        link = nil
        view.show(.none)
        view.isHidden = true
    }

    @objc private func tick(_ l: CADisplayLink?) {
        let now = CACurrentMediaTime()
        if run != nil, Date().timeIntervalSince(landed) > quiet { finish() }
        let carrying = owner?.timeline.isCarrying ?? false
        if carrying != dragging {
            dragging = carrying
            // Let go: what landed meanwhile shows now.
            if !carrying, let h = held {
                held = nil
                if let t = h.time { go(to: t, now) }
                mark(h.clips, now)
            }
        }
        rings = rings.filter { now - $0.value < Self.ringLife }
        if let e = ended, reduceMotion || now - e >= Self.fade {
            ended = nil
            head = nil
        }
        render(now)
        if run == nil, head == nil, rings.isEmpty { stop() }
    }

    /// What the view draws at `now`.
    func picture(_ now: CFTimeInterval) -> AgentPresenceView.Picture {
        guard let tl = owner?.timeline, let project = tl.project else { return .none }
        if let sv = tl.scrollView, view.frame != sv.contentView.frame { view.frame = sv.contentView.frame }
        var out = AgentPresenceView.Picture.none
        out.top = view.convert(NSPoint(x: 0, y: 0), from: tl).y
        out.ruler = tl.rulerHeight
        if let t = headTime(now) {
            out.head = view.convert(NSPoint(x: tl.x(Time(seconds: t)), y: 0), from: tl).x
            out.alpha = headAlpha(now)
        }
        // The rings wait while the person drags: the drag's picture wins.
        guard !dragging, !rings.isEmpty else { return out }
        if let revision = seen?.revision, places?.revision != revision {
            var clips: [EntityID: (track: EntityID, clip: Clip)] = [:]
            for t in project.tracks { for c in t.clips { clips[c.id] = (t.id, c) } }
            places = (revision, clips)
        }
        for id in rings.keys.sorted() {
            let a = ringAlpha(id, now)
            guard a > 0, let place = places?.clips[id], let row = tl.rows.first(where: { $0.track.id == place.track }) else { continue }
            // The same outline the timeline gives a selected clip.
            var r = tl.clipRect(place.clip, in: row)
            if r.width > 6 { r = NSRect(x: r.minX + 0.5, y: r.minY, width: r.width - 1, height: r.height) }
            let rect = view.convert(r, from: tl)
            guard rect.intersects(view.bounds) else { continue }
            out.rings.append(.init(rect: rect, radius: min(7, rect.width / 3), alpha: a))
        }
        return out
    }

    private func render(_ now: CFTimeInterval) { view.show(picture(now)) }
}
