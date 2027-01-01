import EditorCore
import EditorKit
import Foundation
import Testing

@Suite struct PlanSettingsTests {
    @Test func olderSettingsGetTemplatesAndChangesSurviveReopen() throws {
        let old = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(old.planTemplates.first?.shots == ["Opening", "Turn", "Ending"])
        #expect(old.planShotTypes.contains("Wide"))

        let home = tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try UserSettingsStore(directory: home)
        try store.set(key: "planTemplates", value: .array([.object([
            "name": .string("Pair"), "shots": .array([.string("Before"), .string("After")])
        ])]))
        try store.set(key: "planShotTypes", value: .array([]))
        let saved = try UserSettingsStore(directory: home).current
        #expect(saved.planTemplates.map(\.name) == ["Pair"])
        #expect(saved.planTemplates.first?.shots == ["Before", "After"])
        #expect(saved.planShotTypes.isEmpty)
    }
}
