import AppKit
import EditorCore
import EditorKit

/// The sound of a clip, shaped on the clip: a line for its volume over the
/// waveform and a handle for the fade at each end. They show on the clip under
/// the mouse and on selected ones, and every one is a `clip.setAudio`.
extension TimelineView {
    /// A volume line, or the fade at one end, and how far from its middle it was taken.
    struct SoundHandle {
        var fade: TrimClip.Edge?
        var grab: CGFloat = 0
    }

    /// How far the mouse goes from silence to the top of the fader: further
    /// than the line itself, so a decibel is a few points on a low track too.
    private static let travel = 160.0
    /// A fade of nothing is held this far in, beside the edge that trims.
    private static let rest: CGFloat = 14
    private static let knob: CGFloat = 4

    /// Where the sound is drawn in a clip: a strip at the bottom of a picture, all of a sound.
    func soundArea(_ rect: NSRect, sound: Bool) -> NSRect {
        let body = NSRect(x: rect.minX, y: rect.minY + nameHeight, width: rect.width, height: rect.height - nameHeight)
        return sound ? body.insetBy(dx: 0, dy: 3) : NSRect(x: body.minX, y: body.maxY - body.height * 0.36 - 1, width: body.width, height: body.height * 0.36)
    }

    private func lineY(_ gain: Double, _ area: NSRect) -> CGFloat {
        area.maxY - CGFloat(VolumeFader.standard.covering(gain).position(of: gain)) * area.height
    }

    /// The middle of the handle of a fade `width` wide, from its edge of the clip.
    private static func reach(_ width: CGFloat) -> CGFloat { width < rest * 2 ? rest + width / 2 : width }
    /// The fade whose handle is that far in.
    private static func width(_ reach: CGFloat) -> CGFloat { reach < rest * 2 ? max(0, reach - rest) * 2 : reach }

    /// Playback fades over half a clip at most.
    private func fade(_ c: Clip, _ edge: TrimClip.Edge) -> Time { Time.min(edge == .start ? c.fadeIn : c.fadeOut, Time(ticks: c.duration.ticks / 2)) }

    /// Short clips use the top corners. Even at half-length each knob
    /// stays on its own side and leaves the center of the gain line free.
    private func compact(_ c: Clip) -> Bool { CGFloat(c.duration.seconds) * pps <= 64 }

    private func knob(_ c: Clip, _ edge: TrimClip.Edge, _ rect: NSRect, _ area: NSRect) -> NSPoint {
        let width = CGFloat(fade(c, edge).seconds) * pps
        if compact(c) {
            let r = 6 + width * (1 - 26 / (CGFloat(c.duration.seconds) * pps))
            return NSPoint(x: edge == .start ? rect.minX + r : rect.maxX - r, y: rect.minY + nameHeight + 3)
        }
        let r = Self.reach(width)
        return NSPoint(x: edge == .start ? rect.minX + r : rect.maxX - r, y: area.minY + 2)
    }

    /// Room for both handles and the line between them.
    private func shapes(_ c: Clip) -> Bool {
        let width = CGFloat(c.duration.seconds) * pps
        return !c.muted && (width > 64 || width >= 44 && selection.contains(c.id))
    }

    func soundHandle(at p: CGPoint) -> SoundHandle? {
        // ⌥ picks up a copy wherever the clip is taken.
        guard p.y >= rulerBottom, tool == .select, !modifiers.contains(.option), let (r, c) = hit(p), !r.track.locked, (try? project?.asset(c.asset))?.info.audio != nil else { return nil }
        let rect = clipRect(c, in: r), area = soundArea(rect, sound: r.track.kind == .audio)
        guard shapes(c) else { return nil }
        let near = [TrimClip.Edge.start, .end].map { e in (e, knob(c, e, rect, area)) }.min { abs($0.1.x - p.x) < abs($1.1.x - p.x) }!
        if abs(near.1.x - p.x) <= 6, abs(near.1.y - p.y) <= 7 { return SoundHandle(fade: near.0, grab: p.x - near.1.x) }
        guard abs(lineY(c.gainDB, area) - p.y) <= 4, edge(at: p) == nil else { return nil }
        return SoundHandle()
    }

