import AppKit
import EditorCore
import EditorKit

/// The names' column: the line under a name makes its track taller or lower,
/// the name carries the track to another place, and the buttons lock, mute,
/// solo and hide it. Heights are the person's (`timeline.heights`), not the
/// project's: they are no step to undo.
extension TimelineView {
    static let lowest = 40.0, tallest = 240.0

    /// As tall as it was made, else as its kind needs: a picture over the film
    /// has room for its frames under its name.
    func height(of t: Track) -> CGFloat {
        let own = (resizing ?? owner?.timelineSettings.heights)?[t.id.raw]
        // The settings are a file that can say anything.
        return CGFloat(own.map { min(Self.tallest, max(Self.lowest, $0)) } ?? Self.usual(t.kind)).rounded()
    }

    private static func usual(_ k: TrackKind) -> Double { switch k { case .main: 78; case .overlay: 54; case .audio: 46 } }

    // MARK: with the mouse

    private func overNames(_ p: CGPoint) -> Bool { p.y >= rulerBottom && p.x < visibleRect.minX + header }

    /// The track whose lower line is at `p`.
    private func line(at p: CGPoint) -> Row? {
        guard overNames(p) else { return nil }
        return rows.first { abs(p.y - ($0.y + $0.height + 1)) <= 3.5 }
    }

    func headerCursor(at p: CGPoint) -> NSCursor? {
        guard overNames(p) else { return nil }
        if line(at: p) != nil { return .resizeUpDown }
        guard let r = row(atY: p.y), r.track.kind != .main, button(at: p, in: r) == nil else { return .arrow }
        return .openHand
    }

    /// Lights the line the mouse is on.
    func hoverLine(at p: CGPoint?) {
        let over = p.flatMap { line(at: $0)?.track.id }
        if over != litLine { litLine = over; needsDisplay = true }
    }

    private func button(at p: CGPoint, in r: Row) -> TrackFlag? { headerButtons(r).first { $0.1.insetBy(dx: -2, dy: -3).contains(p) }?.0 }

    /// The mouse went down at `p` in the names' column.
    func pressHeader(at p: CGPoint, _ e: NSEvent) {
        if let r = line(at: p) {
            if e.clickCount == 2 { return resetHeight(of: r.track) }
            return hold(.height(r.track.id, from: r.height), e)
        }
        guard let r = row(atY: p.y) else { return }
        if let b = button(at: p, in: r) { return toggle(b, of: r.track) }
        if e.clickCount == 2 { return rename(r.track) }
        if r.track.kind != .main { hold(.track(r.track.id, grab: p.y - r.y), e) }
    }

    private func hold(_ d: Drag, _ e: NSEvent) {
        endDrag()
        modifiers = e.modifierFlags
        beginDrag()
        mouseInWindow = e.locationInWindow
        drag = d
    }

    // MARK: heights

    func followHeight(_ id: EntityID, from: CGFloat) {
        var all = resizing ?? owner?.timelineSettings.heights ?? [:]
        all[id.raw] = min(Self.tallest, max(Self.lowest, Double(from + dragPoint.y - downPoint.y)))
        resizing = all
        relayoutRows()
    }

    private func resetHeight(of t: Track) {
        var all = resizing ?? owner?.timelineSettings.heights ?? [:]
        all[t.id.raw] = nil
        resizing = all
        keepHeights()
    }

