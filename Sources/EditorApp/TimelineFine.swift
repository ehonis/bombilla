import AppKit
import EditorCore
import EditorKit

/// The fine work on a cut: an edge, the footage under a clip that stays where
/// it is (slip, ⌥⌘), and a clip between its neighbors (slide, ⇧⌘). What each
/// can do is worked out by `HandEdit`; the picture shows the frames that change.
extension TimelineView {
    /// What a drag of a clip does with these keys down from the start.
    enum FineMove {
        case slip, slide

        init?(_ keys: NSEvent.ModifierFlags) {
            guard keys.contains(.command), keys.contains(.option) != keys.contains(.shift) else { return nil }
            self = keys.contains(.option) ? .slip : .slide
        }
    }

    /// "+0.40 s  +12 frames"
    static func amount(_ t: Time, _ rate: FrameRate) -> String {
        let n = Int((t.seconds / rate.frameDuration.seconds).rounded()), sign = n > 0 ? "+" : n < 0 ? "−" : ""
        return sign + String(format: "%.2f s", abs(t.seconds)) + "  \(sign)\(abs(n)) frame\(abs(n) == 1 ? "" : "s")"
    }

    private func name(_ c: Clip, _ p: Project) -> String { Landing.name(c, in: p) }

    /// How far the mouse has gone since it took hold.
    private var hauled: Time { Time(seconds: Double((dragPoint.x - downPoint.x) / pps)) }

    // MARK: an edge

