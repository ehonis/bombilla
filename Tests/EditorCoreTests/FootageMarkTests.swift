import Foundation
import Testing
@testable import EditorCore

struct FootageMarkTests {
    @Test func marksTravelWithTheFileAndLandAtTheirOwnLength() throws {
        var p = makeProject()
        let old = try JSONEncoder().encode(p)
        #expect(try JSONDecoder().decode(Project.self, from: old).media[0].marks == nil)
        let mark = MarkMedia(id: "cam", from: s(2), to: s(5))
        try run(&p, CommandRegistry.decode(name: MarkMedia.name, arguments: CommandRegistry.encode(mark)))
        #expect(try p.differsOnlyLive(from: JSONDecoder().decode(Project.self, from: old)))
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let a = try saved.asset("cam")
        #expect(a.marks == TimeRange(start: s(2), duration: s(3)))
        let items = [Landing.Item(a, clip: "first", range: a.marks), Landing.Item(a, clip: "next", range: a.marks)]
        for c in Landing.addAtPlayhead(items, .zero, .makeRoom, ids: .init(), in: p) { try run(&p, c) }
        try run(&p, MarkMedia(id: "cam"))
        #expect(p.media[0].marks == nil)
        #expect(p.tracks[0].clips.map(\.start) == [s(0), s(3)])
        #expect(p.tracks[0].clips.map(\.sourceStart) == [s(2), s(2)])
        #expect(p.tracks[0].clips.map(\.duration) == [s(3), s(3)])
    }

    @Test func marksStayInsideASoundAndSpanAtLeastAFrame() throws {
        var p = makeProject()
        try run(&p, MarkMedia(id: "song", from: s(20)))
        #expect(try p.asset("song").marks?.end == s(30))
        for (a, b) in [(-1.0, 3.0), (20, 19), (29, 31), (0, 0.001)] {
            #expect(throws: EditorError.self) { try run(&p, MarkMedia(id: "song", from: s(a), to: s(b))) }
        }
    }
}
