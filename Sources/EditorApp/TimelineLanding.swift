import AppKit
import EditorCore
import EditorKit

/// Seeing where a clip will land: moves of clips on the timeline and what
/// comes from the library or Finder (TimelineDrop.swift) are both worked out
/// by `Landing` on a copy of the project, and drawn here.
extension TimelineView {
    /// A clip as it is held, which is not where it will land.
    struct Held {
        var clip: Clip
        var track: EntityID
    }

    /// What a drag does to the clips it lands on: the setting, or the other
    /// one while ⌘ is held. ⌥ puts it in exactly at the mouse.
    var way: Landing.Way {
        let mode = owner?.timelineSettings.landing ?? .makeRoom
        return Landing.Way(modifiers.contains(.command) ? mode.other : mode, exact: modifiers.contains(.option))
    }

    var snaps: Bool { owner?.timelineSettings.snapping ?? true && !modifiers.contains(.control) }

    /// What is under the mouse. A new track, once shown, stays for the rest of
    /// the drag, so the tracks do not jump back while the mouse goes on.
    func place(atY y: CGFloat) -> Landing.Place {
        for r in rows where y < r.y + r.height + 3 {
            if y < r.y, r.track.id == rows.first?.track.id { return r.track.kind == .audio ? .track(r.track.id) : .above }
            return r.track.id == ids.overlay ? .above : r.track.id == ids.sound ? .below : .track(r.track.id)
        }
        return .below
    }

    // MARK: a clip already here

    func movePlan(_ id: EntityID, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let (ti, ci) = try? p.locate(clip: id) else { return nil }
        let from = p.tracks[ti], c = from.clips[ci]
        var held: Set<EntityID> = [id]
        if selection.contains(id) {
            // Several clips move together: on the main track in its order, elsewhere in time.
            for t in p.tracks where !t.locked && (from.kind == .main ? t.id == from.id : t.kind != .main) {
                held.formUnion(t.clips.lazy.map(\.id).filter(selection.contains))
            }
        }
        let sound = from.kind == .audio || (try? p.asset(c.asset))?.info.video == nil
        let mouse = freeTime(atX: dragPoint.x), want = freeTime(atX: dragPoint.x - grab)
        let (start, caught) = snappedStart(want, c.duration, excluding: held)
        let lane = Landing.lane(sound: sound, at: place(atY: dragPoint.y), in: p)
        func hold(on track: EntityID) -> [Held] {
            let by = want - c.start
            return p.tracks.flatMap { t in t.clips.filter { held.contains($0.id) }.map { k in
                var k = k
                k.start = k.start + by
                return Held(clip: k, track: t.id == from.id ? track : t.id)
            } }
        }
        if case .locked(let t) = lane {
            var out = Plan(project: p, clips: held)
            out.hand = hold(on: t)
            out.refused = t
            out.label = "Track is locked"
            return out
        }
        // Where several cannot go together they stay on their own tracks.
        func moved(_ l: Landing.Lane) -> (lane: Landing.Lane, commands: [any EditorCommand], project: Project)? {
            applied(Landing.move(id, held: held, to: start, mouse: mouse, lane: l, way, ids: ids, in: p), to: p).flatMap { $0.commands.isEmpty ? nil : (l, $0.commands, $0.project) }
        }
        guard let done = moved(lane) ?? moved(.track(from.id)), let (t, k) = try? done.project.locate(clip: id) else { return Plan(project: p, clips: held) }
        var out = Plan(project: done.project, clips: held)
        if done.project.tracks != p.tracks { out.commands = done.commands }
        let landed = done.project.tracks[t].clips[k]
        finish(&out, done.lane, landed, want: want, start: start, caught: caught, count: held.count)
        if CGFloat(abs((want - landed.start).seconds)) * pps > snapDistance + 1 {
            out.hand = hold(on: done.project.tracks[t].id)
            // On the main track they close up, so they are held closed up too.
            if done.commands.contains(where: { $0 is ReorderClips }) {
                out.hand = out.hand.compactMap { h in
                    (try? done.project.locate(clip: h.clip.id)).map { a, b in
                        var h = h
                        h.clip.start = want + (done.project.tracks[a].clips[b].start - landed.start)
                        return h
                    }
                }
            }
        }
        return out
    }

    /// The label and the guide of a plan whose first clip lands as `landed`.
    func finish(_ out: inout Plan, _ lane: Landing.Lane, _ landed: Clip, want: Time, start: Time, caught: Time?, count: Int) {
        if landed.start == start, let caught { out.snappedTo = caught }
        out.label = MainWindowController.format(landed.start)
        out.note = count > 1 ? "\(count) clips" : String(format: "%.2f s", landed.duration.seconds)
        let over = place(atY: dragPoint.y)
        switch lane {
        case .new(let kind):
            openLanes.insert(kind)
            out.note += "  New track"
        case .track(let id) where over != .track(id): out.note += "  On \(out.project.tracks.first { $0.id == id }?.name ?? "")"
        default: break
        }
        if way.mode == .overwrite { out.note += "  Overwrite" } else if way.exact { out.note += "  Splits here" }
    }

    /// `commands` on a copy of the project; nil when they cannot be done.
    func applied(_ commands: [any EditorCommand], to p: Project) -> (commands: [any EditorCommand], project: Project)? {
        var q = p, out: [any EditorCommand] = []
        do {
            for var c in commands {
                try c.prepare(in: q)
                try c.apply(to: &q)
                out.append(c)
            }
        } catch { return nil }
        return (out, q)
    }

    // MARK: snapping

