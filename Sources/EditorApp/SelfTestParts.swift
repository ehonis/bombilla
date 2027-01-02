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
            Parameter("part", .string, "keysComeBack, settings, refusedKey, messages, menus, compareFrame, filmDrop, escape or palette", required: true),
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
        case "messages": try await testMessages(app, check)
        case "menus": try await testMenus(app, check)
        case "compareFrame":
            _ = try await call("version.add", [:])
            _ = await until { self.project?.versions.count ?? 0 >= 2 }
            await testCompareFrame(check)
        case "filmDrop":
            guard let url = window?.representedURL else { break }
            _ = try await call("project.close", [:])
            await testFilmDrop(url, check)
        case "escape": try await testEscape(check)
        case "palette": try await testPalette(check)
        case _ where part.hasPrefix("settingsPicture:"): await showSettings(app, as: String(part.dropFirst("settingsPicture:".count)))
        default: throw EditorError.invalid("no part \(part)", parameter: "part")
        }
        return .object(["checks": .array(results)])
    }

    /// Puts the settings window in a state worth a picture.
    private func showSettings(_ app: AppDelegate, as state: String) async {
        app.showSettings(keys: state != "general" && state != "refused" && state != "advanced")
        guard let s = app.settingsWindow, let w = s.window else { return }
        _ = await front(w)
        func press(_ title: String) { w.contentView?.allSubviews.compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }?.performClick(nil) }
        switch state {
        case "refused": s.list.rows.first { $0.path == "cutRules.voiceLoudnessLUFS" }?.set(.number(12))
        case "advanced": press("Advanced")
        case "press":
            s.showKeys(select: "q")
            press("Change key…")
        case "add", "addAdvanced":
            if let old = w.attachedSheet { w.endSheet(old, returnCode: .cancel) }
            if state == "addAdvanced" { press("Advanced") }
            press("Add…")
            guard await until(2, { s.adding?.panel.isKeyWindow == true }), let sheet = s.adding else { return }
            (sheet.search.currentEditor() as? NSTextView)?.insertText("speed", replacementRange: NSRange(location: NSNotFound, length: 0))
            if state == "add" {
                sheet.recorder.listen()
                await Hands.press("cmd+b")
            }
        default: break
        }
    }
}
#endif
