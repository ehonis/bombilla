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
        #expect(p.accentLayers.count == 2 && p.accentInFilm == "#E8553D")
        let before = p.media
        try run(&p, SetAccent(mode: "solid", stops: ["#00AAFF"]))
        #expect(p.media == before, "only when asked to")

        // Now `box` holds the accent saved before, and follows it too.
        #expect(p.accentLayers.count == 3)
        try run(&p, SetAccent(mode: "gradient", stops: ["#112233", "#445566"], recolor: true))
        #expect(colors(p) == ["#FFFFFF", "#112233", "#11223380", "#FFFFFF", "#E8553D", "#112233"])
        #expect(p.accentLayers.count == 3)

        // The second color of a gradient keeps its place.
        p.media[p.media.count - 1].layer!.params[0].value = .text("#445566")
        try run(&p, SetAccent(mode: "three", stops: ["#AA0000", "#00BB00", "#0000CC"], recolor: true))
        #expect(colors(p) == ["#FFFFFF", "#AA0000", "#AA000080", "#FFFFFF", "#E8553D", "#00BB00"])
    }

    /// White in an accent says nothing about a white title.
    @Test func aColorWithoutAHueFollowsByNameAlone() throws {
        var p = film()
        p.accent = Accent(mode: .gradient, stops: ["#E8553D", "#FFFFFF"])
        #expect(p.accentLayers.map(\.id) == ["title", "wipe"], "by their control named accent")
        let new = Accent(mode: .gradient, stops: ["#E8553D", "#22CC88"])
        #expect(p.recolored(new).isEmpty, "nothing that follows wears the second color")
        p.media[p.media.count - 3].layer!.params[0].value = .text("#FFFFFF")
        #expect(p.recolored(new).map(\.id) == ["wipe"], "named accent, white is the accent's")
        try run(&p, SetAccent(mode: "gradient", stops: ["#00AAFF", "#22CC88"], recolor: true))
        #expect(colors(p) == ["#FFFFFF", "#00AAFF", "#22CC88", "#FFFFFF", "#E8553D", "#00aaff"])

        for gray in ["#FFFFFF", "#000000", "#808080", "#F7F5F2", "#FFFFFF80"] { #expect(!Accent.hasHue(gray), "\(gray)") }
        for hue in ["#E8553D", "#FFF2D8", "#102040"] { #expect(Accent.hasHue(hue), "\(hue)") }
    }

    // MARK: locked tracks

    private func two() throws -> Project {
        var p = makeProject()
        try run(&p, AddTrack(kind: .overlay, id: "over"))
        try run(&p, AddClip(track: "main", asset: "cam", sourceDuration: s(4), id: "zulu"))
        try run(&p, AddClip(track: "main", asset: "cam", sourceDuration: s(4), id: "alpha"))
        try run(&p, AddClip(track: "over", asset: "cam", start: s(1), sourceDuration: s(2), id: "mike"))
        try run(&p, CreateLook(name: "Morning", id: "look"))
        return p
    }

    private func code(_ p: Project, _ c: some EditorCommand) -> EditorError.Code? {
        var c = c
        do { try c.prepare(in: p); return nil } catch { return (error as? EditorError)?.code }
    }

    @Test func aLockedTrackKeepsItsGrades() throws {
        var p = try two()
        try run(&p, SetTrack(id: "over", locked: true))
        // One locked clip among others refuses the whole edit.
        #expect(code(p, AssignLook(look: "look", clips: ["zulu", "mike"])) == .locked)
        #expect(code(p, AssignLook(look: "look", tracks: ["over"])) == .locked)
        #expect(code(p, AssignLook(look: nil, clips: ["mike"])) == .locked)
        #expect(code(p, DuplicateLook(look: "look", clips: ["zulu", "mike"])) == .locked)
        #expect(code(p, AssignLook(look: "look", clips: ["zulu", "alpha"])) == nil)
        #expect(code(p, DuplicateLook(look: "look")) == nil)
        #expect(p.lockedTrack(of: ["zulu", "mike"]) != nil && p.lockedTrack(of: ["zulu"]) == nil)

        // A journal written before this refused still replays.
        try AssignLook(look: "look", clips: ["mike"]).apply(to: &p)
        #expect(p.wornLook("mike")?.id == "look")
        try DuplicateLook(look: "look", clips: ["mike"], id: "other").apply(to: &p)
        #expect(p.wornLook("mike")?.id == "other")
        #expect(code(p, RemoveLook(id: "other")) == .locked, "that would take it from the clip")
        #expect(code(p, RemoveLook(id: "look")) == nil)
    }

    // MARK: several clips

    @Test func theActiveClipIsTheOneUnderThePlayheadElseTheFirst() throws {
        let p = try two(), both: Set<EntityID> = ["alpha", "zulu"]
        #expect(p.activeFirst(both, at: s(1)) == ["zulu", "alpha"])
        #expect(p.activeFirst(both, at: s(5)) == ["alpha", "zulu"])
        #expect(p.activeFirst(both, at: s(60)) == ["zulu", "alpha"], "the first in the film, not by id")
        #expect(p.activeFirst(["alpha", "mike"], at: s(5)).first == "alpha")
        #expect(p.activeFirst(["alpha"], at: .zero) == ["alpha"] && p.activeFirst([], at: .zero).isEmpty)
    }

    @Test func aClipNobodySeesIsNotTheActiveOne() throws {
        var p = try two()
        let apart: Set<EntityID> = ["mike", "alpha"], stacked: Set<EntityID> = ["mike", "zulu"]
        #expect(p.activeFirst(apart, at: s(2)).first == "mike", "under the playhead")
        #expect(p.activeFirst(stacked, at: s(2)).first == "mike", "the topmost of two there")
        #expect(p.activeFirst(stacked, at: s(60)).first == "zulu", "elsewhere the first, not the topmost")
        try run(&p, SetTrack(id: "over", hidden: true))
        #expect(p.activeFirst(apart, at: s(2)).first == "alpha" && p.activeFirst(stacked, at: s(2)).first == "zulu")
        #expect(p.activeFirst(["mike"], at: s(2)) == ["mike"])
    }

    @Test func aTitleWithoutAGradeNeedsNoWords() throws {
        var p = film()
        try run(&p, AddTrack(kind: .overlay, id: "over"))
        for id in ["one", "two"] { try run(&p, AddClip(track: "main", asset: "cam", sourceDuration: s(4), id: EntityID(id))) }
        try run(&p, AddClip(track: "over", asset: "title", start: s(0), sourceDuration: s(4), id: "title_clip"))
        try run(&p, CreateLook(name: "Morning", id: "look"))
        try run(&p, AssignLook(look: "look", clips: ["one", "two"]))
        #expect(!p.needsWordsOnGrades(["one", "title_clip"]) && !p.needsWordsOnGrades(["one", "two", "title_clip"]))
        // No words, and still the title gets none of a look made for the footage.
        #expect(p.takingNewGrade(["one", "title_clip"]) == ["one"])
        // A new look for the title alone still goes to the title alone.
        #expect(p.needsWordsOnGrades(["title_clip", "one"]) && p.takingNewGrade(["title_clip", "one"]) == ["title_clip"])
        try run(&p, AssignLook(look: nil, clips: ["two"]))
        #expect(p.needsWordsOnGrades(["one", "two", "title_clip"]))
        try run(&p, CreateLook(name: "Evening", id: "other"))
        try run(&p, AssignLook(look: "look", clips: ["two"]))
        try run(&p, AssignLook(look: "other", clips: ["title_clip"]))
        #expect(p.needsWordsOnGrades(["one", "title_clip"]), "a title with a grade of its own")
    }

    @Test func aNewGradeDropsNobodysOwn() throws {
        var p = try two()
        #expect(p.takingNewGrade(["zulu", "alpha"]) == ["zulu", "alpha"] && !p.haveDifferentGrades(["zulu", "alpha"]))
        try run(&p, AssignLook(look: "look", clips: ["zulu"]))
        #expect(p.haveDifferentGrades(["alpha", "zulu"]))
        #expect(p.takingNewGrade(["alpha", "zulu"]) == ["alpha"])
        // A track's look is worn too.
        try run(&p, AssignLook(look: "look", tracks: ["over"]))
        #expect(p.wornLook("mike")?.id == "look" && !p.haveDifferentGrades(["zulu", "mike"]))
    }
}
