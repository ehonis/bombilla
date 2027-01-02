import AppKit
import EditorCore

/// Where the selected clips have keyframes: small diamonds along their lower
/// edge. A click goes to one.
extension TimelineView {
    private static let diamond: CGFloat = 6

    /// The moments of `c` with a key, each once, as the arrows of the inspector go to them.
    private func keyTimes(_ c: Clip) -> [Time] {
        guard let rate = project?.settings.frameRate else { return [] }
        let all = c.keyframes.values.joined().filter { $0.time >= c.sourceStart && $0.time <= c.sourceEnd }.map { k in
            Time.min((c.start + Time(ticks: Int64((Double((k.time - c.sourceStart).ticks) / c.speed).rounded()))).snapped(to: rate), c.end - rate.frameDuration)
        }
        return Set(all).sorted()
    }

    /// The middle of the diamond at `t`, whole in the clip also at its ends.
    private func diamondPoint(_ t: Time, _ rect: NSRect) -> NSPoint {
        NSPoint(x: min(max(x(t), rect.minX + 6), rect.maxX - 6), y: rect.maxY - 9)
    }

    func drawKeyframes(_ c: Clip, in rect: NSRect) {
        guard rect.width > 14, !c.keyframes.isEmpty else { return }
        for t in keyTimes(c) {
            let p = diamondPoint(t, rect), h = Self.diamond / 2
            guard p.x > visibleRect.minX + header - 4, p.x < visibleRect.maxX + 4 else { continue }
            func shape(_ h: CGFloat) -> NSBezierPath {
                let s = NSBezierPath()
                s.move(to: NSPoint(x: p.x, y: p.y - h))
                for (dx, dy) in [(h, 0), (0, h), (-h, 0)] as [(CGFloat, CGFloat)] { s.line(to: NSPoint(x: p.x + dx, y: p.y + dy)) }
                s.close()
                return s
            }
            // Dark around it, so it shows on any picture.
            NSColor.black.withAlphaComponent(0.6).setFill()
            shape(h + 2).fill()
            (t == playhead ? Theme.you : Theme.text).setFill()
            shape(h + 0.5).fill()
        }
    }

    /// The key whose diamond is at `p`: only a selected clip shows its own.
    func keyframe(at p: CGPoint) -> Time? {
        guard tool == .select, modifiers.isDisjoint(with: [.shift, .option, .command]), let (r, c) = hit(p), selection.contains(c.id), !c.keyframes.isEmpty else { return nil }
        let rect = clipRect(c, in: r)
        guard rect.width > 14 else { return nil }
        let near = keyTimes(c).map { ($0, diamondPoint($0, rect)) }.min { abs($0.1.x - p.x) < abs($1.1.x - p.x) }
        return near.flatMap { abs($0.1.x - p.x) <= 5 && abs($0.1.y - p.y) <= 6 ? $0.0 : nil }
    }

    /// Where the diamond of a clip's `index`th key is (the self-test).
    func keyPoint(_ id: EntityID, _ index: Int) -> NSPoint? {
        guard let r = rows.first(where: { $0.track.clips.contains { $0.id == id } }), let c = r.track.clips.first(where: { $0.id == id }) else { return nil }
        let times = keyTimes(c)
        return times.indices.contains(index) ? diamondPoint(times[index], clipRect(c, in: r)) : nil
    }
}
