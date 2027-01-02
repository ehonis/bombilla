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
        /// Drawn no wider than this; nil is its whole length.
        var width: CGFloat?
    }

    /// What a drag does to the clips it lands on: the setting, or the other
    /// one while ⌘ is held. ⌥ puts it in exactly at the mouse, unless it is
    /// still down from picking up a copy.
    var way: Landing.Way {
        let mode = owner?.timelineSettings.landing ?? .makeRoom
        return Landing.Way(modifiers.contains(.command) ? mode.other : mode, exact: modifiers.contains(.option) && !optionCopies,
                           pull: Time(seconds: Double(Self.pull / pps)), follows: follows)
    }

    /// Making room, a clip comes back from the mouse no further than this to
    /// fit in front of the next one. Else that one moves: a clip that jumps
    /// away from the hand looks broken.
    static let pull: CGFloat = 24

    var snaps: Bool { owner?.timelineSettings.snapping ?? true && !modifiers.contains(.control) }

    /// What is under the mouse. A new track, once shown, stays for the rest of
    /// the drag, so the tracks do not jump back while the mouse goes on.
    func place(atY y: CGFloat) -> Landing.Place {
        if y < rulerBottom, rulerTop > 0 { return .track(rows.first { $0.y + $0.height > rulerBottom }?.track.id ?? "") }
        for r in rows where y < r.y + r.height + 3 {
            if y < r.y, r.track.id == rows.first?.track.id { return r.track.kind == .audio ? .track(r.track.id) : .above }
            return r.track.id == ids.overlay ? .above : r.track.id == ids.sound ? .below : .track(r.track.id)
        }
        return .below
    }

    // MARK: a clip already here

    func movePlan(_ id: EntityID, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let (ti, ci) = try? p.locate(clip: id) else { return nil }
        let from = p.tracks[ti], c = from.clips[ci], asset = try? p.asset(c.asset)
        // Everything selected comes along, on whatever track it is.
        var held: Set<EntityID> = [id]
        if selection.contains(id) { for t in p.tracks where !t.locked { held.formUnion(t.clips.lazy.map(\.id).filter(selection.contains)) } }
        // What will lie there: the clips themselves, or a copy of each.
        let copies = copying ? Landing.copies(of: held, ids: ids, in: p) : []
        let own = copying ? Dictionary(uniqueKeysWithValues: zip(p.tracks.flatMap { $0.clips.filter { held.contains($0.id) }.map(\.id) }, copies.map(\.clip.id))) : [:]
        func new(_ id: EntityID) -> EntityID { own[id] ?? id }
        let landing = Set(held.map(new))
        let mouse = freeTime(atX: dragPoint.x), want = freeTime(atX: dragPoint.x - grab)
        let (start, caught) = snaps ? Landing.snap(want, c.duration, to: snapPoints(excluding: landing), within: snapReach) : (Time.max(.zero, want), nil)
        let lane = Landing.lane(sound: from.kind == .audio || asset?.info.video == nil, at: place(atY: dragPoint.y), over: asset?.isImage == true || asset?.layer != nil, own: from.id, in: p)
        /// The clips at the mouse, as far from one another as they will land.
        func hold(on track: EntityID, landed q: Project) -> [Held] {
            guard let (t, k) = (try? q.locate(clip: new(id))) ?? (try? q.locate(clip: id)) else { return [] }
            let by = want - q.tracks[t].clips[k].start
            return p.tracks.flatMap { t in t.clips.filter { held.contains($0.id) }.map { h in
                // A copy that lands nowhere is as far from the others as its original.
                let there = (try? q.locate(clip: new(h.id))) ?? (try? q.locate(clip: h.id))
                var h = h
                h.id = new(h.id)
                if let (a, b) = there { h.start = q.tracks[a].clips[b].start + by }
                return Held(clip: h, track: t.id == from.id ? track : t.id)
            } }
        }
        func refused(_ why: String, on t: EntityID) -> Plan {
            var out = Plan(project: p, clips: copying ? [] : held, lifted: true)
            out.hand = hold(on: t, landed: p)
            (out.label, out.limited, out.lead) = (why, true, copying ? nil : id)
            return out
        }
        if case .locked(let t) = lane {
            var out = refused("Track is locked", on: t)
            out.refused = t
            return out
        }
        var trouble: String?
        func moved(_ l: Landing.Lane) -> (move: Landing.Move, commands: [any EditorCommand], project: Project)? {
            let m = copying ? Landing.put(copies, lead: new(id), to: start, mouse: mouse, lane: l, way, ids: ids, in: p)
                : Landing.move(id, held: held, to: start, mouse: mouse, lane: l, way, ids: ids, in: p)
            guard let done = applied(m.commands, to: p) else {
                trouble = trouble ?? refusal(m.commands, in: p)
                return nil
            }
            return (m, done.commands, done.project)
        }
        // Where several cannot go together they stay on their own tracks.
        guard let done = moved(lane) ?? moved(.track(from.id)), let (t, k) = try? done.project.locate(clip: new(id)) else { return refused(trouble ?? "They do not go together there", on: from.id) }
        if let why = done.move.why { return refused(why, on: from.id) }
        var out = Plan(project: done.project, clips: landing, lifted: true)
        if done.project.tracks != p.tracks { out.commands = done.commands }
        let landed = done.project.tracks[t].clips[k]
        if landed.start == start { out.snappedTo = caught }
        var words = copying ? [held.count > 1 ? "\(held.count) copies" : "Copy"] : [held.count > 1 ? "\(held.count) clips" : String(format: "%.2f s", landed.duration.seconds)]
        if done.move.closesUp { words.append("Side by side") }
        tell(&out, p, new(id), words)
        if isFar(want, from: landed.start) { out.hand = hold(on: done.project.tracks[t].id, landed: done.project) }
        return out
    }

    /// Whether a clip held at `want` lands somewhere else than at the mouse.
    func isFar(_ want: Time, from landed: Time) -> Bool { CGFloat(abs((want - landed).seconds)) * pps > snapDistance + 1 }

    /// The label: where the clip under the mouse lands, `words` about it, and
    /// what that does to the clips already there.
    func tell(_ out: inout Plan, _ p: Project, _ lead: EntityID, _ words: [String], using placement: Landing.Way? = nil) {
        let way = placement ?? self.way
        guard let (t, k) = try? out.project.locate(clip: lead) else { return }
        let track = out.project.tracks[t], landed = track.clips[k], over = place(atY: dragPoint.y)
        var words = words
        out.lead = lead
        out.label = MainWindowController.format(landed.start)
        for kind in TrackKind.allCases where out.project.tracks.contains(where: { $0.id == ids.track(kind) }) && kind != .main { openLanes.insert(kind) }
        if track.id == ids.overlay || track.id == ids.sound { words.insert("New track", at: 0) } else if over != .track(track.id) { words.insert("On \(track.name)", at: 0) }
        let along = out.follow.words
        if !along.isEmpty { words.append(along) }
        out.note = words.joined(separator: "  ")
        if out.commands.isEmpty {
            out.cost = "Stays here"
        } else if way.mode == .overwrite {
            out.losses = Landing.losses(out.clips, p, out.project)
            out.cost = out.losses.isEmpty ? "Overwrite" : Landing.words(out.losses, in: p)
        } else if way.exact {
            // With a shot in the hand it is the film that is cut, whichever clip the mouse holds.
            let film = out.project.tracks.first { $0.kind == .main }, shot = track.kind == .main ? nil : film?.clips.first { out.clips.contains($0.id) }
            out.cost = Landing.words(cuttingIn: out.clips, at: (shot ?? landed).start, on: shot == nil ? track.id : film!.id, p, out.project)
        }
    }

    /// Why they can't be done with what follows them: a sound would be out of step with its shot.
    /// Long names are cut until the label is whole in view, never the reason at its end.
    func refusal(_ commands: [any EditorCommand], in p: Project) -> String? {
        let follow = commands.following(follows, in: p).follows
        var out = Plan(project: p, clips: [])
        out.limited = true
        for most in [.max, 32, 24, 16, 12, 8, 5] {
            guard let why = follow.refusal(names: most) else { return nil }
            out.label = why
            if fits(out) { break }
        }
        return out.label
    }

    /// `commands` on a copy of the project; nil when they cannot be done.
    func applied(_ commands: [any EditorCommand], to p: Project) -> (commands: [any EditorCommand], project: Project)? {
        var q = p, out: [any EditorCommand] = []
        do {
            for var c in commands.following(follows, in: p) {
                try c.prepare(in: q)
                try c.apply(to: &q)
                out.append(c)
            }
        } catch { return nil }
        return (out, q)
    }

    // MARK: snapping

    /// How far away an edge still pulls.
    var snapReach: Time { Time(seconds: Double(snapDistance / pps)) }

    /// What a drag catches on: the playhead, 0 s, markers, the in and out
    /// marks, the repeated stretch and the ends of every clip that is not held.
    func snapPoints(excluding held: Set<EntityID>, marker: EntityID? = nil, marks: Bool = true, head: Bool = true) -> [Time] {
        guard let p = project else { return [] }
        var out = (head ? [playhead] : []) + [.zero] + p.markers.filter { $0.id != marker }.map(\.time)
        if let l = loop, l.duration < p.duration { out += [l.start, l.end] }
        if marks, let m = markedRange { out += [m.start, m.end] }
        for t in p.tracks { for c in t.clips where !held.contains(c.id) { out += [c.start, c.end] } }
        return out
    }

    /// `t`, pulled to the nearest of them when it is close on screen, and what it caught on.
    func snapped(_ t: Time, excluding held: Set<EntityID>, marker: EntityID? = nil, marks: Bool = true) -> (time: Time, caught: Time?) {
        guard snaps, let caught = Landing.snap(t, nil, to: snapPoints(excluding: held, marker: marker, marks: marks), within: snapReach).caught else { return (t, nil) }
        return (caught, caught)
    }

    /// The playhead on its way along the ruler catches on edges, markers and
    /// marks, closer than a clip does. Only on its way: a click goes where it is.
    /// Where cuts are closer than that there is nothing to aim at: it runs free.
    func followScrub() {
        let want = time(atX: dragPoint.x)
        guard dragStarted, snaps else { return go(to: want) }
        let edges = scrubEdges ?? Set(snapPoints(excluding: [], head: false)).sorted(), reach = Time(seconds: Double(6 / pps))
        scrubEdges = edges
        var low = 0, high = edges.count
        while low < high { let m = (low + high) / 2; if edges[m] < want - reach { low = m + 1 } else { high = m } }
        let near = edges[low...].prefix(3).filter { $0 <= want + reach }
        let caught = near.count > 2 ? nil : near.min { abs(($0 - want).ticks) < abs(($1 - want).ticks) }
        if let caught, caught != playhead { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted) }
        go(to: caught ?? want)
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

    /// The clips at the mouse, on their way to where they land. Near its
    /// landing place a clip is only a frame: two copies of its pictures on top
    /// of each other cannot be read, and the place is what matters.
    func drawHand(_ now: CFTimeInterval, _ dirty: NSRect) {
        guard let plan else { return }
        for h in plan.hand {
            guard let r = rows.first(where: { $0.track.id == h.track }).map({ settled($0, now) }) else { continue }
            let rect = handRect(h, in: r, plan)
            // Near its own place, or over that of another clip that is held.
            let near = plan.refused == nil && r.track.clips.contains { c in
                let place = clipRect(c, in: r)
                guard plan.clips.contains(c.id), place.minX < rect.maxX, place.maxX > rect.minX else { return false }
                return c.id != h.clip.id || place.minX >= visibleRect.minX + header && abs(place.minX - rect.minX) < rect.width
            }
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 0.5), xRadius: 7, yRadius: 7)
            if near {
                NSColor.white.withAlphaComponent(0.10).setFill()
                shape.fill()
            } else {
                var open = r
                open.track.locked = false
                Theme.pane.withAlphaComponent(0.8).setFill()
                shape.fill()
                drawClip(h.clip, in: open, project: plan.project, dirty: dirty, alpha: 0.8, at: rect)
            }
            shape.lineWidth = 1.5
            (plan.limited ? Theme.wrong : Theme.you).withAlphaComponent(0.8).setStroke()
            shape.stroke()
        }
    }

    /// Where a clip is drawn at the mouse. A small copy stays whole in view,
    /// and clear of the arrow that points to where it lands.
    private func handRect(_ h: Held, in r: Row, _ plan: Plan) -> NSRect {
        var rect = clipRect(h.clip, in: r).offsetBy(dx: 0, dy: -5)
        guard let w = h.width else { return rect }
        rect.size.width = min(rect.width, w)
        let left = visibleRect.minX + header, right = visibleRect.maxX, lands = r.track.clips.first { $0.id == h.clip.id }.map { clipRect($0, in: r).minX }
        let ahead = lands.map { $0 > right - 6 } == true, behind = lands.map { $0 < left } == true
        rect.origin.x = max(left + (behind ? 104 : 4), min(rect.minX, right - rect.width - (ahead ? 104 : 4)))
        return rect
    }

    /// How much of the top of a clip that lands on others shows what it cuts away.
    func lossHeight(_ r: Row) -> CGFloat { r.track.kind == .main ? 22 : 17 }

    /// The part of a clip that goes when the mouse lets go: it looks out over
    /// the clip that takes its place, hatched and with its name struck out.
    func drawLoss(_ l: Landing.Loss, in r: Row, project p: Project) {
        let slot = clipRect(l.part, in: r), rect = NSRect(x: slot.minX + 0.5, y: slot.minY, width: max(1, slot.width - 1), height: lossHeight(r) - 2)
        guard rect.intersects(visibleRect) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: min(4, rect.width / 3), yRadius: 4).addClip()
        (r.track.kind == .audio ? Theme.sound : (try? p.asset(l.part.asset))?.layer != nil ? Theme.layer : Theme.footage).withAlphaComponent(0.9).setFill()
        rect.fill()
        let lines = NSBezierPath(), seen = rect.intersection(visibleRect)
        var x = rect.minX + floor((seen.minX - rect.minX) / 7) * 7 - rect.height
        while x < seen.maxX {
            lines.move(to: NSPoint(x: x, y: rect.maxY))
            lines.line(to: NSPoint(x: x + rect.height, y: rect.minY))
            x += 7
        }
        lines.lineWidth = 1.5
        Theme.pane.withAlphaComponent(0.65).setStroke()
        lines.stroke()
        if rect.width > 26 {
            let left = max(rect.minX, min(visibleRect.minX + header, rect.maxX - 60)) + 7
            let name = NSAttributedString(string: Landing.name(l.part, in: p), attributes: [
                .foregroundColor: Theme.text, .font: Theme.font(10.5, .medium), .strikethroughStyle: NSUnderlineStyle.single.rawValue])
            let size = name.size(), place = NSRect(x: left, y: rect.midY - size.height / 2, width: min(ceil(size.width), max(0, rect.maxX - left - 5)), height: size.height)
            Theme.pane.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: place.insetBy(dx: -4, dy: 0), xRadius: 3, yRadius: 3).fill()
            name.draw(with: place, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Over everything: a track that takes nothing, the edge a drag caught on,
    /// and the way to a landing place out of sight.
    func drawPlan() {
        guard let plan, isCarrying || pendingOverwrite != nil else { return }
        if let id = plan.refused, let r = rows.first(where: { $0.track.id == id }) {
            let lane = NSRect(x: visibleRect.minX + header + 1, y: r.y + 1, width: visibleRect.width - header - 3, height: r.height - 2)
            let shape = NSBezierPath(roundedRect: lane, xRadius: 6, yRadius: 6)
            shape.lineWidth = 1.5
            Theme.wrong.withAlphaComponent(0.8).setStroke()
            shape.stroke()
        }
        if let t = plan.snappedTo { drawGuide(x(t), plan) }
        if plan.lifted { drawWay(plan) }
    }

    private func words(of plan: Plan) -> NSAttributedString {
        let bad = plan.limited || plan.refused != nil
        let text = NSMutableAttributedString(string: plan.label, attributes: [.foregroundColor: bad ? Theme.wrong : Theme.text, .font: Theme.digits(12, .semibold)])
        if !plan.note.isEmpty { text.append(NSAttributedString(string: "  " + plan.note, attributes: [.foregroundColor: Theme.quiet, .font: Theme.digits(12)])) }
        if !plan.cost.isEmpty { text.append(NSAttributedString(string: "  " + plan.cost, attributes: [.foregroundColor: Theme.text, .font: Theme.digits(12, .medium)])) }
        return text
    }

    /// Whether the label of `plan` is whole in view (`labelBox`).
    func fits(_ plan: Plan) -> Bool { ceil(words(of: plan).size().width) + 20 <= visibleRect.width - header - 8 }

    /// What the drag does, in words. One that waits for an answer says it itself.
    func drawLabel() {
        guard let plan, isCarrying || pendingOverwrite != nil, waiting == nil, !plan.label.isEmpty else { return }
        let text = words(of: plan), size = text.size(), icon = plan.refused == nil ? nil : Theme.symbol("lock.fill", 11, Theme.wrong), lead = icon.map { $0.size.width + 6 } ?? 0
        let box = labelBox(NSSize(width: ceil(size.width) + lead + 20, height: ceil(size.height) + 10), plan)
        let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        Theme.ground.withAlphaComponent(0.96).setFill()
        shape.fill()
        shape.lineWidth = 1
        Theme.controlHover.setStroke()
        shape.stroke()
        if let icon { icon.draw(in: NSRect(x: box.minX + 10, y: box.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        text.draw(with: NSRect(x: box.minX + 10 + lead, y: box.minY + 5, width: box.width - lead - 20, height: ceil(size.height)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// The label's place: beside the track the clip lands on, never on it nor
    /// on the ruler, and rather not on another clip that is held.
    func labelBox(_ size: NSSize, _ plan: Plan) -> NSRect {
        let seen = visibleRect, left = seen.minX + header + 4, width = min(size.width, seen.maxX - 4 - left)
        var box = NSRect(x: max(left, min(dragPoint.x + 14, seen.maxX - width - 4)), y: dragPoint.y - 44, width: width, height: size.height)
        let held = { (r: Row) in r.track.id == plan.refused || r.track.clips.contains { plan.clips.contains($0.id) } || plan.hand.contains { $0.track == r.track.id } }
        let lands = plan.refused ?? plan.lead.flatMap { id in rows.first { $0.track.clips.contains { $0.id == id } }?.track.id }
        guard let lane = rows.first(where: { $0.track.id == lands }) ?? rows.first(where: held) else {
            box.origin.y = min(max(rulerBottom + 2, box.minY), seen.maxY - box.height - 2)
            return box
        }
        let top = rulerBottom + 2, bottom = seen.maxY - box.height - 2
        // Over the lane first, then under it, then beside the other tracks.
        let nearest = rows.sorted { (a: Row, b: Row) in abs(a.y - lane.y) < abs(b.y - lane.y) }
        let places = nearest.flatMap { (r: Row) -> [CGFloat] in [r.y - box.height - 7, r.y + r.height + 4] }
        func covers(_ r: Row, _ y: CGFloat) -> Bool { y < r.y + r.height && y + box.height > r.y - 4 }
        let free = places.filter { $0 >= top && $0 <= bottom && !covers(lane, $0) }
        let clear = free.first { y in !rows.contains { $0.track.id != lane.track.id && held($0) && covers($0, y) } }
        box.origin.y = clear ?? free.first ?? min(max(top, box.minY), bottom)
        return box
    }

    /// Where the clip under the mouse will start is out of sight: an arrow at
    /// that edge of its track, with a line to it from the mouse.
    private func drawWay(_ plan: Plan) {
        guard let id = plan.lead, plan.refused == nil, let r = rows.first(where: { $0.track.clips.contains { $0.id == id } }), let c = r.track.clips.first(where: { $0.id == id }) else { return }
        let rect = clipRect(c, in: r), left = visibleRect.minX + header, right = visibleRect.maxX
        guard rect.minX > right - 6 || rect.maxX < left + 6 || rect.minX < left && !plan.hand.isEmpty else { return }
        let ahead = rect.minX > right - 6
        guard let icon = Theme.symbol(ahead ? "arrow.right" : "arrow.left", 11, Theme.onYou) else { return }
        let text = NSAttributedString(string: MainWindowController.format(c.start), attributes: [.foregroundColor: Theme.onYou, .font: Theme.digits(11, .semibold)])
        let size = text.size(), w = ceil(size.width) + icon.size.width + 22, h: CGFloat = 22
        let tab = NSRect(x: ahead ? right - w - 6 : left + 6, y: rect.midY - h / 2, width: w, height: h)
        // From the end of what is held, not across it.
        let hand = plan.hand.first { $0.clip.id == id }.map { handRect($0, in: r, plan) }
        let from = hand.map { ahead ? $0.maxX + 4 : $0.minX - 4 } ?? dragPoint.x, to = ahead ? tab.minX - 4 : tab.maxX + 4
        if ahead ? from < to : from > to {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: from, y: tab.midY))
            line.line(to: NSPoint(x: to, y: tab.midY))
            line.setLineDash([4, 4], count: 2, phase: 0)
            line.lineWidth = 2
            Theme.you.setStroke()
            line.stroke()
        }
        // Dark around it: the clip it lies on may be lit too.
        Theme.pane.setFill()
        NSBezierPath(roundedRect: tab.insetBy(dx: -2, dy: -2), xRadius: 9, yRadius: 9).fill()
        Theme.you.setFill()
        NSBezierPath(roundedRect: tab, xRadius: 7, yRadius: 7).fill()
        let y = tab.midY - icon.size.height / 2
        icon.draw(in: NSRect(x: ahead ? tab.maxX - 8 - icon.size.width : tab.minX + 8, y: y, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        text.draw(at: NSPoint(x: ahead ? tab.minX + 8 : tab.minX + 14 + icon.size.width, y: tab.midY - size.height / 2))
    }

    /// The line at the edge a drag caught on, with a cap on the track where it holds.
    private func drawGuide(_ px: CGFloat, _ plan: Plan) {
        guard px >= visibleRect.minX + header - 1 else { return }
        NSColor.black.withAlphaComponent(0.4).setFill()
        NSRect(x: px - 1.75, y: rulerBottom, width: 3.5, height: bounds.height - rulerBottom).fill()
        Theme.text.setFill()
        NSRect(x: px - 0.75, y: rulerBottom - 6, width: 1.5, height: bounds.height - rulerBottom + 6).fill()
        for r in rows where r.track.clips.contains(where: { plan.clips.contains($0.id) }) {
            for y in [r.y, r.y + r.height - 2.5] { NSBezierPath(roundedRect: NSRect(x: px - 5, y: y, width: 10, height: 2.5), xRadius: 1.25, yRadius: 1.25).fill() }
        }
    }
}
