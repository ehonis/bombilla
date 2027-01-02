@testable import EditorCore
import Foundation
import Testing

@Suite struct ShotsToCutTests {
    private func s(_ t: Double) -> Time { Time(seconds: t) }

    /// Five shots: the first is in the cut, the second has no footage, and the plan is not in the order things were attached.
    private func project() throws -> Project {
        var p = Project(id: "p", name: "p", settings: ProjectSettings(width: 100, height: 100, frameRate: .fps30, dynamicRange: .sdr))
        p.tracks = [Track(id: "main", kind: .main, name: "Main"), Track(id: "over", kind: .overlay, name: "Over")]
        let picture = VideoInfo(width: 100, height: 200, frameRate: 30, codec: "hvc1")
        for n in ["a", "b", "c"] { p.media.append(MediaAsset(id: EntityID(n), path: "/\(n)", name: n, fingerprint: "", info: MediaInfo(duration: s(60), video: picture, audio: nil))) }
        p.media.append(MediaAsset(id: "voice", path: "/voice", name: "voice", fingerprint: "", info: MediaInfo(duration: s(60), video: nil, audio: AudioInfo(sampleRate: 48000, channels: 1, codec: ""))))
        p.media.append(MediaAsset(id: "still", path: "/still", name: "still", fingerprint: "", info: MediaInfo(duration: s(86400), video: picture, audio: nil), kind: .image))
        for i in 1...5 { try run(&p, AddCard(what: "Shot \(i)", id: EntityID("c\(i)"))) }
        p.tracks[0].clips = [Clip(id: "old", asset: "a", start: .zero, duration: s(4), sourceStart: s(20), sourceDuration: s(4))]
        try run(&p, AttachToCard(card: "c1", clips: ["old"]))
        try run(&p, AttachToCard(card: "c5", media: "still"))
        try run(&p, AttachToCard(card: "c4", media: "c", from: s(1), to: s(3.5)))
        try run(&p, AttachToCard(card: "c4", media: "a", from: s(40), to: s(41)))
        try run(&p, AttachToCard(card: "c3", media: "voice"))
        try run(&p, AttachToCard(card: "c3", media: "a", from: s(50), to: s(52), suggest: "maybe"))
        try run(&p, AttachToCard(card: "c3", media: "b", from: s(5), to: s(8)))
        return p
    }

    private func run(_ p: inout Project, _ c: any EditorCommand) throws {
        var c = c
        try c.prepare(in: p)
        try c.apply(to: &p)
    }

    @Test func filmedShotsGoInAfterTheCutInPlanOrder() throws {
        var p = try project()
        #expect(p.filmedShots().waiting.map(\.number) == [3, 4, 5])
        let old = p.tracks[0].clips[0]
        try run(&p, AddShotsToCut())
        let c = p.tracks[0].clips
        #expect(c.first == old && c.map(\.card) == ["c1", "c3", "c4", "c5"])
        // The first accepted take with a picture: not the sound, not the suggestion, not the second one.
        #expect(c.map(\.asset) == ["a", "b", "c", "still"])
        #expect(c.map(\.start) == [.zero, s(4), s(7), s(9.5)])
        #expect(c[1].sourceStart == s(5) && c[1].duration == s(3) && c[2].sourceStart == s(1) && c[2].duration == s(2.5))
        #expect(c[3].duration == s(MediaAsset.stillDefaultSeconds))
        #expect(p.comparePlan().rows.map(\.state) == [.inCut, .missing, .inCut, .inCut, .inCut] && p.filmedShots() == FilmedShots())
        #expect(throws: EditorError.self) { try run(&p, AddShotsToCut()) }
    }

    @Test func onlyTheGivenCardsInPlanOrderWhateverOrderTheyComeIn() throws {
        var p = try project()
        try run(&p, AddShotsToCut(cards: ["c5", "c3"]))
        #expect(p.tracks[0].clips.map(\.card) == ["c1", "c3", "c5"])
        #expect(throws: EditorError.self) { try run(&p, AddShotsToCut(cards: ["c4", "c1"])) }
        #expect(throws: EditorError.self) { try run(&p, AddShotsToCut(cards: ["nobody"])) }
        #expect(p.tracks[0].clips.count == 3)
    }

    /// What it did is in the journal: the same cards and the same ids each time.
    @Test func replayIsTheSame() throws {
        let p = try project()
        var c = AddShotsToCut()
        try c.prepare(in: p)
        #expect(c.cards == ["c3", "c4", "c5"] && c.start == s(4))
        let again = try CommandRegistry.decode(name: AddShotsToCut.name, arguments: CommandRegistry.encode(c), stored: true)
        var one = p, two = p
        try c.apply(to: &one)
        try again.apply(to: &two)
        #expect(one == two && Set(one.tracks[0].clips.map(\.id)).count == 4)
    }

