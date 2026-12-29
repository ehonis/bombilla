import EditorCore
import EditorKit
import Foundation
import Testing
@testable import MCPServer
@testable import MediaEngine

/// Several connections on one project: each must have looked at what the
/// others did before it edits.
@MainActor
@Suite struct SeenTests {
    @Test func aConnectionLooksBeforeItEdits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-seen-\(UUID().uuidString)")
        let runtime = EditorRuntime(settings: try UserSettingsStore(directory: dir))
        let h = MCPHandler(editor: runtime.editor, tools: runtime.tools)
        func call(_ client: String, _ tool: String, _ args: [String: JSONValue] = [:]) async throws -> (JSONValue, String) {
            let r = await h.handle(message: .object(["jsonrpc": .string("2.0"), "id": .number(1), "method": .string("tools/call"),
                                                     "params": .object(["name": .string(tool), "arguments": .object(args)])]), client: client)
            let result = try #require(r?["result"])
            return (result["structuredContent"] ?? .null, result["isError"]?.boolValue == true ? result["content"]?.arrayValue?.first?["text"]?.stringValue ?? "?" : "")
        }
        _ = await h.handle(message: .object(["id": .number(1), "method": .string("initialize"),
                                             "params": .object(["clientInfo": .object(["name": .string("one")])])]), client: "1")
        var (_, error) = try await call("1", "project_create", ["path": .string(dir.appendingPathComponent("p").path), "preset": .string("reel")])
        #expect(error.isEmpty)
        // Its own project: it may edit at once, and again after its own edits.
        for n in ["Two", "Three"] { (_, error) = try await call("1", "track_add", ["kind": .string("overlay"), "name": .string(n)]); #expect(error.isEmpty, "\(error)") }
        (_, error) = try await call("2", "track_add", ["kind": .string("audio")])
        #expect(error.contains("look at the project first"), "\(error)")
        var (seen, _) = try await call("2", "project_get")
        #expect(seen["changedByOthers"] == nil, "a first look has no news")
        (_, error) = try await call("2", "track_add", ["kind": .string("audio")])
        #expect(error.isEmpty)
        (_, error) = try await call("1", "track_add", ["kind": .string("audio")])
        #expect(error.contains("another agent") && error.contains("track.add"), "\(error)")
        (seen, _) = try await call("1", "project_get")
        #expect(seen["changedByOthers"]?.arrayValue?.count == 1)
        (_, error) = try await call("1", "track_add", ["kind": .string("audio")])
        #expect(error.isEmpty)
        // Nothing but a look counts as having looked.
        let track = JSONValue.object(["kind": .string("audio")]).objectValue!
        (_, error) = try await call("2", "track_add", track.merging(["dryRun": .bool(true)]) { $1 })
        #expect(error.isEmpty)
        (_, error) = try await call("2", "media_import", ["paths": .array([])])
        (_, error) = try await call("2", "track_add", track)
        #expect(error.contains("another agent"), "\(error)")
        (_, error) = try await call("2", "hf_create", ["name": .string("Intro"), "duration": .number(1), "id": .string("scenes/intro")])
        #expect(error.contains("without /"), "\(error)")
        // A refused composition leaves nothing behind, so the retry works.
        let comp: [String: JSONValue] = ["name": .string("Intro"), "duration": .number(1), "id": .string("intro")]
        (_, error) = try await call("2", "hf_create", comp)
        #expect(error.contains("another agent"), "\(error)")
        _ = try await call("2", "project_get")
        (_, error) = try await call("2", "hf_create", comp)
        #expect(error.isEmpty, "\(error)")
        // Naming the revision is knowing it.
        (seen, _) = try await call("2", "project_get")
        let revision = await runtime.editor.session!.revision
        for args in [track.merging(["ifRevision": .number(Double(revision))]) { $1 }, track] {
            (_, error) = try await call("1", "track_add", args)
            #expect(error.isEmpty, "\(error)")
        }
        let (history, _) = try await call("1", "history_list")
        #expect(history["changes"]?.arrayValue?.first?["agent"]?.stringValue == "one")
        try await runtime.editor.closeProject()
    }
}
