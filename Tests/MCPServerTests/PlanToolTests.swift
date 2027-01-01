import EditorCore
import EditorKit
import Foundation
@testable import MCPServer
import Testing

@Suite struct PlanToolTests {
    func call(_ e: Editor, _ name: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await #require(ToolCatalog.named(name)).call(e, arguments: .object(args))
    }

    @Test func aPlanWithNoFootageIsReadableEverywhere() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-pl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = Editor(settings: try UserSettingsStore(directory: dir), prober: NoProber())
        let s = try await e.createProject(at: dir.appendingPathComponent("p").path, name: "Morning <run>", settings: ProjectSettings(width: 1080, height: 1920, frameRate: .fps30, dynamicRange: .sdr))
        let agent = EditContext(author: Author(kind: .agent, name: "helper", id: "1"))
        try await EditContext.$current.withValue(agent) {
            try await EditContext.recording {
                let cards = ["Shoes & laces", "The hill", "Coffee"].enumerated().map { i, what in
                    JSONValue.object(["name": .string("plan_add"), "args": .object(["what": .string(what), "shot": .string("close-up"), "length": .number(2.5), "mustHave": .bool(i == 0), "by": .string("someone else")])])
                }
                _ = try await call(e, "batch.apply", ["commands": .array(cards)])
                _ = try await call(e, "comment.add", ["text": .string("Which song?"), "time": .number(0)])
            }
        }
        let plan = try await call(e, "plan.get")
        #expect(plan["missing"]?.arrayValue?.count == 3 && plan["missingMustHaves"]?.arrayValue?.count == 1)
        // The session signs, whatever the caller says.
        let p = await s.project
        #expect(p.plan.allSatisfy { $0.by == "helper" } && p.comments[0].by == "helper")
        #expect(try await call(e, "comment.list")["comments"]?.arrayValue?.first?["by"]?.stringValue == "helper")
        #expect(try await call(e, "plan.compare")["summary"]?.stringValue == "3 cards, 3 missing (1 must-have) · planned 0:08, cut 0:00")

        let text = try #require(try await call(e, "plan.checklist")["text"]?.stringValue)
        #expect(text.hasPrefix("Morning <run>: 3 of 3 to film, 1 must-have\n\n- [ ] 1. Shoes & laces (MUST HAVE)\n      close-up · 2.5 s\n"))
        let page = dir.appendingPathComponent("list.html")
        _ = try await call(e, "plan.checklist", ["path": .string(page.path)])
        let html = try String(contentsOf: page, encoding: .utf8)
        #expect(html.contains("<b>1. Shoes &amp; laces</b>") && html.contains("Morning &lt;run&gt;") && !html.contains("<run>"))
        #expect(html.components(separatedBy: "type=\"checkbox\"").count == 4 && !html.contains("http"))
        await #expect(throws: EditorError.self) { try await call(e, "plan.checklist", ["path": .string(dir.appendingPathComponent("x.pdf").path)]) }
        _ = try await call(e, "plan.target", ["length": .number(6)])
        let id = JSONValue.string(p.plan[0].id.raw)
        _ = try await call(e, "plan.update", ["id": id, "shotOnDay": .bool(true)])
        _ = try await call(e, "comment.add", ["card": id, "text": .string("Can we shoot this earlier?")])
        let comparison = try await call(e, "plan.compare")
        #expect(comparison["target"] == .number(6) && comparison["cards"]?.arrayValue?.first?["shotOnDay"] == .bool(true))
        #expect(try await call(e, "comment.list")["comments"]?.arrayValue?.last?["card"] == id)
        #expect(try await call(e, "plan.checklist")["text"]?.stringValue?.contains("[x] 1.") == true)
        _ = try await call(e, "plan.add", ["what": .string("Maybe"), "suggest": .string("A cutaway"), "index": .number(1)])
        let after = try await call(e, "plan.get")["cards"]?.arrayValue ?? []
        #expect(after.map { $0["number"] } == [.number(1), nil, .number(2), .number(3)])
        #expect(after[2]["index"] == .number(2))
        let open = try #require(try await call(e, "plan.checklist", ["open": .bool(true)])["text"]?.stringValue)
        #expect(!open.contains("Shoes") && !open.contains("Maybe") && open.contains("2. The hill"))
        #expect(try await call(e, "plan.compare")["missing"]?.arrayValue?.count == 2)
        _ = try await call(e, "plan.checklist", ["path": .string(page.path)])
        let updated = try String(contentsOf: page, encoding: .utf8)
        #expect(updated.contains("2 of 3 to film") && updated.contains("<b>2. The hill</b>"))
        try await e.closeProject()
    }
}
