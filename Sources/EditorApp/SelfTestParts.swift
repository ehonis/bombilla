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
            Parameter("part", .string, "keysComeBack, settings, refusedKey, messages, menus, compareFrame, filmDrop, escape, palette or shuttle; menuPicture:<menu, picture, clip or shapes>, picture:<state> and settingsPicture:<state> show one", required: true),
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
        case "shuttle": try await testShuttle(check)
        case _ where part.hasPrefix("settingsPicture:"): await showSettings(app, as: String(part.dropFirst("settingsPicture:".count)))
        case _ where part.hasPrefix("menuPicture:"):
            let png = await menuPicture(app, String(part.dropFirst("menuPicture:".count)))
            return .object(["png": png.map { .string($0.base64EncodedString()) } ?? .null])
        case _ where part.hasPrefix("picture:"): await showState(app, String(part.dropFirst("picture:".count)))
        default: throw EditorError.invalid("no part \(part)", parameter: "part")
        }
        return .object(["checks": .array(results)])
    }

    /// Opens a menu of the menu bar, or the one a right-click gives, and pictures it.
    private func menuPicture(_ app: AppDelegate, _ name: String) async -> Data? {
        guard await front(window), let content = window?.contentView else { return nil }
        func clicked(_ v: NSView, _ at: NSPoint) -> NSMenu? {
            NSEvent.mouseEvent(with: .rightMouseDown, location: v.convert(at, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window!.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1).flatMap { v.menu(for: $0) }
        }
        let shapes = NewFilm.shapes(runtime.editor.settings.current.projectPresets)
        let menu: NSMenu? = switch name {
        case "picture": clicked(playerView, NSPoint(x: playerView.bounds.midX, y: playerView.bounds.midY))
        case "clip": timeline.rows.lazy.filter { $0.track.kind == .main }.compactMap { r in r.track.clips.first.map { self.timeline.clipRect($0, in: r) } }.first.flatMap { clicked(timeline, NSPoint(x: $0.midX, y: $0.midY)) }
        case "shapes": shapes.menu
        default: NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == name }
        }
        guard let menu else { return nil }
        let shot = MenuShot(menu, of: self)
        shot.perform(#selector(MenuShot.take), with: nil, afterDelay: 0.6, inModes: [.common])
        menu.popUp(positioning: nil, at: NSPoint(x: 40, y: content.isFlipped ? 40 : content.bounds.maxY - 40), in: content)
        return withExtendedLifetime(shapes) { shot.png }
    }

    /// Puts the main window in a state worth a picture.
    private func showState(_ app: AppDelegate, _ state: String) async {
        if let old = window?.attachedSheet { window?.endSheet(old, returnCode: .cancel) }
        _ = await front(window)
        switch state {
        case "message", "details":
            await runTool("clip.setSpeed", .object(["ids": .array([.string("clip_nothere")]), "speed": .number(2)]))
            if state == "details" { toast.button?.1() }
        case "say": timeline.select([]); app.entries.first { ($0.representedObject as? AppDelegate.Entry)?.tool == "clip.detachAudio" }.map(app.runEntry)
        case "saved": await Hands.press("cmd+s")
        case "newFilm": app.newProject(nil)
        case "drop":
            guard let url = window?.representedURL else { return }
            _ = try? await call("project.close", [:])
            _ = await until(3) { self.project == nil && !self.welcome.isHidden }
            _ = draggingEntered(FakeDrag([url], in: window))
        case "compare":
            for _ in 0..<2 { _ = try? await call("version.add", [:]) }
            await compareVersions()
        default: break
        }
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

/// Pictures a menu while it is open, which holds up everything else, and closes it.
@MainActor private final class MenuShot: NSObject {
    private let menu: NSMenu, owner: MainWindowController, before = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
    var png: Data?

    init(_ menu: NSMenu, of owner: MainWindowController) { (self.menu, self.owner) = (menu, owner) }

    @objc func take() {
        let shown = NSApp.windows.first { $0.isVisible && !before.contains($0.windowNumber) }
        png = owner.windowServerPicture(shown).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        menu.cancelTrackingWithoutAnimation()
    }
}
#endif
