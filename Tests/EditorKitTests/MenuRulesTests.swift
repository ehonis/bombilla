import EditorCore
import EditorKit
import Foundation
import Testing

/// The menus dim an item by rule; here each rule answers as the command does
/// when it is tried on a copy of the project.
@Suite struct MenuRulesTests {
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let frame = FrameRate.fps60.frameDuration

    /// A main, an overlay and an audio track of short clips with gaps here and there.
    static func project(_ d: inout Dice) -> Project {
        var p = Project(id: "p", name: "Rules", settings: ProjectSettings(width: 1080, height: 1920, frameRate: .fps60, dynamicRange: .sdr))
        let video = VideoInfo(width: 1080, height: 1920, frameRate: 30, codec: "hevc"), sound = AudioInfo(sampleRate: 48000, channels: 2, codec: "aac")
        p.media = [
            MediaAsset(id: "both", path: "/both.mov", name: "both", fingerprint: "", info: MediaInfo(duration: Time(seconds: 60), video: video, audio: sound)),
            MediaAsset(id: "silent", path: "/silent.mov", name: "silent", fingerprint: "", info: MediaInfo(duration: Time(seconds: 60), video: video, audio: nil)),
            MediaAsset(id: "sound", path: "/sound.wav", name: "sound", fingerprint: "", info: MediaInfo(duration: Time(seconds: 60), video: nil, audio: sound)),
        ]
        p.tracks = [TrackKind.main, .overlay, .audio].map { kind in
            var at = Time.zero
            let clips = (0..<Int.random(in: 0...5, using: &d)).map { i in
                at = at + Time(ticks: frame.ticks * Int64([0, 0, 1, 20].randomElement(using: &d)!))
                let length = Time(ticks: frame.ticks * Int64.random(in: 1...40, using: &d))
                let speed = Int64([1, 1, 2].randomElement(using: &d)!)
                defer { at = at + length }
                return Clip(id: EntityID("\(kind.rawValue)\(i)"), asset: kind == .audio ? "sound" : ["both", "both", "silent"].randomElement(using: &d)!,
                            start: at, duration: length, sourceStart: .zero, sourceDuration: Time(ticks: length.ticks * speed))
            }
            return Track(id: EntityID(kind.rawValue), kind: kind, name: kind.rawValue, locked: Int.random(in: 0..<6, using: &d) == 0, clips: clips)
        }
        return p
    }

    static func tried(_ tool: String, _ args: [String: JSONValue], on p: Project) -> Bool {
        do {
            var q = p, c = try CommandRegistry.decode(name: tool, arguments: JSONValue.object(args).data())
            try c.prepare(in: q)
            try c.apply(to: &q)
            return q != p
        } catch { return false }
    }

    @Test func rulesAnswerAsTheCommandsDo() throws {
        var d = Dice(state: 31), yes: [String: Int] = [:], no: [String: Int] = [:]
        for _ in 0..<1500 {
            let p = Self.project(&d), clips = p.tracks.flatMap(\.clips)
            let share = [0.2, 0.6, 1].randomElement(using: &d)!
            var ids = clips.map(\.id).filter { _ in Double.random(in: 0...1, using: &d) <= share }
            if Int.random(in: 0..<20, using: &d) == 0 { ids.append("elsewhere") }
            // Often right on a cut, where the rules are easiest to get wrong.
            let cuts = clips.map(\.start) + clips.map(\.end) + [.zero]
            let t = Bool.random(using: &d) ? cuts.randomElement(using: &d)! : Time(ticks: Self.frame.ticks * Int64.random(in: 0...180, using: &d))
            let on = [[], ["overlay"], ["main", "audio"]].randomElement(using: &d)! as [EntityID]
            let list = JSONValue.array(ids.map { .string($0.raw) }), at = JSONValue.number(t.seconds)
            var asks: [(String, [String: JSONValue])] = [
                ("clip.remove", ["ids": list]), ("clip.duplicate", ["ids": list]), ("clip.detachAudio", ["ids": list]),
                ("clip.copyTo", ["ids": list, "start": at]), ("clip.freezeFrame", ["time": at]), ("timeline.closeGaps", [:]),
                ("timeline.split", ["time": at, "tracks": .array(on.map { .string($0.raw) })]),
                ("marker.add", ["time": at]), ("version.add", [:]), ("track.add", ["kind": .string("audio")]),
            ]
            for by in [-1, 1] {
                let selection = Set(ids)
                let plan = try? HandEdit.nudge(selection, frames: by, in: p)
                let works = plan?.commands.isEmpty == false && plan?.why == nil
                let allowed = p.takes("ui.nudge", clips: selection, .object(["frames": .number(Double(by))]))
                #expect(allowed == works, "nudge \(by) on \(ids)")
            }
            asks += [-1, 1].map { ("clip.nudge", ["ids": list, "frames": .number($0)]) }
            asks += [0.5, 1, 1.22, 2].map { ("clip.setSpeed", ["ids": list, "speed": .number($0)]) }
            asks += ["left", "right"].map { ("timeline.deleteToEdge", ["time": at, "side": .string($0)]) }
            for (tool, args) in asks {
                let really = Self.tried(tool, args, on: p), rule = p.takes(tool, clips: Set(ids), at: t, on: on, .object(args))
                #expect(rule == really, "\(tool) \(args) at \(t.seconds) s on \(p.tracks)")
                if really { yes[tool, default: 0] += 1 } else { no[tool, default: 0] += 1 }
            }
        }
        // Each rule was asked where it holds and where it does not.
        for tool in ["clip.remove", "clip.duplicate", "clip.detachAudio", "clip.copyTo", "clip.nudge", "clip.setSpeed", "clip.freezeFrame",
                     "timeline.closeGaps", "timeline.split", "timeline.deleteToEdge"] {
            #expect((yes[tool] ?? 0) > 50 && (no[tool] ?? 0) > 50, "\(tool): \(yes[tool] ?? 0) yes, \(no[tool] ?? 0) no")
        }
    }
}
