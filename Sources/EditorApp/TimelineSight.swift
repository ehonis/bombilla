import AppKit
import EditorCore
import EditorKit

/// What a key cuts or takes away is in view when it does.
extension TimelineView {
    /// Goes to these clips and returns how many are out of view all the same,
    /// because not all of them fit.
    func bringClips(_ ids: Set<EntityID>) -> Int {
        bring(rows.flatMap { r in r.track.clips.filter { ids.contains($0.id) }.map { clipRect($0, in: r) } })
    }

    /// Goes to the playhead and the tracks it is to cut, and to what goes on that side of it.
    func bringCut(at t: Time, on tracks: [EntityID], taking side: DeleteToClipEdge.Side? = nil) {
        reveal([], upTo: t)
        _ = bring(rows.filter { tracks.contains($0.track.id) }.map { r in
            var part = NSRect(x: x(t) - 1, y: r.y + 2, width: 2, height: r.height - 4)
            if let side, let i = r.track.clipIndex(containing: side == .left ? t - Time(ticks: 1) : t) {
                let c = clipRect(r.track.clips[i], in: r)
                (part.origin.x, part.size.width) = side == .left ? (c.minX, x(t) - c.minX) : (x(t), c.maxX - x(t))
            }
            return part
        })
    }

    /// Along the film and down the tracks, no further than it takes. Returns how many stay out of view.
    private func bring(_ rects: [NSRect]) -> Int {
        guard let sv = scrollView, window != nil else { return 0 }
        let now = sv.contentView.bounds, room = NSSize(width: now.width - header, height: now.height)
        guard room.width > 0, room.height > 0 else { return 0 }
        // The tracks first: which clips can be seen side by side depends on them.
        let y = Self.best(rects.map { ($0.minY, $0.maxY) }, room: room.height, now: now.minY, end: bounds.height - room.height)
        let level = rects.filter { Self.seen(($0.minY, $0.maxY), from: y, room: room.height) }
        let x = Self.best(level.map { ($0.minX - header, $0.maxX - header) }, room: room.width, now: now.minX, end: bounds.width - now.width)
        if x != now.minX || y != now.minY {
            sv.contentView.scroll(to: NSPoint(x: x, y: y))
            sv.reflectScrolledClipView(sv.contentView)
        }
        return rects.count - level.filter { Self.seen(($0.minX - header, $0.maxX - header), from: x, room: room.width) }.count
    }

    private typealias Span = (from: CGFloat, to: CGFloat)

    /// Enough of it to tell what it is, or all of a short one.
    private static func need(_ s: Span) -> CGFloat { min(24, s.to - s.from) }

    private static func seen(_ s: Span, from o: CGFloat, room: CGFloat) -> Bool {
        min(s.to, o + room) - max(s.from, o) >= need(s) - 0.5
    }

    /// Where a view of `room` shows the most of these: where it is, when it does that
    /// already, else the nearest place, with the most of them whole.
    private static func best(_ spans: [Span], room: CGFloat, now: CGFloat, end: CGFloat) -> CGFloat {
        let margin: CGFloat = 20
        func place(_ o: CGFloat) -> CGFloat { max(0, min(o, end)) }
        /// How many of `sorted` are less than `v`.
        func below(_ sorted: [CGFloat], _ v: CGFloat) -> Int {
            var low = 0, high = sorted.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle] < v { low = middle + 1 } else { high = middle }
            }
            return low
        }
        /// From where to where the view can be for each; sorted, as ⌘A on a long film has thousands.
        func counter(_ r: [Span]) -> (CGFloat) -> Int {
            let first = r.map(\.from).sorted(), last = r.map(\.to).sorted()
            return { below(first, $0 + 0.5) - below(last, $0 - 0.5) }
        }
        let some = counter(spans.map { ($0.from + need($0) - room, $0.to - need($0)) })
        let whole = counter(spans.filter { $0.to - $0.from <= room }.map { ($0.to - room, $0.from) })
        // The same place comes up for every clip of a track.
        let places = Set(spans.flatMap { [place($0.from - margin), place($0.to + margin - room)] })
        let scored = places.map { (at: $0, some: some($0), whole: whole($0)) }
        guard let most = scored.map(\.some).max(), most > some(now) else { return now }
        return scored.filter { $0.some == most }.max { ($0.whole, -abs($0.at - now)) < ($1.whole, -abs($1.at - now)) }?.at ?? now
    }
}
