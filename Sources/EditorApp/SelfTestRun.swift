import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The parts of `ui.selfTest`, in the order all of it runs. This is the only
/// list: the tool's parameter, `scripts/check-app.py` and CI's `install` job
/// (`scripts/check-parts.py`) read it from the app. Each part makes a film of
/// its own, so it needs nothing another one left behind.
enum SelfTestPart: String, CaseIterable {
    /// From Welcome through every panel and place.
    case film
    /// The inspector's edges, the mouse and keys on the timeline, agents, menus and windows.
    case hands
}

extension MainWindowController {
    func selfTestTool() -> Tool {
        let w = AppBox(value: self), names = SelfTestPart.allCases.map(\.rawValue)
        return Tool("ui.selfTest", .manage, "Work the app window like a person, on a scratch project made from the given video: clicks, drags and trims on the timeline, snapping, scrubbing, every shortcut (play, steps, jumps, split, delete to edge, delete, undo, redo), the color, effect and transform sliders and the Accent panel. Reports each check. The open project is closed first and opened again at the end.", [
            Parameter("media", .string, "A video file to build the scratch project from", required: true),
            Parameter("part", .oneOf(names), "Only this part, about half of it; all of them, one after the other, without it"),
        ]) { _, args in
            let path = (try args.requiredString("media") as NSString).expandingTildeInPath
            let part = try args.string("part").flatMap(SelfTestPart.init)
            // The test works the window as a person does.
            return await EditContext.$current.withValue(EditContext(author: .person)) {
                await w.value.selfTest(media: path, parts: part.map { [$0] } ?? SelfTestPart.allCases)
            }
        }
    }

    private func selfTest(media path: String, parts: [SelfTestPart]) async -> JSONValue {
        var results: [JSONValue] = []
        let began = ContinuousClock.now
        // The app's log says how far it came, should it not come back.
        func log(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }
        func step(_ what: String) { log("self-test: \(what) after \((ContinuousClock.now - began).components.seconds) s") }
        runtime.keymap.lend(.capcut)
        defer { runtime.keymap.lend(nil) }
        let previous = await runtime.editor.session?.url, wasAt = (here, place.tab)
        for part in parts {
            // The only way to report a check, so each one belongs to a part. `at` shows where the time goes.
            func check(_ name: String, _ ok: Bool, _ detail: String) {
                let at = ((ContinuousClock.now - began) / .milliseconds(1)).rounded() / 1000
                results.append(.object(["check": .string(name), "ok": .bool(ok), "detail": .string(detail), "part": .string(part.rawValue), "at": .number(at)]))
                log("\(ok ? "ok" : "FAIL") \(name)")
            }
            _ = try? await call("project.close", [:])
            go(to: .edit, tab: "Clip")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).bombilla")
            switch part {
            case .film: await testFilm(path, in: dir, check)
            case .hands: await testAllHands(path, in: dir, check)
            }
            _ = try? await call("project.close", [:])
            step("\(part.rawValue) done")
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
            step("tried to put the scratch film in the Trash")
        }
        if let previous {
            _ = try? await call("project.open", ["path": .string(previous.path)])
            step("tried to open the earlier film")
        }
        go(to: wasAt.0, tab: wasAt.1.isEmpty ? nil : wasAt.1)
        step("back in place")
        let passed = results.filter { $0["ok"]?.boolValue == true }.count
        return .object(["passed": .number(Double(passed)), "failed": .number(Double(results.count - passed)), "checks": .array(results),
                        "ran": .array(parts.map { .string($0.rawValue) }), "parts": .array(SelfTestPart.allCases.map { .string($0.rawValue) })])
    }

    /// An empty upright film for a part to work on.
    func scratchProject(in dir: URL) async throws {
        _ = try await call("project.create", ["path": .string(dir.path), "name": .string("ui self-test"),
                                              "width": .number(1080), "height": .number(1920), "frameRate": .number(30)])
        _ = await until { self.project?.name == "ui self-test" }
    }

    /// The given video in the scratch project.
    func scratchMedia(_ path: String) async throws -> EntityID {
        let imported = try await call("media.import", ["paths": .array([.string(path)])])
        guard let id = imported["added"]?.arrayValue?.first?["id"]?.stringValue else { throw EditorError.invalid("the video did not import") }
        // The checks read up to 33 s into the file.
        let length = await currentProject()?.media.first { $0.id.raw == id }?.info.duration.seconds ?? 0
        guard length >= 34 else {
            throw EditorError.invalid("the self-test needs a video of at least 34 s; this one is \((length * 10).rounded() / 10) s", parameter: "media")
        }
        return EntityID(id)
    }

    /// The part `hands`. Its first section lays out the clips it wants itself.
    private func testAllHands(_ path: String, in dir: URL, _ check: (String, Bool, String) -> Void) async {
        do {
            try await scratchProject(in: dir)
            let asset = try await scratchMedia(path)
            try await testInspectorEdges(asset: asset, check)
            try await testDrags(asset: asset, check)
            try await testAgentPresence(check)
            try await testHands(asset: asset, check)
            try await testBlade(asset: asset, check)
            try await testPastes(asset: asset, check)
            try await testFine(asset: asset, check)
            try await testEdits(asset: asset, check)
            try await testGestures(asset: asset, check)
            try await testSteps(asset: asset, check)
            try await testLeaving(asset: asset, check)
            try await testHeld(asset: asset, check)
            try await testKeys(asset: asset, check)
            go(to: .edit, tab: "Clip")
            try await testMacCitizen(check)
            await testSkillPage(check)
        } catch {
            check("self-test ran to the end", false, "\(error)")
        }
        // Also after an error: these want the film as it is, and then none.
        if await runtime.editor.session != nil { await testClosing(check) }
        _ = try? await call("project.close", [:])
        await testNoProjectMenus(check)
    }

    /// The skill's own picker page, when the setting names it: a color
    /// set in the page and its save button (by id) set the accent, and
    /// the page's CSS is the editor's for it (a redesign that changes
    /// the math shows here).
    private func testSkillPage(_ check: (String, Bool, String) -> Void) async {
        guard accentTab.usesSkill else { return }
        showTab("Accent")
        accentTab.refresh()
        accentTab.skill.reloadNow()
        let loaded = await until(30) { self.accentTab.skill.ready }
        check("Accent tab loads the skill's picker page", loaded, accentTab.skill.noteText)
        let js = "(typeof S !== 'undefined' && typeof render === 'function' && document.getElementById('save')) ? (S.mode = 'grad', S.stops[0] = '#C0FFEE', S.stops[1] = '#7A3CFF', S.angle = 45, render(), document.getElementById('save').click(), 'clicked') : 'the page has no S, render or #save: update this check'"
        let said = await accentTab.skill.run(js)
        let saved = await until { await self.currentProject()?.accent?.acc == "#C0FFEE" }
        check("the skill's picker page saves the picked color", saved, "\(said) \(await currentProject()?.accent?.css ?? "none")")
        let same = accentTab.skill.lastCheck
        check("the page's CSS is the editor's for the same accent", same?.same == true,
              same.map { "page: \($0.page) | editor: \($0.editor)" } ?? "nothing saved")
    }
}
