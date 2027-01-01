import Testing
@testable import EditorCore

@Suite struct ResetLookTests {
    @Test func resetGradeKeepsTheSharedLookAndItsSwitch() throws {
        var p = makeProject()
        try run(&p, CreateLook(name: "Morning", id: "look"))
        try run(&p, AssignLook(look: "look", tracks: ["main"]))
        try run(&p, AddPickedColor(look: "look", color: "#11EE33"))
        p.looks[0].enabled = false
        p.looks[0].curves = ["red": [[0, 0.2], [1, 1]]]
        p.looks[0].lut = LUTFile(name: "Spring", file: String(repeating: "a", count: 64) + ".cube")
        p.looks[0].glowTint = "#FFFEDD"
        p.looks[0].hsl = ["blue": HSLAdjust(hue: 1)]
        for s in Look.sliders { p.looks[0][slider: s.name] = 3 }
        var byTab = p
        for tab in ResetLook.Tab.allCases {
            let was = byTab.looks[0]
            try run(&byTab, ResetLook(id: "look", tab: tab))
            #expect(byTab.looks[0] != was)
            #expect(byTab.looks[0].lut == (tab == .curves ? nil : was.lut))
            #expect(byTab.looks[0].picked == (tab == .hsl ? [] : was.picked))
        }
        try run(&p, ResetLook(id: "look"))
        var neutral = Look(id: "look", name: "Morning")
        neutral.enabled = false
        #expect(p.looks == [neutral])
        #expect(p.tracks[0].look == "look")
        #expect(p == byTab)
    }
}
