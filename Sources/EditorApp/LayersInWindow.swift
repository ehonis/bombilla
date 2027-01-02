import AppKit
import EditorCore
import EditorKit
import MediaEngine
import UniformTypeIdentifiers

/// Layers, versions, loops and guides in the main window.
extension MainWindowController {
    /// Follows the state of every layer's render, for the timeline, the Clip panel and the code windows.
    func followLayers() async {
        for await s in await runtime.media.layers.changes() {
            let before = layerStates
            layerStates = s
            for (id, state) in s where state != before[id] || mediaPanel.layers.due.contains(id) {
                switch state {
                case .ready, .failed: mediaPanel.layers.rendered(id, isNew: state != before[id])
                case .rendering, .notAllowed: break
                }
            }
            // One with no picture yet says how far it is.
            for grid in [mediaPanel.browser.grid, mediaPanel.full?.grid].compactMap({ $0 }) {
                for tile in grid.tiles.values where s[tile.item.id] != before[tile.item.id] && tile.image == nil { tile.needsDisplay = true }
            }
            timeline.layerStates = s
            clipPanel.showState()
            for w in codeWindows.values { w.showState() }
        }
    }

    // MARK: code

    func editCode(_ id: EntityID) {
        let w = codeWindows[id] ?? CodeWindow(main: self, layer: id)
        codeWindows[id] = w
        w.showWindow(nil)
    }

    func codeClosed(_ id: EntityID) { codeWindows[id] = nil }

    /// Looks for code this Mac may not run yet.
    func checkCode(_ p: Project?, _ package: URL?) {
        foreignCode = if let p, let package { runtime.editor.trust.foreign(in: p, package: package) } else { [] }
        allowBar.show(foreignCode)
    }

