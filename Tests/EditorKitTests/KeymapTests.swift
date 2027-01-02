import EditorCore
import EditorKit
import Foundation
import Testing

@Suite struct KeymapTests {
    @Test func movingAKeyChecksTheActionThatWouldLoseIt() throws {
        let store = KeymapStore(settings: try UserSettingsStore(directory: tempDir()))
        let q = try #require(store.current.binding(key: "q"))
        let shown = try store.current.displaced(by: q, at: "cmd+b")
        #expect(shown == [.init("cmd+b", "ui.split")])
        var changed = store.current
        let i = try #require(changed.bindings.firstIndex(of: shown[0]))
        changed.bindings[i].args = .object(["track": .string("other")])
        try store.save(changed)
        let before = try Data(contentsOf: store.url)
        #expect(throws: EditorError.self) { try store.replace(q, with: "cmd+b", displacing: shown) }
        #expect(try Data(contentsOf: store.url) == before)
        #expect(store.current.binding(key: "q") == q)
        #expect(store.current.binding(key: "cmd+b") == changed.bindings[i])
    }

    @Test func movingAKeyClearsEverySpellingInOneChange() async throws {
        let store = KeymapStore(settings: try UserSettingsStore(directory: tempDir()))
        var map = store.current
        let q = try #require(map.binding(key: "q"))
        map.bindings += [.init("Q", q.tool, q.args), .init("cmd+shift+b", "ui.split"), .init("shift+cmd+b", "ui.snap")]
        try store.save(map)
        let shown = try store.current.displaced(by: q, at: "shift+command+b")
        #expect(shown.count == 3)
        var changes = store.changes().makeAsyncIterator()
        try store.replace(q, with: "shift+command+b", displacing: shown)
        let saved = try JSONDecoder().decode(Keymap.self, from: Data(contentsOf: store.url))
        #expect(await changes.next() == saved)
        #expect(saved == store.current)
        #expect(saved.binding(key: "q") == nil)
        #expect(saved.bindings.filter { Keymap.normalize($0.key) == "shift+cmd+b" } == [.init("shift+cmd+b", q.tool, q.args)])
    }

    @Test func evenAMissingMacShortcutIsNeverOffered() throws {
        var map = Keymap.capcut
        map.bindings.removeAll { $0.key == "cmd+c" }
        let q = try #require(map.binding(key: "q"))
        #expect(map.binding(key: "cmd+c") != nil)
        #expect(throws: EditorError.self) { try map.displaced(by: q, at: "command+c") }
        #expect(throws: EditorError.self) { try map.displaced(by: q, at: "cmd+q") }
    }

    @Test func aMovedKeyStaysInItsPlaceAndAnotherActionOnTheOldOneStays() throws {
        let store = KeymapStore(settings: try UserSettingsStore(directory: tempDir()))
        var map = store.current
        let q = try #require(map.binding(key: "q")), place = try #require(map.bindings.firstIndex(of: q))
        map.bindings.append(.init("Q", "ui.snap"))
        try store.save(map)
        try store.replace(q, with: "ctrl+j")
        #expect(store.current.bindings[place] == .init("ctrl+j", q.tool, q.args))
        #expect(store.current.binding(key: "q")?.tool == "ui.snap")
    }

    @Test func aNewKeyAsksForItsHolder() throws {
        let store = KeymapStore(settings: try UserSettingsStore(directory: tempDir()))
        let new = Keymap.Binding("cmd+b", "clip.freezeFrame", .object(["time": .string("$playhead")]))
        #expect(throws: EditorError.self) { try store.add(new) }
        #expect(throws: EditorError.self) { try store.add(.init("cmd+q", "ui.snap")) }
        let holders = try store.current.holders(of: "command+b", for: new)
        #expect(holders == [.init("cmd+b", "ui.split")])
        try store.add(new, displacing: holders)
        #expect(store.current.binding(key: "cmd+b") == new)
        #expect(store.current.key(for: "ui.split") == nil)
    }

    @Test func aFunctionKeyCannotBeAShortcut() {
        #expect(!Keymap.canBePressed("\u{F708}"))
        #expect(!Keymap.canBePressed("tab"))
        #expect(Keymap.canBePressed("shift+left") && Keymap.canBePressed("cmd+=") && Keymap.canBePressed("ctrl+ö"))
    }
}
