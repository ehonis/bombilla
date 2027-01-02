import EditorCore
import Foundation
import Testing
@testable import EditorKit

/// One place says what a setting takes, and `set` asks it about what changes.
@Suite struct SettingRuleTests {
    private func store() throws -> UserSettingsStore { try UserSettingsStore(directory: tempDir()) }

    private func said(_ work: () throws -> Void) -> String? {
        do { try work(); return nil } catch { return (error as? EditorError)?.message ?? "\(error)" }
    }

    @Test func aPresetAndItsSettingTakeTheSameNumbers() throws {
        let store = try store(), name = try #require(store.current.exportPresets.keys.sorted().first)
        let numbers: [String: [Double]] = [
            "width": [1080, 1081, 14, 16, 8192, 8194], "height": [1920, 1921, 0], "videoBitrateMbps": [0, 0.05, 1000, 1000.5, -1], "audioBitrateKbps": [63, 64, 512, 513],
        ]
        for (field, all) in numbers {
            for n in all {
                var preset = store.current.exportPresets[name]!
                switch field {
                case "width": preset.width = Int(n)
                case "height": preset.height = Int(n)
                case "videoBitrateMbps": preset.videoBitrateMbps = n
                default: preset.audioBitrateKbps = Int(n)
                }
                let model = !preset.problems().isEmpty
                let setting = said { try store.set(key: "exportPresets.\(name).\(field)", value: .number(n)) } != nil
                #expect(model == setting, "\(field) \(n): the preset refuses \(model), the setting \(setting)")
            }
        }
        #expect(said { try store.set(key: "footage.previewMbps", value: .number(0.5)) } == nil)
        #expect(said { try store.set(key: "footage.previewMbps", value: .number(0)) } == "footage.previewMbps: must be above 0 and at most 1000")
    }

    /// A project's size is a command's rule and a preset's.
    @Test func aProjectPresetTakesTheSizesAProjectDoes() throws {
        let store = try store(), name = try #require(store.current.projectPresets.keys.sorted().first)
        for n in [1080, 1081, 2, 1, 16_384, 16_386] {
            let setting = said { try store.set(key: "projectPresets.\(name).width", value: .number(Double(n))) } != nil
            let model = !(ProjectSettings.sizes.contains(n) && n % 2 == 0)
            #expect(setting == model, "\(n)")
        }
    }

    @Test func anotherSpellingOfAKeyIsCheckedAllTheSame() throws {
        let store = try store(), before = store.current
        for key in ["cutRules.voiceLoudnessLUFS.", ".cutRules.voiceLoudnessLUFS", "cutRules..voiceLoudnessLUFS"] {
            #expect(said { try store.set(key: key, value: .number(12)) } == "cutRules.voiceLoudnessLUFS: must be from -70 to 0", "\(key)")
        }
        #expect(store.current == before)
    }

    @Test func everyValueThatChangesInAnObjectIsChecked() throws {
        let store = try store()
        guard case .object(var rules) = try #require(store.publicJSON()["cutRules"]) else { Issue.record("no cutRules"); return }
        rules["voiceLoudnessLUFS"] = .number(12)
        #expect(said { try store.set(key: "cutRules", value: .object(rules)) } == "cutRules.voiceLoudnessLUFS: must be from -70 to 0")
        rules["voiceLoudnessLUFS"] = .number(-15)
        #expect(said { try store.set(key: "cutRules", value: .object(rules)) } == nil)
        #expect(store.current.cutRules.voiceLoudnessLUFS == -15)
    }

    @Test func aNewPresetIsCheckedToo() throws {
        let store = try store(), old = try #require(store.publicJSON()["projectPresets"]?.objectValue?.values.first?.objectValue)
        var odd = old
        odd["width"] = .number(1081)
        #expect(said { try store.set(key: "projectPresets.square", value: .object(odd)) }?.contains("projectPresets.square.width") == true)
        odd["width"] = .number(1080)
        #expect(said { try store.set(key: "projectPresets.square", value: .object(odd)) } == nil)
    }

    @Test func anOldOddValueDoesNotBlockAnother() throws {
        let store = try store(), name = try #require(store.current.exportPresets.keys.sorted().first)
        // As a file that was edited by hand has it.
        try store.update { $0.cutRules.voiceLoudnessLUFS = 12; $0.exportPresets[name]?.width = 1081 }
        #expect(said { try store.set(key: "cutRules.joinFade", value: .number(0.02)) } == nil)
        guard case .object(var rules) = try #require(store.publicJSON()["cutRules"]) else { return }
        rules["joinFade"] = .number(0.03)
        #expect(said { try store.set(key: "cutRules", value: .object(rules)) } == nil)
        #expect(said { try store.set(key: "exportPresets.\(name).audioBitrateKbps", value: .number(128)) } == nil)
        #expect(store.current.cutRules.joinFade == 0.03 && store.current.cutRules.voiceLoudnessLUFS == 12)
    }

    @Test func theTokenIsNotSetWithTheRestOfMCP() throws {
        let store = try store(), token = store.current.mcp.token
        guard case .object(var mcp) = try #require(store.publicJSON()["mcp"]) else { Issue.record("no mcp"); return }
        mcp["port"] = .number(8123)
        #expect(said { try store.set(key: "mcp", value: .object(mcp)) } == nil)
        #expect(store.current.mcp.port == 8123 && store.current.mcp.token == token)
        mcp["token"] = .string("mine")
        #expect(said { try store.set(key: "mcp", value: .object(mcp)) } != nil)
        #expect(store.current.mcp.token == token)
    }

    @Test func aChangeIsToldToWhoFollows() async throws {
        let store = try store(), changes = store.changes()
        let heard = Task { for await _ in changes { return true }; return false }
        try store.set(key: "undoDepth", value: .number(77))
        #expect(await heard.value)
    }

    /// The one rule for what a key runs; nothing is run.
    @Test func aKeyRunsTheSameToolsInEverySpelling() {
        let names: Set<String> = ["clip.setSpeed", "settings.set", "player.step"]
        #expect(Keymap.tool("clip.setSpeed", among: names) == "clip.setSpeed")
        #expect(Keymap.tool("clip_setSpeed", among: names) == "clip.setSpeed")
        #expect(Keymap.tool("settings_set", among: names) == "settings.set")
        #expect(Keymap.tool("ui.split", among: names) == "ui.split" && Keymap.tool("ui_split", among: names) == "ui.split")
        for no in ["post.send", "post_send", "keymap.set", "keymap_set", "keymap.reset", "", "clip"] { #expect(Keymap.tool(no, among: names) == nil, "\(no)") }
    }
}
