import AppKit
import EditorCore
import EditorKit

#if DEBUG
/// One part of the self-test on the project that is open, for work on that
/// part: seconds, where all of it takes minutes.
extension MainWindowController {
    func selfTestPartTools() -> [Tool] {
        let w = AppBox(value: self)
        return [Tool("ui.selfTestPart", .manage, "Debug-only: run one part of ui.selfTest on the open project. It edits that project.", [
            Parameter("part", .string, "keysComeBack, settings, refusedKey, escape or palette", required: true),
        ]) { _, args in
            let part = try args.requiredString("part")
            return try await EditContext.$current.withValue(EditContext(author: .person)) { try await w.value.selfTest(part: part) }
        }]
    }

    private func selfTest(part: String) async throws -> JSONValue {
        var results: [JSONValue] = []
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            results.append(.object(["check": .string(name), "ok": .bool(ok), "detail": .string(detail)]))
        }
        runtime.keymap.lend(.capcut)
        defer { runtime.keymap.lend(nil) }
        guard let app = NSApp.delegate as? AppDelegate else { return .null }
        switch part {
        case "keysComeBack": try await testKeysComeBack(check)
        case "settings": try await testSettings(app, check)
        case "refusedKey": try await testRefusedKey(check)
        case "escape": try await testEscape(check)
        case "palette": try await testPalette(check)
        default: throw EditorError.invalid("no part \(part)", parameter: "part")
        }
        return .object(["checks": .array(results)])
    }
}
#endif
