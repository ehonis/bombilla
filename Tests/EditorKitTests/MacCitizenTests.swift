import EditorCore
import EditorKit
import Foundation
import Testing

@Suite struct MacCitizenTests {
    struct NoProbe: MediaProber {
        func probe(_ url: URL) async throws -> MediaInfo { MediaInfo(duration: .zero, video: nil, audio: nil) }
    }

    @Test func undoAndRedoStepNamesForPersonAndAgent() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-undo-names-\(UUID().uuidString).bombilla")
        defer { try? FileManager.default.removeItem(at: dir) }

        let session = try EditorSession.create(
            at: dir,
            project: Project(id: "p1", name: "Test", settings: ProjectSettings(width: 1080, height: 1920, frameRate: .fps60, dynamicRange: .sdr))
        )
        #expect(await session.undoStep == nil)
        #expect(await session.redoStep == nil)
        #expect(HistoryWords.actionTitle(verb: "Undo", step: nil) == "Undo")

        // Person step: add a marker.
        try await session.apply([AddMarker(time: Time(seconds: 2), name: "Intro")])
        let personUndo = await session.undoStep
        #expect(personUndo?.by == Author.Kind.person)
        #expect(personUndo?.commands == ["marker.add"])
        #expect(HistoryWords.actionTitle(verb: "Undo", step: personUndo) == "Undo add marker")

        // Agent run with a title across multiple steps.
        let agent = EditContext(author: Author(kind: .agent, name: "Claude", id: "claude-1"))
        try await EditContext.$current.withValue(agent) {
            await session.beginRun("grade footage")
            try await session.apply([AddTrack(kind: .overlay, name: "Titles")])
            try await session.apply([AddMarker(time: Time(seconds: 4), name: "Beat")])
        }
        let agentUndo = await session.undoStep
        #expect(agentUndo?.by == Author.Kind.agent)
        #expect(agentUndo?.agent == "Claude")
        #expect(agentUndo?.title == "grade footage")
        #expect(agentUndo?.commands == ["track.add", "marker.add"])
        #expect(HistoryWords.actionTitle(verb: "Undo", step: agentUndo) == "Undo Claude: grade footage")

