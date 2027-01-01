import CoreGraphics
import Foundation
import Testing
@testable import EditorCore

/// Where the view goes to show the most of the selected clips.
@Suite struct BestViewTests {
    typealias Row = BestView.Row
    struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return state ^ (state >> 31) }
    }

    /// Counted one by one: 24 points of it each way, or all of a smaller one.
    func shown(_ rows: [Row], _ room: CGSize, _ at: CGPoint) -> Int {
        func sees(_ s: BestView.Extent, _ o: CGFloat, _ r: CGFloat) -> Bool { min(s.to, o + r) - max(s.from, o) >= min(24, s.to - s.from, r) }
        return rows.filter { sees($0.down, at.y, room.height) }.flatMap(\.along).filter { sees($0, at.x, room.width) }.count
    }

    @Test func twoClipsThatFitOnlyFromBetween() {
        // 3 s each with 3 s between them at 200 points a second.
        let r = BestView.origin(of: [Row(down: (42, 116), along: [(0, 600), (1200, 1800)])], room: CGSize(width: 778, height: 300), now: .zero, end: CGPoint(x: 1100, y: 0))
        #expect(r.shown == 2)
        #expect(r.at.x >= 446 && r.at.x <= 576)
    }

    @Test func fractionalZoomUsesTheSameHalfPointAtBothEnds() {
        let row = Row(down: (42, 116), along: [(0, 730.65), (1461.30, 2191.95)])
        let r = BestView.origin(of: [row], room: CGSize(width: 778, height: 300), now: .zero, end: CGPoint(x: 1500, y: 0))
        #expect(r.shown == 2)
        #expect(r.at.x > 706.8 && r.at.x <= 707.15)
    }

    @Test func twoTallTracksThatFitOnlyFromBetween() {
        let rows = [Row(down: (282, 518), along: [(100, 300)]), Row(down: (522, 758), along: [(0, 200)])]
        let r = BestView.origin(of: rows, room: CGSize(width: 778, height: 230), now: .zero, end: CGPoint(x: 0, y: 700))
        #expect(r.shown == 2)
        #expect(r.at.x == 0)
    }

    @Test func twoNeighborsWinOverThreeFarApart() {
        let rows = [Row(down: (42, 278), along: [(0, 100), (2000, 2100), (4000, 4100)]), Row(down: (762, 998), along: [(1000, 1300), (1300, 1600)])]
        let r = BestView.origin(of: rows, room: CGSize(width: 800, height: 300), now: .zero, end: CGPoint(x: 3400, y: 800))
        #expect(r.shown == 2)
        #expect(r.at.y > 400)
    }

    @Test func itStaysWhenNothingShowsMore() {
        let row = Row(down: (42, 116), along: [(0, 600), (2000, 2600)])
        let r = BestView.origin(of: [row], room: CGSize(width: 778, height: 300), now: CGPoint(x: 333, y: 7), end: CGPoint(x: 2000, y: 50))
        #expect(r.at == CGPoint(x: 333, y: 7) && r.shown == 1)
    }

    @Test func itLeavesSpaceAroundThemWhereItCan() {
        let r = BestView.origin(of: [Row(down: (42, 116), along: [(1000, 1100), (1300, 1400)])], room: CGSize(width: 778, height: 300), now: .zero, end: CGPoint(x: 2000, y: 0))
        #expect(r.at == CGPoint(x: 642, y: 0) && r.shown == 2)
    }

    /// Small timelines, each compared with every place the view can be.
    @Test func noOtherPlaceShowsMore() {
        var g = Random(state: 27)
        for n in 0..<400 {
            let room = CGSize(width: Int.random(in: 10...90, using: &g), height: Int.random(in: 10...70, using: &g))
            let wide = room.width + CGFloat(Int.random(in: 0...160, using: &g)), rows = rows(&g, wide: Int(wide))
            let high = max(room.height, rows.map(\.down.to).max() ?? 0), end = CGPoint(x: wide - room.width, y: high - room.height)
            let now = CGPoint(x: Int.random(in: 0...Int(end.x), using: &g), y: Int.random(in: 0...Int(end.y), using: &g))
            let r = BestView.origin(of: rows, room: room, now: now, end: end)
            var most = 0
            for x in 0...Int(end.x) { for y in 0...Int(end.y) { most = max(most, shown(rows, room, CGPoint(x: x, y: y))) } }
            #expect(r.shown == most && shown(rows, room, r.at) == most, "layout \(n): \(r), \(most) fit; \(rows), \(room), now \(now)")
            #expect(r.at.x >= 0 && r.at.x <= end.x && r.at.y >= 0 && r.at.y <= end.y)
            if shown(rows, room, now) == most { #expect(r.at == now, "layout \(n) moved for nothing") }
        }
    }

    func rows(_ g: inout Random, wide: Int) -> [Row] {
        var y = 10
        return (0..<Int.random(in: 1...4, using: &g)).map { _ in
            y += Int.random(in: 0...40, using: &g)
            let top = y
            y += Int.random(in: 5...60, using: &g)
            var x = 0, along: [BestView.Extent] = []
            while true {
                x += Int.random(in: 0...50, using: &g)
                let from = x
                x += Int.random(in: 1...60, using: &g)
                guard x <= wide else { break }
                along.append((CGFloat(from), CGFloat(x)))
            }
            return Row(down: (CGFloat(top), CGFloat(y)), along: along)
        }
    }

    /// Select all on a long film with every clip chosen.
    @Test func timedAllOfALongFilm() {
        let rows = (0..<6).map { k in Row(down: (CGFloat(k) * 76 + 42, CGFloat(k) * 76 + 114), along: (0..<500).map { (CGFloat($0) * 120, CGFloat($0) * 120 + 118) }) }
        let t = ContinuousClock().measure {
            let r = BestView.origin(of: rows, room: CGSize(width: 1500, height: 230), now: .zero, end: CGPoint(x: 58_500, y: 270))
            #expect(r.shown > 30)
        }
        print("all of 3000 clips on 6 tracks: \(t)")
        #expect(t < .milliseconds(500))
    }
}