    /// Where something `length` long that is held at `want` starts, and the
    /// edge it caught on: its start or its end, whichever is closer.
    func snappedStart(_ want: Time, _ length: Time, excluding held: Set<EntityID>) -> (Time, Time?) {
        let a = snapped(want, excluding: held), end = want + length, b = snapped(end, excluding: held)
        let da = a == want ? Int64.max : abs((a - want).ticks), db = b == end || b - length < .zero ? Int64.max : abs((b - end).ticks)
        if da == .max, db == .max { return (Time.max(.zero, want), nil) }
        return da <= db ? (a, a) : (b - length, b)
    }

    /// A light tick under the finger each time something is caught.
    func tickIfCaught(_ before: Time?) {
        guard let now = plan?.snappedTo, now != before else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted)
    }

    // MARK: drawing

    /// The lane of a track that is not there yet.
    func drawNewLane(_ r: Row) {
        let used = plan?.project.tracks.contains { $0.id == r.track.id } == true
        let lane = NSRect(x: visibleRect.minX + header + 1, y: r.y + 1, width: visibleRect.width - header - 3, height: r.height - 2)
        let shape = NSBezierPath(roundedRect: lane, xRadius: 6, yRadius: 6)
        Theme.pane.setFill()
        lane.fill()
        if used {
            Theme.you.withAlphaComponent(0.10).setFill()
            shape.fill()
        }
        shape.setLineDash([5, 4], count: 2, phase: 0)
        shape.lineWidth = 1.5
        (used ? Theme.you : Theme.controlHover).setStroke()
        shape.stroke()
    }

    /// The clips where they are held, lifted a little off the track.
    func drawHand(_ now: CFTimeInterval, _ dirty: NSRect) {
        guard let plan else { return }
        for h in plan.hand {
            guard let r = rows.first(where: { $0.track.id == h.track }).map({ settled($0, now) }) else { continue }
            let rect = clipRect(h.clip, in: r).offsetBy(dx: 0, dy: -5)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -5)
            shadow.set()
            Theme.pane.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
            NSGraphicsContext.restoreGraphicsState()
            var open = r
            open.track.locked = false
            drawClip(h.clip, in: open, project: plan.project, dirty: dirty, alpha: plan.refused == nil ? 0.94 : 0.6, at: rect)
        }
    }

    /// Over everything: a track that takes nothing, the edge a drag caught on, and the label at the mouse.
    func drawPlan() {
        guard let plan, isCarrying else { return }
        if let id = plan.refused, let r = rows.first(where: { $0.track.id == id }) {
            let lane = NSRect(x: visibleRect.minX + header + 1, y: r.y + 1, width: visibleRect.width - header - 3, height: r.height - 2)
            let shape = NSBezierPath(roundedRect: lane, xRadius: 6, yRadius: 6)
            shape.lineWidth = 1.5
            Theme.wrong.withAlphaComponent(0.8).setStroke()
            shape.stroke()
        }
        if let t = plan.snappedTo { drawGuide(x(t), plan) }
        guard !plan.label.isEmpty else { return }
        let bad = plan.limited || plan.refused != nil
        let text = NSMutableAttributedString(string: plan.label, attributes: [.foregroundColor: bad ? Theme.wrong : Theme.text, .font: Theme.digits(12, .semibold)])
        if !plan.note.isEmpty { text.append(NSAttributedString(string: "  " + plan.note, attributes: [.foregroundColor: Theme.quiet, .font: Theme.digits(12)])) }
        let size = text.size(), icon = plan.refused == nil ? nil : Theme.symbol("lock.fill", 11, Theme.wrong), lead = icon.map { $0.size.width + 6 } ?? 0
        var box = NSRect(x: dragPoint.x + 14, y: dragPoint.y - 44, width: ceil(size.width) + lead + 20, height: ceil(size.height) + 10)
        // Over the clip, not on it: its name stays readable.
        let lane = plan.hand.first?.track ?? rows.first { r in r.track.clips.contains { plan.clips.contains($0.id) } }?.track.id
        if let r = rows.first(where: { $0.track.id == lane }) { box.origin.y = min(box.minY, r.y - box.height - (plan.hand.isEmpty ? 4 : 9)) }
        box.origin.x = max(visibleRect.minX + header + 4, min(box.minX, visibleRect.maxX - box.width - 4))
        box.origin.y = min(max(visibleRect.minY + 2, box.minY), visibleRect.maxY - box.height - 2)
        let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        Theme.ground.withAlphaComponent(0.96).setFill()
        shape.fill()
        shape.lineWidth = 1
        Theme.controlHover.setStroke()
        shape.stroke()
        if let icon { icon.draw(in: NSRect(x: box.minX + 10, y: box.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        text.draw(at: NSPoint(x: box.minX + 10 + lead, y: box.minY + 5))
    }

    /// The line at the edge a drag caught on, with a cap on the track where it holds.
    private func drawGuide(_ px: CGFloat, _ plan: Plan) {
        guard px >= visibleRect.minX + header - 1 else { return }
        NSColor.black.withAlphaComponent(0.4).setFill()
        NSRect(x: px - 1.75, y: rulerHeight, width: 3.5, height: bounds.height - rulerHeight).fill()
        Theme.text.setFill()
        NSRect(x: px - 0.75, y: rulerHeight - 6, width: 1.5, height: bounds.height - rulerHeight + 6).fill()
        for r in rows where r.track.clips.contains(where: { plan.clips.contains($0.id) }) {
            for y in [r.y, r.y + r.height - 2.5] { NSBezierPath(roundedRect: NSRect(x: px - 5, y: y, width: 10, height: 2.5), xRadius: 1.25, yRadius: 1.25).fill() }
        }
    }
}
