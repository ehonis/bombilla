import EditorCore
import Foundation
@testable import MediaEngine
import Testing

/// The volumes of a track as they are planned, without any sound: what the
/// mixer makes of them is worked out here, from what it was measured to do.
struct LaneTests {
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func one<T>(of all: [T]) -> T { all[Int(next() % UInt64(all.count))] }
        mutating func one(in n: UInt64) -> Bool { next() % n == 0 }
    }

    static let second = Time.ticksPerSecond
    /// From nothing to full.
    static let needs = Time(seconds: 0.025)
    /// A frame of every rate here is a whole number of these.
    static let tick = Time(ticks: second / 2400)

    static let rates: [Int] = [24, 30, 60]
    static let joins: [Double] = [0, 0, 0, 0.005, 0.05]
    static let lengths: [Int64] = [1, 1, 2, 3, 4, 8, 20]
    static let gaps: [Int64] = [0, 0, 0, 0, 1, 2, 3, 5]
    static let speeds: [Double] = [1, 1, 1.5]
    static let gains: [Double] = [-60, -12, 0, 0, 6, 12]
    static let fades: [Double] = [0, 0, 0, 0.005, 0.025, 0.08]

    /// Short clips, close together, often the next part of the same sound.
    static func film(_ dice: inout Dice) -> Track {
        let fps = dice.one(of: rates)
        let frame = FrameRate(fps: fps)!.frameDuration.ticks
        var t = Track(id: "sound", kind: .audio, name: "Sound"), at: Int64 = 0
        t.joinFade = Time(seconds: dice.one(of: joins))
        for i in 0..<12 {
            let frames = dice.one(of: lengths), gap = dice.one(of: gaps)
            var speed = dice.one(of: speeds), from = Time(seconds: Double(i) * 3)
            if let last = t.clips.last, !dice.one(in: 3) {
                from = last.sourceEnd
                if !dice.one(in: 3) { speed = last.speed }
            }
            at += i == 0 ? 0 : gap * frame
            var source = Int64(Double(frames * frame) * speed)
            // Almost its own speed, and so a made sound.
            if speed == 1, dice.one(in: 6) { source += max(1, source / 1200) }
            var c = Clip(id: EntityID("c\(i)"), asset: "a", start: Time(ticks: at), duration: Time(ticks: frames * frame), sourceStart: from, sourceDuration: Time(ticks: source))
            c.gainDB = dice.one(of: gains)
            c.muted = dice.one(in: 5)
            c.fadeIn = Time(seconds: dice.one(of: fades))
            c.fadeOut = Time(seconds: dice.one(of: fades))
            t.clips.append(c)
            at += frames * frame
        }
        return t
    }

    /// Everything wrong with how a track's clips are laid on lanes.
    static func wrong(_ t: Track) -> (wrong: [String], lanes: Int) {
        let places = SpeedRun.places(t.clips) { _ in SpeedRun.Source(path: "a", stamp: "1", channels: 2, rate: 48_000) }
        let all = CompositionBuilder.voices(t, places) { _ in true }
        let lanes = (all.map(\.lane).max() ?? 0) + 1
        var wrong: [String] = []

        /// Whether the sound of one clip goes on in the next.
        func goesOn(_ i: Int) -> Bool {
            guard i > 0 else { return false }
            let a = all[i - 1].clip, b = all[i].clip
            guard !a.muted, !b.muted, a.end == b.start, a.sourceEnd == b.sourceStart else { return false }
            if a.sourceDuration == a.duration, b.sourceDuration == b.duration { return true }
            guard let run = places[b.id]?.first?.run, run.part == .run else { return false }
            return run == places[a.id]?.first?.run
        }
        for (i, v) in all.enumerated() {
            let c = v.clip, half = Time(ticks: c.duration.ticks / 2)
            if c.fadeIn > .zero, v.rises < Time.min(half, c.fadeIn) { wrong.append("\(c.id): its fade in is cut short") }
            if c.fadeOut > .zero, v.falls < Time.min(half, c.fadeOut) { wrong.append("\(c.id): its fade out is cut short") }
            if goesOn(i), c.duration >= needs + needs, all[i - 1].clip.duration >= needs + needs, v.lane != all[i - 1].lane { wrong.append("\(c.id): a split clicks") }
        }
        for lane in 0..<lanes {
            let own = all.indices.filter { all[$0].lane == lane }
            let ramps = CompositionBuilder.ramps(own.map { all[$0] })
            for (a, b) in zip(ramps, ramps.dropFirst()) {
                if a.end > b.start { wrong.append("lane \(lane): two volumes from \(b.start.seconds)") }
                if a.end == b.start, a.to != b.from { wrong.append("lane \(lane): two volumes at \(b.start.seconds)") }
            }
            var boost: Float = 1
            for r in ramps { boost = max(boost, r.from, r.to) }

            // The mixer, after its volumes as fast as it can.
            let step = Float(tick.seconds / needs.seconds), near: Float = 0.0005
            var r = 0, stands = (ramps.first?.from ?? 0) / boost, asked = stands
            var at = Time.zero
            for i in own {
                let v = all[i], c = v.clip, joined = goesOn(i) && all[i - 1].lane == lane
                let fades = v.rises > .zero || joined
                let from = c.start + (fades ? Time.max(v.rises, needs) : .zero), to = c.end - v.falls
                while at < c.end {
                    while r < ramps.count, ramps[r].end <= at { asked = ramps[r].to / boost; r += 1 }
                    if r < ramps.count, ramps[r].start <= at {
                        let q = ramps[r], part = Float((at - q.start).seconds / (q.end - q.start).seconds)
                        asked = (q.from + (q.to - q.from) * part) / boost
                    }
                    if at > .zero { stands += min(step, max(-step, asked - stands)) }
                    if at == c.start, !joined, abs(stands - v.from / boost) > near { wrong.append("\(c.id): starts at \(stands * boost), not \(v.from)") }
                    if at >= from, at < to, abs(stands - v.gain / boost) > near {
                        wrong.append("\(c.id): \(stands * boost) at \(at.seconds), not \(v.gain)")
                        at = c.end
                        break
                    }
                    at = at + tick
                }
            }
        }
        return (wrong, lanes)
    }

    /// No clip is anywhere louder or softer than it is set because of another one.
    @Test func theMixerIsNeverAskedForMoreThanItCan() {
        var most = 0
        for seed in 0..<400 {
            var dice = Dice(state: UInt64(seed))
            let (wrong, lanes) = Self.wrong(Self.film(&dice))
            #expect(wrong == [], "film \(seed)")
            most = max(most, lanes)
        }
        // A lane is free again after 50 ms, which is three frames at 60 fps.
        #expect(most > 2 && most <= 4, "\(most) lanes")
    }
}
