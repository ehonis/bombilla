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
        #expect(p.shotsToAdd().map(\.number) == [3, 4, 5])
        let old = p.tracks[0].clips[0]
        try run(&p, AddShotsToCut())
        let c = p.tracks[0].clips
        #expect(c.first == old && c.map(\.card) == ["c1", "c3", "c4", "c5"])
        // The first accepted take with a picture: not the sound, not the suggestion, not the second one.
        #expect(c.map(\.asset) == ["a", "b", "c", "still"])
        #expect(c.map(\.start) == [.zero, s(4), s(7), s(9.5)])
        #expect(c[1].sourceStart == s(5) && c[1].duration == s(3) && c[2].sourceStart == s(1) && c[2].duration == s(2.5))
        #expect(c[3].duration == s(MediaAsset.stillDefaultSeconds))
        #expect(p.comparePlan().rows.map(\.state) == [.inCut, .missing, .inCut, .inCut, .inCut] && p.shotsToAdd().isEmpty)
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
        #expect(c.cards == ["c3", "c4", "c5"])
        let again = try CommandRegistry.decode(name: AddShotsToCut.name, arguments: CommandRegistry.encode(c), stored: true)
        var one = p, two = p
        try c.apply(to: &one)
        try again.apply(to: &two)
        #expect(one == two && Set(one.tracks[0].clips.map(\.id)).count == 4)
    }

    @Test func aLockedMainTrackStaysAsItIs() throws {
        var p = try project()
        p.tracks[0].locked = true
        let was = p
        #expect(throws: EditorError.self) { try run(&p, AddShotsToCut()) }
        #expect(p == was)
    }
}
