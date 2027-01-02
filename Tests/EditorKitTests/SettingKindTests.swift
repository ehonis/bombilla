import EditorCore
import EditorKit
import Foundation
import Testing

@Suite struct SettingKindTests {
    private func leaves(_ v: JSONValue, _ path: String = "") -> [(String, JSONValue)] {
        guard case .object(let o) = v, !o.isEmpty else { return [(path, v)] }
        return o.flatMap { leaves($0.value, path.isEmpty ? $0.key : "\(path).\($0.key)") }
    }

    /// The window draws what this says, so no setting may be missing and no default refused.
    @Test func everySettingHasAKindThatTakesItsDefault() throws {
        let store = try UserSettingsStore(directory: tempDir()), kinds = store.current.kinds()
        for (path, value) in leaves(try store.publicJSON()) {
            let kind = try #require(kinds[path], "\(path) has no kind")
            #expect(kind.refusal(value) == nil, "\(path): \(kind.refusal(value) ?? "")")
            switch value {
            case .bool: #expect(kind == .flag, "\(path)")
            case .number: if case .number = kind {} else { Issue.record("\(path) is \(kind)") }
            case .string: #expect(kind != .json && kind != .flag, "\(path)")
            default: #expect(kind == .json, "\(path)")
            }
        }
        #expect(kinds["mcp.token"] == nil)
        #expect(kinds["timeline.landing"] == .choice(["makeRoom", "overwrite"]))
        #expect(kinds["exportPresets.reel.videoCodec"] == .choice(ExportPreset.VideoCodec.allCases.map(\.rawValue)))
        #expect(kinds["matte.quality"] == .choice(["fast", "balanced", "accurate"]))
    }

    @Test func aValueThatCannotWorkIsRefusedAndNothingIsWritten() throws {
        let store = try UserSettingsStore(directory: tempDir()), before = try Data(contentsOf: store.fileURL)
        let wrong: [(String, JSONValue, String)] = [
            ("matte.quality", .string("best"), "matte.quality: must be one of fast, balanced, accurate"),
            ("undoDepth", .number(2.5), "undoDepth: must be a whole number"),
            ("matte.shadow.opacity", .number(3), "matte.shadow.opacity: must be from 0 to 1"),
            ("timeline.snapping", .string("On"), "timeline.snapping: must be true or false"),
            ("export.stallSeconds", .number(0), "export.stallSeconds: must be 1 or more"),
        ]
        for (key, value, said) in wrong {
            #expect { try store.set(key: key, value: value) } throws: { ($0 as? EditorError)?.message == said }
        }
        #expect(try Data(contentsOf: store.fileURL) == before)
        try store.set(key: "matte.quality", value: .string("fast"))
        #expect(store.current.matte.quality == "fast")
    }
}
