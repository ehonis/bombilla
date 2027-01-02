import AppKit
import EditorCore
import EditorKit

/// The ruler: times with the in and out marks on top, and under them a lane of
/// its own for markers and comments, so no name ever covers a time.
extension TimelineView {
    var rulerTop: CGFloat { scrollView?.contentView.bounds.minY ?? 0 }
    var rulerBottom: CGFloat { rulerTop + rulerHeight }
    var timesBottom: CGFloat { rulerTop + Self.timesHeight }

    /// The times' part of the ruler, which scrubs.
    static let timesHeight: CGFloat = 22

    var rulerY: CGFloat { timesBottom - 4 }
    /// The middle of the lane of markers and comments.
    var laneY: CGFloat { rulerTop + (Self.timesHeight + rulerHeight) / 2 }

    // MARK: in and out

    /// The marked range for what happens at the playhead: none when that is elsewhere.
    var rangeAtPlayhead: (start: Time, end: Time)? { markedRange.flatMap { $0.start <= playhead && playhead <= $0.end ? $0 : nil } }

    /// Sets one mark or both. One alone reaches to the end of the film, or from its start.
    func mark(in a: Time?, out b: Time?) throws {
        guard let p = project else { throw EditorError.invalid("Open or create a project first") }
        let end = p.duration
        guard end > .zero else { throw EditorError.invalid("There is nothing to mark yet: the film is empty") }
        if let a, let b, a >= b { throw EditorError.invalid("in must be before out") }
        func inFilm(_ t: Time) -> Time { Time.max(.zero, Time.min(t, end)).snapped(to: p.settings.frameRate) }
        var from = inFilm(a ?? markedRange?.start ?? .zero), to = Time.min(inFilm(b ?? markedRange?.end ?? end), end)
        if from >= to, b == nil { to = end }
        if from >= to, a == nil { from = .zero }
        guard from < to else { throw EditorError.invalid(from >= end ? "The film ends here, so there is nothing to mark" : to <= .zero ? "The film starts here, so there is nothing to mark" : "in and out are in the same frame") }
        markedRange = (from, to)
    }

    /// Both ends are in view, so the person sees all that a key does to it.
    func sees(_ m: (start: Time, end: Time)) -> Bool {
        window != nil && x(m.start) >= visibleRect.minX + header - 0.5 && x(m.end) <= visibleRect.maxX + 0.5
    }

    /// Scrolls to the range, and out when it is longer than the view.
    func bring(_ m: (start: Time, end: Time)) {
        guard let sv = scrollView else { return }
        let room = sv.contentSize.width - header - 60, wide = CGFloat((m.end - m.start).seconds) * pps
        if wide > room { zoom(by: room / wide) }
        sv.contentView.scroll(to: NSPoint(x: max(0, x(m.start) - header - 30), y: sv.contentView.bounds.origin.y))
        sv.reflectScrolledClipView(sv.contentView)
    }

    /// The tabs at the top of the ruler that move a mark. They lie inside the
    /// range, or outside one too short for both.
    private func tabs(_ m: (start: Time, end: Time)) -> (start: NSRect, end: NSRect) {
        let a = x(m.start), b = x(m.end), w: CGFloat = 10, inside = b - a >= w * 2 + 4
        return (NSRect(x: inside ? a : a - w, y: rulerTop, width: w, height: 14), NSRect(x: inside ? b - w : b, y: rulerTop, width: w, height: 14))
    }

    /// The mark that can be taken at `p`. The playhead's head goes before it:
    /// right after I the two are in the same place, and what comes next is to scrub on.
    func markEdge(at p: CGPoint) -> TrimClip.Edge? {
        guard let m = markedRange, p.y >= rulerTop, p.y < rulerTop + 17, p.x >= visibleRect.minX + header, abs(p.x - x(playhead)) > 6.5 else { return nil }
        let t = tabs(m)
        return t.start.insetBy(dx: -3, dy: -3).contains(p) ? .start : t.end.insetBy(dx: -3, dy: -3).contains(p) ? .end : nil
    }

    /// Where a mark is taken (the self-test).
    func markPoint(_ e: TrimClip.Edge) -> NSPoint? { markedRange.map(tabs).map { let r = e == .start ? $0.start : $0.end; return NSPoint(x: r.midX, y: r.midY) } }

