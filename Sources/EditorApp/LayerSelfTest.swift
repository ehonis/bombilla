import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The self-test's part on layers, markers, versions and loops, worked
/// through the controls a person uses.
extension MainWindowController {
    func testLayers(_ check: (String, Bool, String) -> Void) async throws {
        func layer(_ id: EntityID) async -> MediaAsset? { await currentProject()?.media.first { $0.id == id } }
        func set(_ key: String, _ value: String) {
            guard let c = clipPanel.controls[key] else { return }
            if let p = c as? NSPopUpButton {
                p.selectItem(withTitle: value)
            } else if let seg = c as? SegmentedChoice,
                      let idx = seg.segments.firstIndex(where: { $0.title?.lowercased() == value.lowercased() || $0.accessibilityLabel?.lowercased() == value.lowercased() }) {
                seg.selectedIndex = idx
            } else {
                c.stringValue = value
            }
            c.sendAction(c.action, to: c.target)
        }
        func slide(_ key: String, _ value: Double) {
            guard let c = clipPanel.controls[key] else { return }
            if let f = c as? ScrubNumberField {
                f.value = value
                f.onValueChange?(value, true)
                return
            }
            c.doubleValue = value
            c.sendAction(c.action, to: c.target)
        }
        func choose(_ m: NSMenu?, _ title: String) {
            if let i = m?.items.first(where: { $0.title == title }), let a = i.action { NSApp.sendAction(a, to: i.target, from: i) }
        }
        let at = (await currentProject()?.duration.seconds ?? 0).rounded(.up) + 2

        // Text, made from the menu and written in the panel.
        _ = try await call("track.add", ["kind": .string("overlay"), "name": .string("Below")])
        _ = try await call("player.seek", ["time": .number(3)])
        _ = await until { abs(self.runtime.player.currentTime.seconds - 3) < 0.02 }
        await addLayer("text", [:])
        let text = lastPanelTarget.first
        let textLayer = await currentProject()?.tracks.flatMap(\.clips).first { $0.id == text }?.asset ?? ""
        let typing = (window?.firstResponder as? NSTextView)?.delegate === clipPanel.controls["param.text"]
        check("Insert › Text puts a text at the playhead, ready to type in", timeline.selection.first == text && typing, "\(clipPanel.controls.keys.sorted())")
        if let editor = window?.firstResponder as? NSTextView {
            editor.insertText("Half", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            let shown = await until { self.previewShown }
            let same = await layer(textLayer)?.layer?["text"] == .text("Text")
            check("a text shows on the picture while it is typed", shown && same, "")
            // An agent changes something else meanwhile.
            _ = try await call("marker.add", ["time": .number(at + 1), "name": .string("hit")])
            _ = await until { self.project?.markers.contains { $0.name == "hit" } == true }
            let now = window?.firstResponder as? NSTextView
            check("an edit by an agent does not interrupt typing", now?.string == "Half" && now?.delegate === clipPanel.controls["param.text"], now?.string ?? "nobody is typing")
            window?.makeFirstResponder(timeline)
        }
        var ok = await until { await layer(textLayer)?.layer?["text"] == .text("Half") }
        check("leaving the field sets the text", ok, "\(String(describing: await layer(textLayer)?.layer?["text"]))")
        _ = await until { self.project?.value(of: textLayer, "text") == .text("Half") }
        let line = TimelineView.titleLine(project.flatMap { p in (try? p.asset(textLayer)).map { p.resolvedParams($0) } } ?? [])
        check("the timeline uses the edited title", line == "Half", line ?? "")
        let counter = TimelineView.titleLine([.init("from", .number, .number(0)), .init("to", .number, .number(1840)), .init("unit", .text, .text("meters up"))])
        check("the timeline shows both counter endpoints and the unit", counter == "0 → 1840 meters up", counter ?? "")
        slide("param.size", 150)
        ok = await until { await layer(textLayer)?.layer?["size"] == .number(150) }
        check("a layer's slider sets its number", ok, "")

        // The mask of a clip.
        _ = await until { self.project?.value(of: textLayer, "size") == .number(150) }
        set("mask", "Ellipse")
        ok = await until { self.clip(await self.currentProject(), text ?? "")?.mask?.shape == .ellipse && self.clipPanel.controls["mask.x"] != nil }
        slide("mask.x", 25)
        let masked = await until { self.clip(await self.currentProject(), text ?? "")?.mask?.x == 0.25 }
        check("mask: a shape and a slider", ok && masked, "\(String(describing: clip(await currentProject(), text ?? "")?.mask))")

        // A page with controls: a color, a time on a marker, and its code.
        let html = "<!DOCTYPE html><div id=a style='position:absolute;inset:0;background:var(--tint)'></div>"
        let made = try await call("layer.create", [
            "engine": .string("html"), "name": .string("Wipe"), "files": .object(["index.html": .string(html)]), "duration": .number(1),
            "width": .number(108), "height": .number(192), "start": .number(at + 0.5),
            "params": .array([.object(["name": .string("tint"), "value": .string("#FF0000")]), .object(["name": .string("hit"), "kind": .string("time"), "value": .number(0.2)])]),
        ])
        let wipe = EntityID(made["layer"]?["id"]?.stringValue ?? ""), clipID = EntityID(made["layer"]?["clips"]?.arrayValue?.first?["id"]?.stringValue ?? "")
        ok = await until(20) { self.timeline.layerStates[wipe] == .ready }
        check("a page renders on its own and the timeline knows", ok, "\(timeline.layerStates)")
        _ = await until { self.clip(self.project, clipID) != nil }
        timeline.select([clipID])
        set("param.tint.field", "#00FF00")
        ok = await until { await layer(wipe)?.layer?["tint"] == .text("#00FF00") }
        let again = await until(20) { self.timeline.layerStates[wipe] == .ready }
        check("a color of a page is set in the panel and it renders again", ok && again, "")
        _ = await until { self.project?.value(of: wipe, "tint") == .text("#00FF00") }
        // A field that only has the focus shows what an agent made of it.
        let tint = clipPanel.controls["param.tint.field"] as? NSTextField
        window?.makeFirstResponder(tint)
        _ = try await call("layer.setParams", ["id": .string(wipe.raw), "values": .object(["tint": .string("#0000FF")])])
        ok = await until { (self.clipPanel.controls["param.tint.field"] as? NSTextField)?.stringValue.uppercased() == "#0000FF" }
        window?.makeFirstResponder(timeline)
        try? await Task.sleep(nanoseconds: 300_000_000)
        ok = await layer(wipe)?.layer?["tint"].map { $0 == .text("#0000FF") } == true && ok
        check("a focused field leaves an agent's change alone", ok, "\(await layer(wipe)?.layer?["tint"].map { "\($0)" } ?? "none")")
        set("param.hit.marker", "⚑ hit")
        ok = await until { await layer(wipe)?.layer?.params.first { $0.name == "hit" }?.marker != nil }
        _ = await until { self.project?.media.first { $0.id == wipe }?.layer?.params.first { $0.name == "hit" }?.marker != nil }
        set("anchor", "⚑ hit")
        let anchored = await until { self.clip(await self.currentProject(), clipID)?.anchor != nil }
        check("a time follows a marker, and the clip moves with it", ok && anchored, "")
        _ = await until { self.clip(self.project, clipID)?.anchor != nil }

        // The marker dragged in its lane takes the clip along.
        timeline.pixelsPerSecond = 60
        timeline.reveal([clipID])
        if let m = await currentProject()?.markers.first(where: { $0.name == "hit" }) {
            let a = NSPoint(x: timeline.xPosition(m.time) + 1, y: timeline.laneY)
            drag(a, NSPoint(x: a.x + 30, y: a.y))
            ok = await until { abs((self.clip(await self.currentProject(), clipID)?.start.seconds ?? 0) - at - 1) < 0.05 }
            let p = await currentProject()
            let hit = p?.media.first { $0.id == wipe }.flatMap { a in p?.resolvedParams(a).first { $0.name == "hit" }?.value.double } ?? -1
            check("dragging a marker moves its clip and keeps the hit in place", ok && abs(hit - 0.5) < 0.02, "start \(clip(p, clipID)?.start.seconds ?? -1), hit \(hit)")
        }

        // Its code, changed by hand.
        editCode(wipe)
        if let w = codeWindows[wipe] {
            w.type(html.replacingOccurrences(of: "inset:0", with: "inset:20px"), into: "index.html")
            if let app = NSApp.delegate as? AppDelegate, let session = openSession {
                let cursor = NSRange(location: 8, length: 0)
                w.text.setSelectedRange(cursor)
                let other = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bombilla")
                try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: other) }
                let recent = NSMenuItem()
                recent.representedObject = other.path
                var reopened = false
                Task {
                    await self.runTool("project.open", .object(["path": .string(session.url.path)]))
                    reopened = true
                }
                _ = await until { reopened || w.window?.attachedSheet != nil }
                check("Opening the current film leaves unsaved code alone", reopened && w.window?.attachedSheet == nil
                      && w.window?.isDocumentEdited == true && self.openSession === session, "")
                if let sheet = w.window?.attachedSheet { w.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
                _ = await until { reopened }
                w.window?.performClose(nil)
                if await until(3, { w.window?.attachedSheet != nil }), let sheet = w.window?.attachedSheet {
                    _ = await front(window)
                    await runTool("project.open", .object(["path": .string(other.path)]))
                    let shown = await until { sheet.isKeyWindow }
                    _ = await front(window)
                    let quit = await mayLeave(quitting: true)
                    let again = await until { sheet.isKeyWindow }
                    check("Open and Quit bring the pending code question forward", shown && again && !quit && openSession === session,
                          "open \(shown), quit \(again), allowed \(quit)")
                    w.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn)
                    _ = await until { w.window?.attachedSheet == nil }
                } else { check("Closing changed code asks first", false, "") }
                // Scratch films are deliberately absent from the saved recent list.
                let choice = paletteChoices(recentProjects: [other.path]).first { $0.group == "Recent film" }
                let routes: [(String, () -> Void)] = [
                    ("Finder", { app.application(NSApp, open: [other]) }),
                    ("Open", { app.run("project.open", ["path": .string(other.path)]) }),
                    ("Open Recent", { app.openRecent(recent) }),
                    ("the palette", { choice?.run() }),
                ]
                for (route, open) in routes {
                    open()
                    let asked = await until { w.window?.attachedSheet != nil }
                    if let sheet = w.window?.attachedSheet { w.window?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
                    _ = await until { w.window?.attachedSheet == nil }
                    check("Cancel from \(route) keeps unsaved code and its caret", asked && openSession === session && w.text.selectedRange() == cursor, "asked \(asked), caret \(w.text.selectedRange())")
                }
            }
            let before = await layer(wipe)?.layer?.files["index.html"]
            w.save.performClick(nil)
            ok = await until { let f = await layer(wipe)?.layer?.files["index.html"]; return f != nil && f != before }
            let rendered = await until(20) { self.timeline.layerStates[wipe] == .ready }
            check("code changed and saved in the code window renders again", ok && rendered, "\(timeline.layerStates[wipe].map { "\($0)" } ?? "none")")
            w.close()
        }

        try await testLayerPictures(textLayer, wipe, check)

        // Code that did not come from here: shown, not run.
        if let s = await runtime.editor.session, var a = await layer(wipe) {
            let sign = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-uitest-\(UUID().uuidString)")
            a.id = "layer_foreign"
            a.name = "Stranger"
            a.layer = CodeLayer(engine: .script, output: .still, command: ["/usr/bin/touch", sign.path])
            a.info = MediaInfo(duration: MediaAsset.stillDuration, video: VideoInfo(width: 100, height: 100, frameRate: 0, codec: "layer"), audio: nil)
            try await s.apply([AddMedia(assets: [a]), AddTrack(kind: .overlay, id: "track_foreign"),
                               AddClip(track: "track_foreign", asset: a.id, start: .zero, sourceDuration: Time(seconds: 1))])
            ok = await until { self.timeline.layerStates[a.id] == .notAllowed && !self.allowBar.isHidden }
            check("code from elsewhere waits for the person", ok && !FileManager.default.fileExists(atPath: sign.path), "\(timeline.layerStates[a.id].map { "\($0)" } ?? "none")")
            _ = try await call("history.undo", [:])
            ok = await until { self.allowBar.isHidden }
            check("the yellow bar goes when the code does", ok, "")
        }

        // Versions.
        let before = await currentProject()?.tracks
        versionTabs.add.performClick(nil)
        ok = await until { self.versionTabs.tabs.segmentCount == 2 && self.versionTabs.tabs.selectedSegment == 1 }
        _ = try await call("clip.remove", ["ids": .array([.string(clipID.raw)])])
        _ = await until { self.clip(self.project, clipID) == nil }
        versionTabs.tabs.selectedSegment = 0
        versionTabs.tabs.sendAction(versionTabs.tabs.action, to: versionTabs.tabs.target)
        let back = await until { await self.currentProject()?.tracks == before }
        check("a version is made, changed and left without touching the first", ok && back, "")
        await compareVersions()
        check("versions side by side", compareWindow?.window?.isVisible == true, message?.0 ?? "")
        compareWindow?.close()
        await testCompareFrame(check)

        // Loop and guide.
        timeline.select([clipID])
        loopButton.performClick(nil)
        ok = await until { self.runtime.player.loop?.start == self.clip(self.project, clipID)?.start }
        loopButton.performClick(nil)
        let off = await until { self.runtime.player.loop == nil }
        check("the loop button repeats the selected clip, and stops", ok && off, "")
        setGuide(.grid)
        check("the crop guide shows and hides", playerView.guide == .grid, "")
        setGuide(.none)
        let picked = timeline.menu(for: mouse(.rightMouseDown, NSPoint(x: timeline.xPosition(Time(seconds: at + 1.5)), y: timeline.laneY)))
        check("marker menu: rename and take clips along", picked?.items.contains { $0.title == "Move Selected Clips With It" } == true, picked?.items.map(\.title).joined(separator: ", ") ?? "")
        choose(picked, "Remove Marker")
        timeline.select([])
    }
}

private extension Project {
    func value(of layer: EntityID, _ param: String) -> ParamValue? { media.first { $0.id == layer }?.layer?[param] }
}