        // Undoing the whole agent run moves it onto the redo stack with the same name.
        try await session.undo(whole: true)
        #expect(HistoryWords.actionTitle(verb: "Redo", step: await session.redoStep) == "Redo Claude: grade footage")
        #expect(HistoryWords.actionTitle(verb: "Undo", step: await session.undoStep) == "Undo add marker")
    }

    @Test func historyWordsSharesPhasingForSplitAndRepeats() {
        #expect(HistoryWords.actionTitle(verb: "Undo", step: .init(commands: ["timeline.split"], by: .person)) == "Undo split clip")
        #expect(HistoryWords.rowText(commands: ["timeline.split"], title: nil) == "Split clip")
        #expect(HistoryWords.rowText(commands: ["plan.add", "plan.add", "plan.add"], title: nil) == "Add plan card (3)")
        #expect(HistoryWords.rowText(commands: ["look.update"], title: "Grade footage") == "Grade footage: Adjust color")
    }

    /// Undo and the history show it as a menu shows words: short, lowercase, no period.
    @Test func everyCommandHasAShortName() {
        for c in CommandRegistry.all {
            let s = c.spec.short
            #expect(!s.isEmpty && s.count <= 28 && !s.hasSuffix(".") && s.first?.isLowercase == true, "\(c.name): \"\(s)\"")
        }
    }

    @Test func keymapStoreEmitsChangesOnSaveAndReset() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-keymap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = try UserSettingsStore(directory: dir)
        let store = KeymapStore(settings: settings)
        let stream = store.changes()

        var custom = store.current
        custom.bindings.append(.init("ctrl+k", "marker.add"))
        try store.save(custom)

        var iter = stream.makeAsyncIterator()
        let first = await iter.next()
        #expect(first?.bindings.contains { $0.key == "ctrl+k" && $0.tool == "marker.add" } == true)

        try store.reset()
        let second = await iter.next()
        #expect(second == .capcut)
    }

    @Test func changingAKeyChecksBothBindingsBeforeWriting() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = KeymapStore(settings: try UserSettingsStore(directory: dir))
        let q = try #require(store.current.binding(key: "q"))
        try store.replace(q, with: "ctrl+j")
        let moved = try #require(store.current.binding(key: "ctrl+j"))
        var map = store.current
        map.bindings.append(.init("q", q.tool, .object(["side": .string("right")])))
        try store.save(map)
        let before = store.current
        #expect(throws: EditorError.self) { try store.replace(q, with: nil) }
        #expect(throws: EditorError.self) { try store.replace(q, with: "ctrl+r") }
        #expect(throws: EditorError.self) { try store.replace(moved, with: "Q") }
        #expect(throws: EditorError.self) { try store.replace(moved, with: "cmd+q") }
        #expect(throws: EditorError.self) { try store.reset(ifUnchanged: Keymap.capcut.bindings) }
        #expect(store.current == before)
        try store.replace(moved, with: nil)
        #expect(store.current.binding(key: "ctrl+j") == nil)
        #expect(store.current.binding(key: "q") == before.binding(key: "q"))
    }

    @Test func keymapRefusesKeysThatStayWithTheMacOrCannotWork() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-keymap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(settings: try UserSettingsStore(directory: dir), prober: NoProbe()), store = KeymapStore(settings: editor.settings)
        let set = try #require(store.tools(validTools: { ["marker.add", "history.undo"] }).first { $0.name == "keymap.set" })
        func bind(_ key: String, _ tool: String? = "marker.add", _ args: JSONValue? = nil) async throws {
            var a: [String: JSONValue] = ["key": .string(key)]
            a["tool"] = tool.map(JSONValue.string)
            a["args"] = args
            _ = try await set.call(editor, arguments: .object(a))
        }
        for (key, says) in [("cmd+q", "Quit"), ("cmd+h", "Hide"), ("cmd+,", "Settings"), ("command+z", "Undo"), ("cmd+v", "Paste"), ("cmd+plus", "\"cmd+=\""), ("ctrl+", "is not a key"), ("hyper+k", "is not a key")] {
            do {
                try await bind(key)
                Issue.record("\(key) was taken")
            } catch { #expect("\(error)".contains(says), "\(key): \(error)") }
        }
        await #expect(throws: (any Error).self) { try await bind("cmd+z", nil) }
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
        // The usual binding of such a key, and any other key, a menu's too.
        try await bind("cmd+z", "history.undo", .object(["whole": .bool(true)]))
        try await bind("cmd+w")
        #expect(store.current.binding(key: "cmd+w")?.tool == "marker.add")
    }

    @Test func aSavedKeymapWithSuchAKeyStillOpens() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-keymap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = try UserSettingsStore(directory: dir)
        let old = Keymap(name: "custom", bindings: [.init("cmd+z", "marker.add"), .init("cmd+plus", "marker.add"), .init("k", "timeline.split")])
        let data = try JSONEncoder().encode(old)
        try data.write(to: dir.appendingPathComponent("keymap.json"))
        let store = KeymapStore(settings: settings)
        // Only free keys are added. K already belongs to the person's split.
        let added = Keymap.capcut.bindings.filter { $0.key != "k" }
        var migrated = old
        for tool in ["ui.place", "ui.mark", "player.shuttle", "ui.fullPicture", "ui.addCard", "ui.moveCard", "ui.copyGrade", "ui.pasteGrade"] {
            migrated.bindings += added.filter { $0.tool == tool }
        }
        migrated.bindings += added.filter { ["shift+cmd+b", "alt+cmd+a"].contains($0.key) }
        #expect(store.current == migrated)
        #expect(store.current.binding(key: "cmd+z")?.tool == "history.undo")
        #expect(store.current.binding(key: "k")?.tool == "timeline.split")
        #expect(store.current.binding(key: "cmd+plus") == nil)

        // A lent keymap takes every change; the file stays as it was.
        store.lend(.capcut)
        try store.save(Keymap(name: "test", bindings: []))
        try store.reset()
        #expect(store.current == .capcut)
        store.lend(nil)
        #expect(store.current == migrated)
        #expect(try Data(contentsOf: store.url) == data)
    }
}