    /// The mouse took one end of the range: `other` stays.
    func followMark(_ other: Time, _ grab: CGFloat) {
        let t = snapped(time(atX: dragPoint.x - grab), excluding: [], marks: false).time
        if t != other { markedRange = (Time.min(other, t), Time.max(other, t)) }
    }

    func drawMarks() {
        guard let m = markedRange else { return }
        let a = x(m.start), b = x(m.end)
        Theme.you.withAlphaComponent(0.22).setFill()
        NSRect(x: a, y: rulerTop, width: b - a, height: Self.timesHeight).fill()
        Theme.you.withAlphaComponent(0.07).setFill()
        NSRect(x: a, y: rulerBottom, width: b - a, height: bounds.height - rulerBottom).fill()
        Theme.you.setFill()
        NSRect(x: a, y: rulerTop, width: b - a, height: 2.5).fill()
        for (px, end) in [(a, false), (b, true)] {
            Theme.you.setFill()
            NSRect(x: end ? px - 1.5 : px, y: rulerTop, width: 1.5, height: Self.timesHeight).fill()
            // Thin over the tracks, where only the playhead is a full line.
            Theme.you.withAlphaComponent(0.45).setFill()
            NSRect(x: end ? px - 1 : px, y: timesBottom, width: 1, height: bounds.height - timesBottom).fill()
            Theme.you.setFill()
            let tab = end ? tabs(m).end : tabs(m).start
            NSBezierPath(roundedRect: tab, xRadius: 3, yRadius: 3).fill()
            Theme.onYou.withAlphaComponent(0.7).setFill()
            for dx in [-1.75, 0.75] { NSRect(x: tab.midX + dx, y: rulerTop + 4, width: 1, height: 6).fill() }
        }
    }

    // MARK: the lane

    struct LaneItem {
        /// Markers on one frame of the film share a flag, also when they were set at another frame rate. The first one named on it is the one a click takes.
        enum What { case marker([Marker]), comment(Comment, TimeRange) }
        var what: What
        /// From here to there it can be clicked.
        var from: CGFloat, to: CGFloat
        /// Where its time is.
        var x: CGFloat
        /// A marker's name.
        var name = NSRect.zero
    }

    /// What lies in the lane between two places, left to right. A name ends
    /// before the next thing, and a comment beside a marker stands after its flag.
    func laneItems(_ p: Project, from a: CGFloat, to b: CGFloat) -> [LaneItem] {
        let bubble: CGFloat = 13, widest: CGFloat = 220
        var all: [(x: CGFloat, what: LaneItem.What)] = []
        let rate = p.settings.frameRate
        for m in p.markers {
            let mx = x(m.time)
            guard mx > a - widest, mx < b + widest else { continue }
            if case .marker(let same)? = all.last?.what, same[0].time.snapped(to: rate) == m.time.snapped(to: rate) {
                // One without a name goes last: what the flag says first is what is taken.
                all[all.count - 1].what = .marker(same.filter { !$0.name.isEmpty } + (m.name.isEmpty ? [] : [m]) + same.filter(\.name.isEmpty) + (m.name.isEmpty ? [m] : []))
            } else { all.append((mx, .marker([m]))) }
        }
        let markers = all.count
        for (c, r) in comments { if x(r.end) > a - widest, x(r.start) < b + widest { all.append((x(r.start), .comment(c, r))) } }
        guard !all.isEmpty else { return [] }
        // Markers first where both are at one time.
        let order = all.indices.sorted { (all[$0].x, $0 < markers ? 0 : 1, $0) < (all[$1].x, $1 < markers ? 0 : 1, $1) }
        var out: [LaneItem] = [], i = 0, taken = -CGFloat.infinity
        while i < order.count {
            let at = all[order[i]]
            i += 1
            guard case .marker(let some) = at.what else {
                // Before a marker that is close it goes to the left of its time.
                let next = i < order.count && order[i] < markers ? all[order[i]].x : .infinity
                let from = next < at.x + bubble + 1 && at.x - bubble >= header ? at.x - bubble : at.x
                out.append(LaneItem(what: at.what, from: from, to: from + bubble, x: at.x))
                taken = from + bubble + 3
                continue
            }
            var free = max(at.x + 10, taken), beside: [LaneItem] = []
            while i < order.count, order[i] >= markers, all[order[i]].x < at.x + 10 {
                beside.append(LaneItem(what: all[order[i]].what, from: free, to: free + bubble, x: all[order[i]].x))
                free += bubble + 3
                i += 1
            }
            var item = LaneItem(what: at.what, from: at.x - 2, to: at.x + 9, x: at.x)
            let room = (i < order.count ? all[order[i]].x : .infinity) - 6 - free
            taken = free
            let name = Self.names(some), size = NSAttributedString(string: name, attributes: Self.markerText).size()
            // A letter and three dots say nothing.
            if !name.isEmpty, room >= min(ceil(size.width) + 1, 32) {
                item.name = NSRect(x: free, y: laneY - size.height / 2, width: min(ceil(size.width) + 1, widest, room), height: ceil(size.height))
            }
            out.append(item)
            out += beside
        }
        return out
    }