    /// Shows what would run and asks. The answer is for exactly this code: changed code is asked about again.
    func askToAllow() {
        guard let p = project, let package = window?.representedURL else { return }
        checkCode(p, package)
        guard !foreignCode.isEmpty else { return }
        let code = foreignCode, store = ProjectFiles(package: package)
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Allow the code in \(p.name) to run?"
        a.informativeText = "It runs as you, with access to your files. Allow it only if you know who wrote it."
        let out = NSMutableAttributedString()
        func add(_ s: String, _ font: NSFont) { out.append(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.labelColor])) }
        for c in code {
            add("\(c.name)\n", .boldSystemFont(ofSize: 12))
            add("\(c.runs)\n\n", .monospacedSystemFont(ofSize: 11, weight: .medium))
            for (path, stored) in c.files.sorted(by: { $0.key < $1.key }) {
                add("\(path)\n", .systemFont(ofSize: 11, weight: .semibold))
                let text = (try? store.read(stored)).flatMap { $0.count < 400_000 ? String(data: $0, encoding: .utf8) : nil }
                add((text ?? "(not text)") + "\n\n", .monospacedSystemFont(ofSize: 10, weight: .regular))
            }
        }
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 340))
        view.isEditable = false
        view.textStorage?.setAttributedString(out)
        view.autoresizingMask = [.width]
        let scroll = NSScrollView(frame: view.frame)
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        a.accessoryView = scroll
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Allow")
        Task {
            guard await Sheets.run(a, on: self.window, about: self) == .alertSecondButtonReturn else { return }
            do {
                try runtime.editor.trust.allow(code.map(\.code))
                checkCode(p, package)
                await runtime.media.layers.retry()
            } catch { sayFailure("code.allow", error) }
        }
    }

    // MARK: adding layers

    /// Makes a layer at the playhead and selects its clip, with its controls in front.
    func addLayer(_ engine: String, _ values: [String: JSONValue]) async {
        guard project != nil else { return show("Open a project first") }
        let t = timeline.pendingSeek ?? runtime.player.currentTime
        guard let r = await callTool("layer.create", .object(["engine": .string(engine), "values": .object(values), "start": .number(t.seconds)])),
              let id = r["layer"]?["clips"]?.arrayValue?.first?["id"]?.stringValue else { return }
        if let s = await runtime.editor.session { await load(s) }
        timeline.select([EntityID(id)])
        showControls()
    }

    /// Brings the selected clip's own controls in front, its first text ready
    /// to be written over: also what a double click on a clip does.
    func showControls() {
        showTab("Clip")
        let layer = lastPanelTarget.first.flatMap { id in project?.tracks.flatMap(\.clips).first { $0.id == id } }.flatMap { try? project?.asset($0.asset) }?.layer
        guard let name = layer?.params.first(where: { $0.kind == .text })?.name, let f = clipPanel.controls["param." + name] as? NSTextField else { return }
        window?.makeFirstResponder(f)
        f.selectText(nil)
    }

    // MARK: loop, guide, compare, still

    /// What the loop button repeats: the marked range, else the selected clips, else everything.
    var loopRange: TimeRange? {
        if let m = timeline.markedRange { return TimeRange(start: m.start, end: m.end) }
        let picked = project?.tracks.flatMap(\.clips).filter { timeline.selection.contains($0.id) } ?? []
        if let a = picked.map(\.start).min(), let b = picked.map(\.end).max() { return TimeRange(start: a, end: b) }
        return project == nil ? nil : TimeRange(start: .zero, duration: MediaAsset.stillDuration)   // however long it gets
    }

    func setGuide(_ g: Guide) {
        stage.show(g)
    }

    func compareVersions() async {
        let t = timeline.pendingSeek ?? runtime.player.currentTime
        guard let r = await callTool("version.compare", .object(["time": .number(t.seconds)])),
              let data = r["images"]?.arrayValue?.first?["data"]?.stringValue.flatMap({ Data(base64Encoded: $0) }), let image = NSImage(data: data) else { return }
        let names = r["versions"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        compareWindow?.close()
        compareWindow = PictureWindow(image, title: "At \(Self.format(t)): " + names.joined(separator: "  ·  "))
        if let w = compareWindow?.window { WindowState.attach(w, name: "Compare", directory: runtime.editor.settings.directory) }
        compareWindow?.showWindow(nil)
    }

    func saveStill() {
        guard let p = project else { return show("Open or create a project first") }
        let t = timeline.pendingSeek ?? runtime.player.currentTime
        let panel = NSSavePanel()
        panel.title = "Save Frame"
        panel.nameFieldStringValue = "\(p.name).png"
        panel.allowedContentTypes = [.png, .jpeg]
        let shape = SoftPopUp(frame: .zero, pullsDown: false)
        shape.addItems(withTitles: ["Whole picture", "4:5", "3:4", "9:16", "1:1"])
        if let g = playerView.guide.ratio.map({ _ in playerView.guide.rawValue }) { shape.selectItem(withTitle: g) }
        let kind = SoftPopUp(frame: .zero, pullsDown: false)
        kind.addItems(withTitles: ["PNG", "JPG"])
        let target = PopupTarget { [weak panel] in
            guard let panel else { return }
            let name = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = name + (kind.indexOfSelectedItem == 1 ? ".jpg" : ".png")
        }
        kind.target = target
        kind.action = #selector(PopupTarget.changed)
        let row = NSStackView(views: [NSTextField(labelWithString: "Shape:"), shape, NSTextField(labelWithString: "Format:"), kind])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = row
        Task {
            let ok = await Sheets.run(panel, on: self.window, about: self) == .OK
            _ = target
            guard ok, let url = panel.url else { return }
            var a: [String: JSONValue] = ["time": .number(t.seconds), "path": .string(url.path), "overwrite": .bool(true)]
            if shape.indexOfSelectedItem > 0 { a["aspect"] = .string(shape.titleOfSelectedItem!) }
            if await callTool("export.still", .object(a)) != nil { show("Saved \(url.lastPathComponent)") }
        }
    }
}
