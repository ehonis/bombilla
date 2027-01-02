@testable import EditorCore
import Testing

/// A shared look that one clip leaves, and an accent that reaches the film.
@Suite struct GradeTravelTests {
    @Test func aCopyTakesTheWholeLookAndLeavesTheOthersAlone() throws {
        var p = makeProject()
        for id in ["a", "b"] { try run(&p, AddClip(track: "main", asset: "cam", sourceDuration: s(4), id: EntityID(id))) }
        let clips: [EntityID] = ["a", "b"]
        try run(&p, CreateLook(name: "Morning", id: "look"))
        try run(&p, AssignLook(look: "look", tracks: ["main"]))
        try run(&p, AddPickedColor(look: "look", color: "#11EE33"))
        p.looks[0].exposure = 12
        p.looks[0].lut = LUTFile(name: "Spring", file: String(repeating: "a", count: 64) + ".cube")
        p.looks[0].curves = ["red": [[0, 0.2], [1, 1]]]
        let first = p.looks[0]
        var copy = DuplicateLook(look: "look", clips: [clips[0]])
        try copy.prepare(in: p)
        var again = p
        try copy.apply(to: &p)
        try copy.apply(to: &again)
        #expect(p == again, "the journal makes the same copy")

        let new = try #require(p.looks.last), id = try #require(copy.id)
        #expect(p.looks.count == 2 && p.looks[0] == first)
        #expect(p.tracks[0].clips[0].look == id && p.tracks[0].clips[1].look == nil)
        // The same grade, under ids of its own.
        var same = new
        same.id = first.id
        for i in same.picked.indices { same.picked[i].id = first.picked[i].id }
        #expect(same == first)
        #expect(new.picked.map(\.id) != first.picked.map(\.id))

        var change = UpdateLook(id: id)
        change.exposure = -30
        try run(&p, change)
        #expect(p.looks[0] == first)
        #expect(throws: EditorError.self) { try run(&p, DuplicateLook(look: "nope")) }
        #expect(throws: EditorError.self) { try run(&p, DuplicateLook(look: "look", id: "look")) }
    }

    private func film() -> Project {
        var p = makeProject()
        func layer(_ id: EntityID, _ params: [LayerParam]) {
            var a = p.media[0]
            a.id = id
            a.layer = CodeLayer(engine: .html, output: .frames, params: params)
            p.media.append(a)
        }
        layer("title", [LayerParam("color", .color, .text("#FFFFFF")), LayerParam("accent", .color, .text("#E8553D"))])
        layer("wipe", [LayerParam("Accent", .color, .text("#E8553D80"))])
        layer("plain", [LayerParam("color", .color, .text("#FFFFFF")), LayerParam("accent", .text, .text("#E8553D"))])
        layer("box", [LayerParam("fill", .color, .text("#00aaff"))])
        return p
    }

    private func colors(_ p: Project) -> [String] {
        p.media.compactMap(\.layer).flatMap { $0.params.compactMap(\.value.string) }
    }

    @Test func theAccentRecolorsTheLayersThatUseIt() throws {
        var p = film()
        #expect(p.accentLayers == 2 && p.accentInFilm == "#E8553D")
        let before = p.media
        try run(&p, SetAccent(mode: "solid", stops: ["#00AAFF"]))
        #expect(p.media == before, "only when asked to")

        // Now `box` holds the accent saved before, and follows it too.
        #expect(p.accentLayers == 3)
        try run(&p, SetAccent(mode: "gradient", stops: ["#112233", "#445566"], recolor: true))
        #expect(colors(p) == ["#FFFFFF", "#112233", "#11223380", "#FFFFFF", "#E8553D", "#112233"])
        #expect(p.accentLayers == 3)

        // The second color of a gradient keeps its place.
        p.media[p.media.count - 1].layer!.params[0].value = .text("#445566")
        try run(&p, SetAccent(mode: "three", stops: ["#AA0000", "#00BB00", "#0000CC"], recolor: true))
        #expect(colors(p) == ["#FFFFFF", "#AA0000", "#AA000080", "#FFFFFF", "#E8553D", "#00BB00"])
    }
}
