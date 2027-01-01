import AppKit
import EditorCore
import EditorKit

/// What a key cuts or takes away is in view when it does.
extension TimelineView {
    /// Goes to these clips and returns how many are out of view all the same,
    /// because not all of them fit.
    func bringClips(_ ids: Set<EntityID>) -> Int {
        bring(rows.compactMap { r in
            let rects = r.track.clips.filter { ids.contains($0.id) }.map { clipRect($0, in: r) }
            return rects.first.map { first in .init(down: (first.minY, first.maxY), along: rects.map { ($0.minX - header, $0.maxX - header) }) }
        })
    }

    /// Goes to the playhead and the tracks it is to cut, and to what goes on that side of it.
    func bringCut(at t: Time, on tracks: [EntityID], taking side: DeleteToClipEdge.Side? = nil) {
        reveal([], upTo: t)
        _ = bring(rows.filter { tracks.contains($0.track.id) }.map { r in
            var part = (from: x(t) - 1, to: x(t) + 1)
            if let side, let i = r.track.clipIndex(containing: side == .left ? t - Time(ticks: 1) : t) {
                let c = clipRect(r.track.clips[i], in: r)
                part = side == .left ? (c.minX, x(t)) : (x(t), c.maxX)
            }
            return .init(down: (r.y + 2, r.y + r.height - 2), along: [(part.from - header, part.to - header)])
        })
    }

    /// Along the film and down the tracks, no further than it takes. Returns how many stay out of view.
    private func bring(_ rows: [BestView.Row]) -> Int {
        guard let sv = scrollView, window != nil else { return 0 }
        let now = sv.contentView.bounds, room = NSSize(width: now.width - header, height: now.height)
        guard room.width > 0, room.height > 0 else { return 0 }
        let (at, shown) = BestView.origin(of: rows, room: room, now: now.origin, end: NSPoint(x: bounds.width - now.width, y: bounds.height - now.height))
        if at != now.origin {
            sv.contentView.scroll(to: at)
            sv.reflectScrolledClipView(sv.contentView)
        }
        return rows.reduce(0) { $0 + $1.along.count } - shown
    }
}