    /// Where the volume line or a fade of a clip is taken (the self-test).
    func soundPoint(_ id: EntityID, _ part: TrimClip.Edge?) -> NSPoint? {
        guard let r = rows.first(where: { $0.track.clips.contains { $0.id == id } }), let c = r.track.clips.first(where: { $0.id == id }) else { return nil }
        let rect = clipRect(c, in: r), area = soundArea(rect, sound: r.track.kind == .audio)
        return part.map { knob(c, $0, rect, area) } ?? NSPoint(x: rect.midX, y: lineY(c.gainDB, area))
    }

    // MARK: dragging

    /// The clips a volume line speaks for: with several selected, all of them.
    private func voices(_ id: EntityID, _ p: Project) -> [Clip] {
        let ids = selection.contains(id) ? selection : [id]
        return p.tracks.filter { !$0.locked }.flatMap { $0.clips.filter { c in c.id == id || ids.contains(c.id) && !c.muted && (try? p.asset(c.asset))?.info.audio != nil } }
    }

    func volumePlan(_ id: EntityID, _ p: Project) -> Plan? {
        guard let c = clip(id) else { return nil }
        let fader = VolumeFader.standard.covering(c.gainDB), up = Double(downPoint.y - dragPoint.y) / Self.travel
        var gain = fader.gain(at: max(0, fader.position(of: c.gainDB) + up))
        // As recorded is easy to find again; where it was taken it is what it was.
        if up == 0 { gain = c.gainDB } else if snaps, abs(gain) < 0.6 { gain = 0 }
        var out = Plan(project: p, clips: [id])
        let all = voices(id, p)
        // Back where it was, or not a tenth further: no step.
        if abs(gain - c.gainDB) >= 0.05 { louder(&out, all, by: gain - c.gainDB, p) }
        if gain == 0, let before = plan?.project.tracks.lazy.flatMap(\.clips).first(where: { $0.id == id })?.gainDB, before != 0 { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted) }
        out.label = Self.decibels(gain)
        out.note = all.count > 1 ? "\(all.count) clips, each by \(Self.decibels(gain - c.gainDB))" : gain == 0 ? "As recorded" : ""
        return out
    }

    /// Changes every clip by the same, those that end up alike in one command.
    private func louder(_ out: inout Plan, _ clips: [Clip], by: Double, _ p: Project) {
        let levels = Dictionary(grouping: clips) { min(24, max(-60, (($0.gainDB + by) * 10).rounded() / 10)) }
        let commands = levels.sorted { $0.key < $1.key }.compactMap { level, some -> SetClipAudio? in
            let ids = some.filter { $0.gainDB != level }.map(\.id)
            return ids.isEmpty ? nil : SetClipAudio(ids: ids, gainDB: level)
        }
        if !commands.isEmpty, let done = applied(commands, to: p) { (out.commands, out.project) = done }
    }

    static func decibels(_ g: Double) -> String { g == 0 ? "0 dB" : (g < 0 ? "−" : "+") + String(format: "%.1f dB", abs(g)) }

    /// A double click on the line: as recorded again.
    func resetVolume(of id: EntityID) {
        let session = owner?.openSession
        endDrag()
        owner?.start { [self] in
            await owner?.perform(in: session) { p in
                let ids = voices(id, p).filter { $0.gainDB != 0 }.map(\.id)
                return ids.isEmpty ? [] : [SetClipAudio(ids: ids, gainDB: 0)]
            }
        }
    }

    func fadePlan(_ id: EntityID, _ edge: TrimClip.Edge, _ grab: CGFloat, _ p: Project) -> Plan? {
        guard let c = clip(id) else { return nil }
        let end = edge == .start ? x(c.start) : x(c.end), mouse = dragPoint.x - grab
        let sign: CGFloat = edge == .start ? 1 : -1, reach = sign * (mouse - end)
        let pixels = CGFloat(c.duration.seconds) * pps
        guard pixels > 26 else { return nil }
        let width = compact(c) ? max(0, (reach - 6) / (1 - 26 / pixels)) : Self.width(reach)
        let (t, caught) = width > 0 ? snapped(freeTime(atX: end + sign * width), excluding: [id]) : (edge == .start ? c.start : c.end, nil)
        let half = Time(ticks: c.duration.ticks / 2).snapped(to: p.settings.frameRate), most = Time.min(half, c.duration - (edge == .start ? c.fadeOut : c.fadeIn))
        let wanted = edge == .start ? t - c.start : c.end - t, length = Time.max(.zero, Time.min(wanted, most))
        var out = Plan(project: p, clips: [id])
        if length != (edge == .start ? c.fadeIn : c.fadeOut), let done = applied([edge == .start ? SetClipAudio(ids: [id], fadeIn: length) : SetClipAudio(ids: [id], fadeOut: length)], to: p) { (out.commands, out.project) = done }
        if length == wanted, length > .zero { out.snappedTo = caught }
        let name = edge == .start ? "Fade in" : "Fade out"
        out.label = length == .zero ? "No \(name.lowercased())" : "\(name) " + String(format: "%.2f s", length.seconds)
        return out
    }

    // MARK: drawing

    /// How much quieter the sound is `at` seconds into the clip.
    func fadeLevel(_ c: Clip, at t: Double) -> Float {
        let fin = fade(c, .start).seconds, fout = fade(c, .end).seconds
        var level = 1.0
        if fin > 0, t < fin { level = t / fin }
        if fout > 0, c.duration.seconds - t < fout { level = min(level, (c.duration.seconds - t) / fout) }
        return level >= 1 ? 0 : Float(20 * log10(max(0.0001, level)))
    }

    /// Each fade as a slope; over it the sound is gone.
    func drawFades(_ c: Clip, in area: NSRect, _ light: NSColor) {
        guard c.fadeIn > .zero || c.fadeOut > .zero, area.height > 2 else { return }
        for edge in [TrimClip.Edge.start, .end] {
            let w = CGFloat(fade(c, edge).seconds) * pps
            guard w >= 1 else { continue }
            let from = edge == .start ? area.minX : area.maxX, to = edge == .start ? from + w : from - w
            let gone = NSBezierPath(), slope = NSBezierPath()
            gone.move(to: NSPoint(x: from, y: area.maxY))
            gone.line(to: NSPoint(x: to, y: area.minY))
            gone.line(to: NSPoint(x: from, y: area.minY))
            gone.close()
            NSColor.black.withAlphaComponent(0.45).setFill()
            gone.fill()
            slope.move(to: NSPoint(x: from, y: area.maxY))
            slope.line(to: NSPoint(x: to, y: area.minY))
            slope.lineWidth = 1.5
            light.setStroke()
            slope.stroke()
        }
    }

    func drawSoundHandles(_ c: Clip, in rect: NSRect, sound: Bool) {
        guard shapes(c) else { return }
        let area = soundArea(rect, sound: sound)
        var turning = false, fading: TrimClip.Edge?
        switch drag {
        case .volume(let id) where dragStarted: turning = id == c.id
        case .fade(let id, let e, _) where dragStarted: fading = id == c.id ? e : nil
        default: break
        }
        // Clear of the handles at the ends, where it is the edge that is taken.
        let y = lineY(c.gainDB, area).rounded(), line = NSRect(x: rect.minX + 11, y: y - 0.5, width: rect.width - 22, height: 1.5)
        NSColor.black.withAlphaComponent(0.5).setFill()
        line.insetBy(dx: 0, dy: -1).fill()
        (turning ? Theme.you : Theme.text).setFill()
        line.fill()
        for e in [TrimClip.Edge.start, .end] {
            let k = knob(c, e, rect, area), circle = NSRect(x: k.x - Self.knob, y: k.y - Self.knob, width: Self.knob * 2, height: Self.knob * 2)
            // The handle of a short fade stands further in than its slope: a line joins them.
            let w = CGFloat(fade(c, e).seconds) * pps
            if !compact(c), w >= 1, w < Self.rest * 2 {
                (fading == e ? Theme.you : Theme.text).setFill()
                NSRect(x: e == .start ? rect.minX + w : k.x, y: area.minY, width: Self.reach(w) - w, height: 1.5).fill()
            }
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(ovalIn: circle.insetBy(dx: -1.5, dy: -1.5)).fill()
            (fading == e ? Theme.you : Theme.text).setFill()
            NSBezierPath(ovalIn: circle).fill()
        }
    }

    /// The mark of a clip that is muted, before its name. Returns the room it takes.
    func drawMute(at p: NSPoint, _ ink: NSColor) -> CGFloat {
        guard let i = Theme.symbol("speaker.slash.fill", 9, ink) else { return 0 }
        i.draw(in: NSRect(x: p.x, y: p.y - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        return i.size.width + 4
    }
}