    /// Takes, order and the time of the first are settled before the edit, on whole frames at any rate.
    @Test func everythingIsDecidedBeforeTheEdit() throws {
        for rate in [24, 25, 30, 60].compactMap { FrameRate(fps: $0) } {
            var p = try project()
            p.settings.frameRate = rate
            var c = AddShotsToCut()
            try c.prepare(in: p)
            #expect(c.takes == ["c3", "c4", "c5"].map { id in p.plan.first { $0.id == id }!.takes.first { $0.suggested == nil && $0.asset != "voice" }!.id })
            #expect(c.start == s(4).snapped(to: rate) && c.clips.count == 3)
            let stored = try CommandRegistry.encode(c)
            var one = p, two = p
            try CommandRegistry.decode(name: AddShotsToCut.name, arguments: stored, stored: true).apply(to: &one)
            try CommandRegistry.decode(name: AddShotsToCut.name, arguments: stored, stored: true).apply(to: &two)
            let new = one.tracks[0].clips.dropFirst()
            #expect(one == two && new.map(\.id) == c.clips && new.first?.start == c.start)
            #expect(zip(new, new.dropFirst()).allSatisfy { $0.end == $1.start } && new.allSatisfy { $0.start == $0.start.snapped(to: rate) && $0.end == $0.end.snapped(to: rate) })
        }
    }

    /// The take that was looked at is the one that goes in, or none.
    @Test func aCardWithAnotherTakeByThenIsRefused() throws {
        var p = try project()
        let was = p.filmedShots().waiting
        try run(&p, DetachFromCard(card: "c4", takes: [p.plan[3].takes[0].id]))
        let now = p, error = #expect(throws: EditorError.self) { try run(&p, AddShotsToCut(cards: was.map(\.card.id), takes: was.map(\.take.id))) }
        #expect(error?.code == .conflict && p == now)
    }

    /// A card with only sound, or with less than a frame, is not passed over in silence.
    @Test func footageThatCantBeAShotSaysWhy() throws {
        var p = try project()
        try run(&p, AddCard(what: "Sound", id: "c6"))
        try run(&p, AttachToCard(card: "c6", media: "voice"))
        try run(&p, AddCard(what: "Blink", id: "c7"))
        try run(&p, AttachToCard(card: "c7", media: "b", from: s(1), to: s(1.01)))
        #expect(p.filmedShots().unfit.map(\.number) == [6, 7] && p.filmedShots().unfit.map(\.reason) == [.noPicture, .tooShort])
        try run(&p, AddShotsToCut())
        #expect(p.filmedShots().waiting.isEmpty && p.filmedShots().unfit.count == 2)
        #expect(throws: EditorError.self) { try run(&p, AddShotsToCut()) }
    }

    /// Less than a frame is no shot, though rounding would make one of it. Exactly a frame is,
    /// wherever it starts and after its seconds went through JSON.
    @Test func aTakeNeedsAWholeFrame() throws {
        for rate in [24, 25, 30, 60].compactMap({ FrameRate(fps: $0) }) {
            var p = try project()
            p.settings.frameRate = rate
            let frame = rate.frameDuration.seconds, b = try p.asset("b")
            func fits(_ from: Double, _ length: Double) throws -> Bool {
                let attach = AttachToCard(card: "c2", media: "b", from: s(from), to: s(from + length))
                var q = p
                try run(&q, try CommandRegistry.decode(name: AttachToCard.name, arguments: CommandRegistry.encode(attach), stored: true))
                q = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(q))
                let filmed = q.filmedShots(), take = q.plan[1].takes[0]
                let waits = filmed.waiting.contains { $0.card.id == "c2" }
                #expect(waits != filmed.unfit.contains { $0.card.id == "c2" && $0.reason == .tooShort } && waits == q.hasFrame(of: b, take.range(of: b)))
                if waits {
                    try run(&q, AddShotsToCut(cards: ["c2"]))
                    #expect(q.tracks[0].clips.last!.duration >= rate.frameDuration)
                }
                return waits
            }
            for from in [0, 1, 1.0 / 3, 7.77, frame, 11 * frame, 59 * frame] {
                #expect(try fits(from, frame) && fits(from, 1.5 * frame))
                #expect(try !fits(from, 0.9 * frame) && !fits(from, 0.6 * frame) && !fits(from, 0.3 * frame))
            }
        }
    }

    @Test func aLockedMainTrackStaysAsItIs() throws {
        var p = try project()
        p.tracks[0].locked = true
        let was = p
        #expect(throws: EditorError.self) { try run(&p, AddShotsToCut()) }
        #expect(p == was)
    }
}
