import EditorCore
import EditorKit
import Foundation
import Testing
@testable import MCPServer
@testable import MediaEngine

@MainActor
@Suite struct RuntimeTests {
    func runtime() throws -> EditorRuntime {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-r-\(UUID().uuidString)")
        return EditorRuntime(settings: try UserSettingsStore(directory: dir))
    }

    @Test func everyKeyBindingRunsAnExistingTool() throws {
        let r = try runtime()
        let names = Set(r.tools.map(\.name))
        for b in Keymap.capcut.bindings {
            // ui.* tools belong to the app window; ui.selfTest checks those keys.
            #expect(names.contains(b.tool) || b.tool.hasPrefix("ui."), "key \(b.key) runs unknown tool \(b.tool)")
        }
    }

    @Test func capcutKeysAreTheOnesTheOwnerAskedFor() {
        let k = Dictionary(uniqueKeysWithValues: Keymap.capcut.bindings.map { (Keymap.normalize($0.key), $0) })
        #expect(k["space"]?.tool == "player.toggle")
        #expect(k["cmd+b"]?.tool == "ui.split")
        #expect(k["q"]?.args?["side"]?.stringValue == "left")
        #expect(k["w"]?.args?["side"]?.stringValue == "right")
        #expect(k["home"]?.args?["to"]?.stringValue == "start")
        #expect(k["end"]?.args?["to"]?.stringValue == "end")
    }

    @Test func placeholdersAreFilled() {
        let b = Keymap.Binding("q", "timeline.deleteToEdge", .object(["time": .string("$playhead"), "ids": .string("$selection")]))
        let a = Keymap.capcut.arguments(for: b, playhead: Time(seconds: 2.5), selection: ["c1"])
        #expect(a["time"]?.doubleValue == 2.5)
        #expect(a["ids"]?.arrayValue == [.string("c1")])
    }

    /// The tracks of the selected clips, or the tool's own default when nothing is selected.
    @Test func selectedTracksAreFilledOrLeftOut() {
        let b = Keymap.Binding("x", "timeline.split", .object(["time": .string("$playhead"), "tracks": .string("$selectedTracks")]))
        let picked = Keymap.capcut.arguments(for: b, playhead: Time(seconds: 1), selection: ["c1"], selectedTracks: ["overlay1"])
        #expect(picked["tracks"]?.arrayValue == [.string("overlay1")])
        let none = Keymap.capcut.arguments(for: b, playhead: Time(seconds: 1), selection: [])
        #expect(none["tracks"] == nil, "no selection: the tool's default track")
        #expect(none["time"]?.doubleValue == 1)
    }

    @Test func keyNamesNormalize() {
        #expect(Keymap.normalize("Shift+Cmd+Z") == "shift+cmd+z")
        #expect(Keymap.normalize("command+option+b") == "alt+cmd+b")
    }

    /// Keys written before there were places get the places' keys once. One taken out after that stays out.
    @Test func aPlaceKeyThePersonRemovedStaysRemoved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-k-\(UUID().uuidString)")
        let settings = try UserSettingsStore(directory: dir)
        let file = dir.appendingPathComponent("keymap.json")
        func places(_ k: Keymap) -> Int { k.bindings.filter { $0.tool == "ui.place" }.count }

        try Data(#"{"name":"mine","bindings":[{"key":"space","tool":"player.toggle"}]}"#.utf8).write(to: file)
        let old = KeymapStore(settings: settings)
        #expect(places(old.current) == places(.capcut) && places(.capcut) > 4)

        var k = old.current
        k.bindings.removeAll { $0.tool == "ui.place" }
        try old.save(k)
        #expect(places(KeymapStore(settings: settings).current) == 0)
    }

    /// The largest whole numbers of a request are read as no number, and do not end the app.
    @Test func aWholeNumberThatIsTooLargeIsNone() throws {
        for (text, n) in [("9223372036854775807", nil), ("-9223372036854775808", Int.min), ("1e300", nil), ("2.5", nil), ("-12", -12), ("9007199254740991", 9_007_199_254_740_991)] as [(String, Int?)] {
            #expect(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)).intValue == n ?? nil, "\(text)")
        }
        let args = Args(["frames": .number(9.3e18)])
        #expect(throws: EditorError.self) { try args.int("frames") }
    }

    /// The same for the marks; a key that does something else already keeps it.
    @Test func keysFromBeforeTheMarksGetThemOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-k-\(UUID().uuidString)")
        let settings = try UserSettingsStore(directory: dir)
        func marks(_ k: Keymap) -> [String] { k.bindings.filter { $0.tool == "ui.mark" }.map(\.key) }
        try Data(#"{"name":"mine","knowsPlaces":true,"knowsPlayback":true,"bindings":[{"key":"o","tool":"player.toggle"}]}"#.utf8).write(to: dir.appendingPathComponent("keymap.json"))
        let store = KeymapStore(settings: settings)
        #expect(marks(store.current) == ["i", "alt+x"])
        let cards = store.current.bindings.filter { $0.tool == "ui.addCard" || $0.tool == "ui.moveCard" }
        #expect(cards.map(\.key) == ["cmd+n", "alt+cmd+left", "alt+cmd+right"])
        let grades = store.current.bindings.filter { $0.tool == "ui.copyGrade" || $0.tool == "ui.pasteGrade" }
        #expect(grades.map(\.key) == ["alt+cmd+c", "alt+cmd+v"])
        #expect(store.current.bindings.count == 10)
        #expect(store.current.binding(key: "o")?.tool == "player.toggle")
        var k = store.current
        #expect(store.current.binding(key: "shift+cmd+b")?.args == .object(["all": .bool(true)]))
        k.bindings.removeAll { $0.tool == "ui.mark" || $0.tool == "ui.split" || $0.tool == "ui.select" || cards.contains($0) || grades.contains($0) }
        try store.save(k)
        let reopened = KeymapStore(settings: settings).current
        #expect(marks(reopened).isEmpty)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        for flag in ["knowsPlaces", "knowsMarks", "knowsPlayback", "knowsCards", "knowsAllTracks", "knowsGrades"] {
            #expect(saved?[flag] as? Bool == true)
        }
        #expect(reopened.bindings == [.init("o", "player.toggle")])
    }

    @Test func oldKeysGetPlaybackOnlyWhereFreeAndOnlyOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-k-\(UUID().uuidString)")
        let settings = try UserSettingsStore(directory: dir)
        try Data(#"{"name":"mine","bindings":[{"key":"J","tool":"player.toggle"}]}"#.utf8).write(to: dir.appendingPathComponent("keymap.json"))
        let store = KeymapStore(settings: settings)
        var k = store.current
        #expect(k.bindings.filter { $0.tool == "player.shuttle" }.map(\.key) == ["k", "l"])
        k.bindings.removeAll { $0.tool == "player.shuttle" }
        try store.save(k)
        #expect(!KeymapStore(settings: settings).current.bindings.contains { $0.tool == "player.shuttle" })
    }

    @Test func allToolNamesAreValidForMCPAndUnique() throws {
        let names = try runtime().tools.map { MCPHandler.mcpName($0.name) }
        #expect(Set(names).count == names.count)
        for n in names { #expect(n.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil, "bad name \(n)") }
    }
}