    /// "M4, M7"
    private static func names(_ some: [Marker]) -> String { some.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ") }

    private static var markerText: [NSAttributedString.Key: Any] { [.foregroundColor: Theme.text, .font: Theme.font(10.5, .medium)] }

    private func laneItem(at p: CGPoint) -> LaneItem? {
        guard p.y >= timesBottom, p.y < rulerBottom, let project else { return nil }
        let all = laneItems(project, from: p.x, to: p.x)
        // Where two crowd each other, the one whose middle is nearer.
        let near = all.filter { p.x >= $0.from - 2 && p.x <= $0.to + 2 }.min { abs(($0.from + $0.to) / 2 - p.x) < abs(($1.from + $1.to) / 2 - p.x) }
        return near ?? all.last { $0.name.insetBy(dx: -2, dy: -4).contains(p) }
    }

    /// The markers whose flag or name is at `p`: more than one when they are on the same frame.
    func markers(at p: CGPoint) -> [Marker] { if case .marker(let m) = laneItem(at: p)?.what { m } else { [] } }

    /// The one that is taken there: the first its flag names.
    func marker(at p: CGPoint) -> Marker? { markers(at: p).first }

    /// What the flag at a time says (the self-test).
    func flagName(at t: Time) -> String? {
        let some = markers(at: NSPoint(x: x(t) + 3, y: laneY))
        return some.isEmpty ? nil : Self.names(some)
    }

    func comment(at p: CGPoint) -> (comment: Comment, range: TimeRange)? { if case .comment(let c, let r) = laneItem(at: p)?.what { (c, r) } else { nil } }

    /// Where a comment's bubble is (the self-test clicks it).
    func commentPoint(_ id: EntityID) -> NSPoint? {
        guard let p = project, let at = comments.first(where: { $0.comment.id == id }).map({ x($0.range.start) }) else { return nil }
        let item = laneItems(p, from: at, to: at).first { if case .comment(let c, _) = $0.what { c.id == id } else { false } }
        return item.map { NSPoint(x: ($0.from + $0.to) / 2, y: laneY) }
    }

    func drawLane(_ dirty: NSRect, project p: Project) {
        Theme.raised.withAlphaComponent(0.45).setFill()
        NSRect(x: dirty.minX, y: timesBottom, width: dirty.width, height: rulerHeight - Self.timesHeight).fill()
        for item in laneItems(p, from: dirty.minX, to: dirty.maxX) {
            switch item.what {
            case .marker(let m): draw(m, item)
            case .comment(let c, let range): draw(c, range, item)
            }
        }
    }

    private func draw(_ m: [Marker], _ item: LaneItem) {
        let top = timesBottom + 3
        Theme.text.setFill()
        let flag = NSBezierPath()
        flag.move(to: NSPoint(x: item.x, y: rulerBottom))
        flag.line(to: NSPoint(x: item.x, y: top))
        flag.line(to: NSPoint(x: item.x + 8, y: top + 3.5))
        flag.line(to: NSPoint(x: item.x + 1.5, y: top + 7))
        flag.line(to: NSPoint(x: item.x + 1.5, y: rulerBottom))
        flag.close()
        flag.fill()
        Theme.text.withAlphaComponent(0.25).setFill()
        NSRect(x: item.x, y: rulerBottom, width: 1, height: bounds.height - rulerBottom).fill()
        if item.name.width > 0, fitsBesideArrow(item.name) {
            NSAttributedString(string: Self.names(m), attributes: Self.markerText).draw(with: item.name, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    private func draw(_ c: Comment, _ range: TimeRange, _ item: LaneItem) {
        (c.by == nil ? Theme.you : Theme.agent).setFill()
        let a = x(range.start), b = x(range.end), top = timesBottom + 3, left = item.from
        if b > a { NSRect(x: a, y: rulerBottom - 2, width: b - a, height: 2).fill() }
        NSBezierPath(roundedRect: NSRect(x: left, y: top, width: item.to - left, height: 9.5), xRadius: 2.5, yRadius: 2.5).fill()
        // Its tail is at its time, or as near as it stands.
        let foot = min(max(a, left + 1), item.to - 1), tail = NSBezierPath()
        tail.move(to: NSPoint(x: foot, y: top + 13))
        tail.line(to: NSPoint(x: foot < item.to - 6 ? foot + 5 : foot - 5, y: top + 9))
        tail.line(to: NSPoint(x: foot, y: top + 7))
        tail.close()
        tail.fill()
        Theme.onYou.setFill()
        for k in 0..<3 { NSBezierPath(ovalIn: NSRect(x: left + 2.5 + CGFloat(k) * 3, y: top + 3.75, width: 2, height: 2)).fill() }
    }

    // MARK: the times

    /// A time on the ruler, no finer than the ruler shows: "0:05", "1:02.5".
    static func short(_ t: Double, _ step: Double) -> String {
        let h = Int(t + 0.0001) / 3600, m = Int(t + 0.0001) / 60 % 60, s = max(0, t - Double(h * 3600 + m * 60))
        let seconds = step >= 1 ? String(format: "%02.0f", s) : step >= 0.1 && step != 0.25 ? String(format: "%04.1f", s) : String(format: "%05.2f", s)
        return h > 0 ? "\(h):" + String(format: "%02d", m) + ":" + seconds : "\(m):" + seconds
    }

    func fitsBesideArrow(_ label: NSRect) -> Bool { agentEdge?.intersects(label) != true }

    static func coversLabel(_ cap: CGFloat, _ room: NSRect) -> Bool {
        room.minX <= cap + 6 && room.maxX >= cap - 6
    }

    private static let timeText: [NSAttributedString.Key: Any] = [.foregroundColor: Theme.faint, .font: Theme.digits(10)]

    func drawRuler(_ dirty: NSRect) {
        let foot = timesBottom
        Theme.pane.setFill()
        NSRect(x: dirty.minX, y: rulerTop, width: dirty.width, height: rulerHeight).fill()
        // Pick a label step that keeps labels about 80 px apart.
        let steps: [Double] = [1.0 / 60, 1.0 / 30, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400]
        let step = steps.first { $0 * Double(pps) >= 80 } ?? 14400
        var t = (Double((dirty.minX - header) / pps) / step).rounded(.down) * step
        let seen = visibleRect, whole = dirty.minX <= seen.minX && dirty.maxX >= seen.maxX
        if whole { rulerLabels.removeAll(keepingCapacity: true) }
        let cap = x(playhead).rounded()
        let grips = markedRange.map(tabs)
        while header + CGFloat(t) * pps < dirty.maxX {
            if t >= 0 {
                let px = header + CGFloat(t) * pps
                Theme.controlHover.setFill()
                NSRect(x: px, y: foot - 6, width: 1, height: 6).fill()
                for k in 1..<4 { NSRect(x: px + CGFloat(step) * pps * CGFloat(k) / 4, y: foot - 3, width: 1, height: 3).fill() }
                let label = NSAttributedString(string: Self.short(t, step), attributes: Self.timeText)
                let origin = NSPoint(x: px + 4, y: foot - Self.timesHeight + 4)
                let room = NSRect(origin: origin, size: label.size()).insetBy(dx: -4, dy: 0)
                if whole { rulerLabels.append(room) }
                if room.minX >= seen.minX + header, room.maxX <= seen.maxX, !Self.coversLabel(cap, room),
                   grips.map({ !room.intersects($0.start) && !room.intersects($0.end) }) ?? true,
                   fitsBesideArrow(NSRect(origin: origin, size: label.size())) {
                    label.draw(at: origin)
                }
            }
            t += step
        }
    }
}