    /// ⌥ and a scroll over the names: all tracks at once.
    func scaleHeights(by f: Double) {
        var all = resizing ?? owner?.timelineSettings.heights ?? [:]
        for r in rows { all[r.track.id.raw] = min(Self.tallest, max(Self.lowest, (all[r.track.id.raw] ?? Self.usual(r.track.kind)) * f)) }
        resizing = all
        relayoutRows()
        needsDisplay = true
        // Written once the scrolling has stopped.
        keeping?.cancel()
        keeping = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { self?.keepHeights() }
        }
    }

    func keepHeights() {
        guard let all = resizing else { return }
        do { try owner?.runtime.editor.settings.update { $0.timeline.heights = all } } catch { owner?.sayFailure("settings.set", error) }
        resizing = nil
        relayoutRows()
        needsDisplay = true
    }

    // MARK: the order

    /// A track held by its name: it goes past another once it covers half of it.
    func trackPlan(_ id: EntityID, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let i = try? p.trackIndex(id) else { return nil }
        let sound = p.tracks[i].kind == .audio, top = dragPoint.y - grab, bottom = top + height(of: p.tracks[i])
        var y = rulerHeight + 4, place = 0, passed = false
        for t in p.tracksShown {
            let h = height(of: t), middle = y + h / 2
            y += h + 3
            if t.id == id { passed = true; continue }
            guard (t.kind == .audio) == sound else { continue }
            if passed ? bottom > middle : top > middle { place += 1 }
        }
        var out = Plan(project: p, clips: [])
        // The rows are what is moved: the same rows are no change, whatever their places in the file.
        if let to = try? p.trackIndex(id, listed: place), to != i, let done = applied([ReorderTrack(id: id, index: to)], to: p),
           done.1.tracksShown.map(\.id) != p.tracksShown.map(\.id) { (out.commands, out.project) = done }
        return out
    }

    // MARK: drawing

    func nameRect(_ r: Row) -> NSRect {
        NSRect(x: visibleRect.minX + 14, y: r.y + r.height / 2 - 19, width: header - 20, height: 16)
    }

    func drawHeader(_ r: Row) {
        let left = visibleRect.minX, box = NSRect(x: left, y: r.y, width: header, height: r.height)
        var moved = false, sized = litLine == r.track.id && drag == nil
        switch drag {
        case .track(let id, _) where dragStarted: moved = id == r.track.id
        case .height(let id, _): sized = id == r.track.id
        default: break
        }
        if moved {
            Theme.control.setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: 4, dy: 0), xRadius: 7, yRadius: 7).fill()
            Theme.you.setFill()
            NSBezierPath(roundedRect: NSRect(x: left + 4, y: r.y + 8, width: 3, height: r.height - 16), xRadius: 1.5, yRadius: 1.5).fill()
        }
        let off = r.track.hidden || r.track.muted || r.track.kind != .overlay && unheard.contains(r.track.id)
        NSAttributedString(string: r.track.name, attributes: [.foregroundColor: off ? Theme.faint : Theme.text, .font: Theme.font(12, .medium)])
            .draw(with: nameRect(r), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        (sized ? Theme.you : Theme.line).setFill()
        NSBezierPath(roundedRect: NSRect(x: left + 10, y: box.maxY + (sized ? 0.5 : 1), width: header - 18, height: sized ? 2 : 1), xRadius: 1, yRadius: 1).fill()
        if isCarrying, r.track.id == ids.overlay || r.track.id == ids.sound { return }
        for (flag, rect) in headerButtons(r) { drawHeaderButton(flag, on: r.track, in: rect) }
    }

    /// The line under a name (the self-test takes hold of it).
    func linePoint(_ track: EntityID) -> NSPoint? {
        rows.first { $0.track.id == track }.map { NSPoint(x: visibleRect.minX + 60, y: $0.y + $0.height + 1) }
    }

    // MARK: buttons

    enum TrackFlag: String { case locked, muted, solo, hidden }

    /// What a track's header and menu switch: lock, then sound (main and audio
    /// tracks), then picture (picture tracks). What is on is always there, so
    /// that it can be turned off where an agent turned it on.
    static func flags(_ t: Track) -> [TrackFlag] {
        [.locked, .muted, .solo, .hidden].filter { f in
            switch f {
            case .locked: true
            case .muted, .solo: t.kind != .overlay || isOn(f, t)
            case .hidden: t.kind != .audio || isOn(f, t)
            }
        }
    }

    static func word(_ f: TrackFlag, _ t: Track) -> String {
        let on = isOn(f, t)
        return switch f {
        case .locked: on ? "Unlock" : "Lock"
        case .muted: on ? "Unmute" : "Mute"
        case .solo: on ? "Stop Solo" : "Solo"
        case .hidden: on ? "Show" : "Hide"
        }
    }

    /// The header's buttons, left to right.
    func headerButtons(_ r: Row) -> [(TrackFlag, NSRect)] {
        let size: CGFloat = 18, y = r.y + r.height / 2 + 1
        return Self.flags(r.track).enumerated().map { i, f in (f, NSRect(x: visibleRect.minX + 11 + CGFloat(i) * (size + 4), y: y, width: size, height: size)) }
    }

    /// Where a track's lock, mute, solo or hide button is (the self-test clicks it).
    func headerButtonPoint(_ track: EntityID, _ f: TrackFlag) -> NSPoint? {
        guard let r = rows.first(where: { $0.track.id == track }), let b = headerButtons(r).first(where: { $0.0 == f }) else { return nil }
        return NSPoint(x: b.1.midX, y: b.1.midY)
    }

    static func isOn(_ f: TrackFlag, _ t: Track) -> Bool {
        switch f { case .locked: t.locked; case .muted: t.muted; case .solo: t.solo; case .hidden: t.hidden }
    }

    private func drawHeaderButton(_ f: TrackFlag, on t: Track, in rect: NSRect) {
        let on = Self.isOn(f, t)
        let name = switch f {
        case .locked: on ? "lock.fill" : "lock.open"
        case .muted: on ? "speaker.slash.fill" : "speaker.wave.2"
        case .solo: "headphones"
        case .hidden: on ? "eye.slash.fill" : "eye"
        }
        guard let i = Theme.symbol(name, 13, on ? Theme.you : Theme.faint) else { return }
        let s = i.size
        i.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Tells the system where the buttons are and what they say, when that changed.
    func placeTips() {
        let now = rows.flatMap { r in
            headerButtons(r).filter { $0.1.minY >= rulerBottom }.map { f, rect in (rect, Self.word(f, r.track) + (f == .solo && !r.track.solo ? ": hear only this track" : f == .locked && !r.track.locked ? ": nothing on it changes" : "")) }
        }
        guard now.count != tips.count || zip(now, tips).contains(where: { $0.0 != $1.rect || $0.1 != $1.says }) else { return }
        for t in tips { removeToolTip(t.tag) }
        tips = now.map { ($0.0, $0.1, addToolTip($0.0, owner: self, userData: nil)) }
    }

    /// Flips a track's lock, mute, solo or hide through track.set.
    func toggle(_ f: TrackFlag, of t: Track) {
        owner?.start { [weak owner] in await owner?.runTool("track.set", .object(["id": .string(t.id.raw), f.rawValue: .bool(!Self.isOn(f, t))])) }
    }
}

extension TimelineView: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        tips.first { $0.tag == tag }?.says ?? ""
    }
}