    func trimPlan(_ id: EntityID, _ edge: TrimClip.Edge, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let (ti, ci) = try? p.locate(clip: id) else { return nil }
        let clips = p.tracks[ti].clips, c = clips[ci], rate = p.settings.frameRate
        let other = modifiers.contains(.option), roll = modifiers.contains(.command)
        let mouse = freeTime(atX: dragPoint.x - grab)
        guard let first = try? HandEdit.trim(id, edge, to: mouse, other: other, roll: roll, in: p) else { return nil }
        // Clips that will follow the edge are no place to snap to.
        let following = first.mode == .ripple ? Set(clips[ci...].map(\.id)) : [id]
        let (wanted, caught) = snapped(mouse, excluding: following)
        guard let t = try? HandEdit.trim(id, edge, to: wanted, other: other, roll: roll, in: p) else { return nil }
        let longer = edge == .end ? t.by : .zero - t.by
        var out = Plan(project: p, clips: [id])
        out.limited = t.limited
        if t.by != .zero, let done = applied([TrimClip(id: id, edge: edge, by: t.by, mode: t.mode)], to: p) { (out.commands, out.project) = done }
        if t.mode == .ripple, edge == .start, t.by > .zero { out.shift = (id, t.by) }
        if !t.limited { out.snappedTo = caught }
        let left = t.left.map { String(format: "%.2f s of footage left", $0.seconds) }
        if t.mode == .roll {
            let (a, b) = edge == .end ? (c, clips[ci + 1]) : (clips[ci - 1], c)
            // Nowhere yet, what is left is that of the clip in the hand.
            let whose = t.by == .zero ? c : t.by < .zero ? b : a
            out.label = "Roll " + Self.amount(t.by, rate)
            out.note = t.why ?? left.map { "\(name(whose, p)) has \($0)" } ?? ""
            showCut(a, b, by: t.by, p, in: out.project, track: p.tracks[ti])
        } else {
            out.label = (t.mode == .ripple ? "Ripple " : "Trim ") + Self.amount(longer, rate)
            // What stayed behind matters more than how much footage is left.
            let parts = [String(format: "%.2f s long", (c.duration + longer).seconds), t.why ?? (out.follow.stayed == nil ? left : nil), out.follow.words]
            func note(_ names: Int) -> String { (parts + [out.follow.stayed(names: names)]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ") }
            out.note = note(.max)
            // With long names those are cut, never the reason at the end.
            if out.follow.stayed != nil { for most in [32, 24, 16, 12, 8, 5] where !fits(out) { out.note = note(most) } }
            owner?.previewEdge(of: c, edge, by: t.by)
        }
        return out
    }

    /// Two frames of the film with the change in it, for what lies over other
    /// pictures: a title says nothing on black.
    private func showFilm(_ q: Project, _ track: Track, _ left: (at: Time, title: String, note: String), _ right: (at: Time, title: String, note: String)) {
        let film = TwoUp.film(q, at: [left.at, right.at], track: track.id)
        owner?.twoUp.show(.init(film: film, at: left.at, title: left.title, note: left.note), .init(film: film, at: right.at, title: right.title, note: right.note))
    }

    /// Both sides of a cut that is `by` later, each clip read on from what it
    /// shows now; `q` is the film with that done.
    private func showCut(_ a: Clip?, _ b: Clip?, by: Time, _ p: Project, in q: Project, track: Track) {
        let frame = p.settings.frameRate.frameDuration
        if track.kind == .overlay, let a, let b { return showFilm(q, track, (a.end + by - frame, name(a, p), "last frame"), (b.start + by, name(b, p), "first frame")) }
        guard [a, b].contains(where: { $0.flatMap { try? p.asset($0.asset) }?.info.video != nil }) else { return }
        owner?.twoUp.show(.init(clip: a, at: (a?.duration ?? .zero) + by - frame, title: a.map { name($0, p) } ?? "Nothing before it", note: a == nil ? "" : "last frame"),
                          .init(clip: b, at: by, title: b.map { name($0, p) } ?? "Nothing after it", note: b == nil ? "" : "first frame"))
    }

    // MARK: slip

    /// The clip keeps its place and shows another part of its file: its
    /// pictures and its sound go along with the mouse.
    func slipPlan(_ id: EntityID, _ p: Project) -> Plan? {
        guard let (t, k) = try? p.locate(clip: id), let s = try? HandEdit.slip(id, by: hauled, in: p) else { return nil }
        let c = p.tracks[t].clips[k], rate = p.settings.frameRate
        var out = Plan(project: p, clips: [id])
        if s.source != .zero, let done = applied([SlipClip(id: id, by: s.source)], to: p) { (out.commands, out.project) = done }
        out.limited = s.shift.why != nil
        out.label = "Slip " + Self.amount(s.shift.by, rate)
        let from = c.sourceStart + (out.commands.isEmpty ? .zero : s.source), to = from + c.sourceDuration
        out.note = s.shift.why ?? "from \(MainWindowController.format(from)) in the file"
        if p.tracks[t].kind == .overlay {
            showFilm(out.project, p.tracks[t], (c.start, "First frame", MainWindowController.format(from)), (c.end - rate.frameDuration, "Last frame", MainWindowController.format(to)))
        } else if p.tracks[t].kind == .main {
            owner?.twoUp.show(.init(clip: c, at: .zero - s.shift.by, title: "First frame", note: MainWindowController.format(from)),
                              .init(clip: c, at: c.duration - s.shift.by - rate.frameDuration, title: "Last frame", note: MainWindowController.format(to)))
        }
        return out
    }

    // MARK: slide

    /// The clip, or the selected ones on its track, between the clips around them.
    func slidePlan(_ id: EntityID, _ p: Project) -> Plan? {
        guard let (t, k) = try? p.locate(clip: id) else { return nil }
        let clips = p.tracks[t].clips, c = clips[k], rate = p.settings.frameRate
        let held = selection.contains(id) ? selection.intersection(clips.map(\.id)) : [id]
        // The stretch that is held together with it, and what is beside that.
        var a = k, b = k
        while a > 0, held.contains(clips[a - 1].id), clips[a - 1].end == clips[a].start { a -= 1 }
        while b + 1 < clips.count, held.contains(clips[b + 1].id), clips[b + 1].start == clips[b].end { b += 1 }
        let before = a > 0 && clips[a - 1].end == clips[a].start ? clips[a - 1] : nil, after = b + 1 < clips.count && clips[b + 1].start == clips[b].end ? clips[b + 1] : nil
        let want = c.start + hauled.snapped(to: rate), still = held.union([before?.id, after?.id].compactMap { $0 })
        let (start, caught) = snaps ? Landing.snap(want, c.duration, to: snapPoints(excluding: still), within: snapReach) : (want, nil)
        guard let s = try? HandEdit.slide(held, by: start - c.start, in: p) else { return nil }
        var out = Plan(project: p, clips: held)
        let commands = s.by == .zero ? [] : [SlideClips(ids: held.sorted(), by: s.by)], no = refusal(commands, in: p)
        if no == nil, !commands.isEmpty, let done = applied(commands, to: p) { (out.commands, out.project) = done }
        out.limited = no != nil || s.why != nil
        if !out.limited { out.snappedTo = caught }
        out.label = no ?? "Slide " + Self.amount(s.by, rate)
        if no == nil { out.note = s.why ?? "to \(MainWindowController.format(c.start + s.by))" + (out.follow.isEmpty ? "" : "  " + out.follow.words) }
        // Refused it stays where it is, and the pictures show that.
        let by = no == nil ? s.by : .zero
        if p.tracks[t].kind == .overlay {
            // Where nothing touches it, its own first and last frame on what is under them now.
            let (first, last) = (clips[a], clips[b]), frame = rate.frameDuration
            showFilm(out.project, p.tracks[t], before.map { ($0.end + by - frame, name($0, p), "last frame") } ?? (first.start + by, name(first, p), "first frame"),
                     after.map { ($0.start + by, name($0, p), "first frame") } ?? (last.end + by - frame, name(last, p), "last frame"))
        } else if p.tracks[t].kind == .main { showCut(before, after, by: by, p, in: out.project, track: p.tracks[t]) }
        return out
    }
}
