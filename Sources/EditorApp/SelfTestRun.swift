import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The parts of `ui.selfTest`, in the order all of it runs. This is the only
/// list: the tool's parameter, `scripts/check-app.py` and CI's `install` job
/// (`scripts/check-parts.py`) read it from the app. Each part makes a film of
/// its own, so it needs nothing another one left behind.
enum SelfTestPart: String, CaseIterable {
    /// From Welcome through every panel, Color, Plan and the places.
    case film
    /// Share, Footage and a lost file, then the mouse and keys on the inspector and timeline, agents, menus and windows.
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
            // The window hears of it a moment later, and then goes to Edit: not in the middle of a check.
            _ = await until(10) { self.project == nil && self.openSession == nil }
            go(to: .edit, tab: "Clip")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString).bombilla")
            switch part {
            case .film: await testFilm(path, in: dir, check)
            case .hands: await testHands(path, in: dir, check)
            }
            _ = try? await call("project.close", [:])
            step("\(part.rawValue) done")
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
            step("tried to put the scratch film in the Trash")
        }
        if let previous {
            _ = try? await call("project.open", ["path": .string(previous.path)])
            // In the window too, or the next run closes it while it is still on its way.
            _ = await until(10) { self.project != nil && self.openSession?.url.path == previous.path }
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

    /// A film as it is after some work, for a part that does not start with an empty one: three clips, an overlay, a
    /// picture at 1 s, words, and an export. Also gives the picture's file and the exported one, both to use up.
    func scratchFilm(_ path: String, in dir: URL) async throws -> (asset: EntityID, picture: URL, movie: URL) {
        try await scratchProject(in: dir)
        let asset = try await scratchMedia(path), files = FileManager.default, name = "bombilla-uitest-\(UUID().uuidString)"
        func file(_ type: String) -> URL { files.temporaryDirectory.appendingPathComponent("\(name).\(type)") }
        let picture = file("png"), movie = file("mp4"), words = file("json")
        _ = try await stage(asset)

        let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in NSColor.systemPink.setFill(); r.fill(); return true }
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try rep.representation(using: .png, properties: [:])?.write(to: picture) }
        _ = try await call("player.seek", ["time": .number(1)])
        if let session = openSession { await importAndAppend([picture], in: session) }

        // The Words panel hides its search while there are none.
        let list = (0..<60).map { "{\"text\": \"w\($0)\", \"start\": \($0), \"end\": \(Double($0) + 0.6)}" }.joined(separator: ",")
        try Data("{\"words\": [\(list)]}".utf8).write(to: words)
        defer { try? files.trashItem(at: words, resultingItemURL: nil) }
        _ = try await call("transcript.import", ["asset": .string(asset.raw), "path": .string(words.path)])
        _ = await until(5) { !self.wordsPanel.words.isEmpty }
        // Share lists it, and knows from it whether the cut has changed since.
        await startExport(path: movie.path, preset: "lesson", overwrite: true, reveal: false)
        guard files.fileExists(atPath: movie.path) else { throw EditorError(.io, "the scratch film did not export: \(message?.0 ?? "")") }
        // At an edge: what goes in at the playhead would cut a clip in two elsewhere.
        _ = try await call("player.seek", ["time": .number(0)])
        await rest()
        return (asset, picture, movie)
    }

    /// Waits until the film's first picture is made and the window answers in time. An app that has only just
    /// opened is busy with its first film for a moment, and a click then comes later than a check waits for it.
    private func rest() async {
        let began = ContinuousClock.now
        var calm = 0, longest = Duration.zero
        while calm < 10, ContinuousClock.now - began < .seconds(20) {
            let t = ContinuousClock.now
            try? await Task.sleep(for: .milliseconds(50))
            let took = ContinuousClock.now - t
            longest = max(longest, took)
            if calm == 0 || took >= .milliseconds(120) || runtime.player.built?.duration != project?.duration {
                FileHandle.standardError.write(Data("PROBE rest \(ContinuousClock.now - began): turn \(took) built \(String(describing: runtime.player.built?.duration.seconds)) film \(String(describing: project?.duration.seconds))\n".utf8))
            }
            calm = took < .milliseconds(120) && runtime.player.built?.duration == project?.duration ? calm + 1 : 0
        }
        FileHandle.standardError.write(Data("self-test: at rest after \(ContinuousClock.now - began), longest wait for the window \(longest)\n".utf8))
    }
}
