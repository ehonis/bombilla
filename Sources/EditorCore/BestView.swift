import Foundation

/// Where a view has to be to show the most of some things that lie in rows,
/// like the selected clips on their tracks. All of it in points.
public enum BestView {
    public typealias Extent = (from: CGFloat, to: CGFloat)

    /// What lies in one row shares its height.
    public struct Row: Sendable {
        public var down: Extent
        public var along: [Extent]
        public init(down: Extent, along: [Extent]) { (self.down, self.along) = (down, along) }
    }

    /// Enough of it to tell what it is, or all of a short one.
    private static func need(_ s: Extent, _ room: CGFloat) -> CGFloat { min(24, s.to - s.from, room) }

    /// From where to where a view of this size can be to show enough of it.
    private static func range(_ s: Extent, _ room: CGFloat) -> Extent {
        let n = need(s, room)
        return (s.from + n - room, s.to - n)
    }

    private static func shows(_ s: Extent, at o: CGFloat, _ room: CGFloat) -> Bool {
        let r = range(s, room)
        return r.from < o + 0.5 && r.to >= o - 0.5
    }

    /// Where the view shows the most, both ways together, and how many that is. It stays
    /// where it is when it shows that many already. Else it leaves some space around them
    /// where it can, shows the most of them whole and goes no further than it takes.
    /// It can be from 0 to `end`.
    public static func origin(of rows: [Row], room: CGSize, now: CGPoint, end: CGPoint) -> (at: CGPoint, shown: Int) {
        var best = (at: now, shown: 0)
        guard room.width > 0, room.height > 0 else { return best }
        for y in places(rows.map(\.down), room.height, now: now.y, end: end.y) {
            let level = rows.filter { shows($0.down, at: y, room.height) }.flatMap(\.along)
            // Not even with all of them would it be more.
            guard level.count > best.shown else { continue }
            let (x, n) = along(level, room.width, now: now.x, end: end.x)
            if n > best.shown { best = (CGPoint(x: x, y: y), n) }
        }
        return best
    }

    /// The places worth a try, the better ones first: how many are in view changes only
    /// at the ends of the ranges, so one of these always shows the most.
    private static func places(_ spans: [Extent], _ room: CGFloat, now: CGFloat, end: CGFloat) -> [CGFloat] {
        let whole = spans.filter { $0.to - $0.from <= room }.map { ($0.to - room, $0.from) }
        func sorted(_ all: [CGFloat]) -> [CGFloat] {
            let w = counter(whole)
            return Set(all.map { max(0, min($0, end)) }).map { ($0, w($0), abs($0 - now)) }
                .sorted { ($1.1, $0.2, $0.0) < ($0.1, $1.2, $1.0) }.map(\.0)
        }
        let margin: CGFloat = 20
        return [now] + sorted(spans.flatMap { [$0.from - margin, $0.to + margin - room] })
            + sorted(spans.flatMap { let r = range($0, room); return [r.from, r.to] })
            + sorted(spans.map { range($0, room).to + 0.5 })
    }

    private static func along(_ spans: [Extent], _ room: CGFloat, now: CGFloat, end: CGFloat) -> (at: CGFloat, shown: Int) {
        let some = counter(spans.map { range($0, room) })
        var best = (at: now, shown: 0)
        for x in places(spans, room, now: now, end: end) {
            let n = some(x)
            if n > best.shown { best = (x, n) }
        }
        return best
    }

    /// How many of these ranges hold a place. Sorted, as ⌘A on a long film has thousands.
    private static func counter(_ r: [Extent]) -> (CGFloat) -> Int {
        let first = r.map(\.from).sorted(), last = r.map(\.to).sorted()
        /// How many of `sorted` are less than `v`.
        func below(_ sorted: [CGFloat], _ v: CGFloat) -> Int {
            var low = 0, high = sorted.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle] < v { low = middle + 1 } else { high = middle }
            }
            return low
        }
        return { below(first, $0 + 0.5) - below(last, $0 - 0.5) }
    }
}
