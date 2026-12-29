import AppKit
import EditorCore
import EditorKit
import MediaEngine
import QuickLookThumbnailing

/// File › Import from Card: everything a camera recorded, oldest first, on a
/// card, in a folder or on another Mac. What is ticked goes to the media
/// pool, with a small preview so the card can be taken out.
@MainActor
final class FootageWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    /// A card or folder to look in.
    struct Place: Equatable {
        var title: String
        var path: String
        var mac: String?
        var symbol = "sdcard"
    }

    struct Row {
        var path: String, name: String, picture: Bool, recorded: Date, seconds: Double?, megabytes: Double
        var width: Int?, height: Int?, format: String
        var problem: String?
        var inProject: Bool
    }

    weak var mainWindow: MainWindowController?
    let places = NSPopUpButton(frame: .zero, pullsDown: false)
    let table = NSTableView()
    let importButton = NSButton(title: "Import", target: nil, action: nil)
    let withPreviews = NSButton(checkboxWithTitle: "Make small previews, so the card can be taken out", target: nil, action: nil)
    private let ejectButton = NSButton(title: "Eject", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let note = NSTextField(wrappingLabelWithString: "")
    private(set) var found: [Place] = []
    private(set) var place: Place?
    private(set) var rows: [Row] = []
    private(set) var ticked: Set<String> = []
    private var pictures: [String: NSImage] = [:]
    private var asked: Set<String> = []
    private var listing: Task<Void, Never>?
    private var job: String?

    init(mainWindow: MainWindowController) {
        self.mainWindow = mainWindow
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Import from Card"
        w.appearance = NSAppearance(named: .darkAqua)
        w.minSize = NSSize(width: 640, height: 360)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.center()

        for (id, title, width) in [("on", "", 24.0), ("picture", "", 72.0), ("name", "Name", 180.0), ("recorded", "Recorded", 130.0), ("length", "Length", 70.0),
                                   ("size", "Size", 70.0), ("format", "Format", 190.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            if id == "on" || id == "picture" { (c.minWidth, c.maxWidth) = (width, width) }
            table.addTableColumn(c)
        }
        table.rowHeight = 44
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.setContentHuggingPriority(.init(1), for: .vertical)

        places.target = self
        places.action = #selector(choosePlace)
        places.setAccessibilityLabel("Where the footage is")
        ejectButton.target = self
        ejectButton.action = #selector(eject)
        ejectButton.toolTip = "Take the card out; the film goes on with the previews"
        importButton.target = self
        importButton.action = #selector(importTicked)
        importButton.keyEquivalent = "\r"
        withPreviews.state = .on
        let all = NSButton(title: "All", target: self, action: #selector(tickAll)), none = NSButton(title: "None", target: self, action: #selector(tickNone))
        all.toolTip = "Tick every file that is not in the project"
        progress.isIndeterminate = false
        progress.maxValue = 1
        progress.isHidden = true
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 11)
        note.maximumNumberOfLines = 2
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        func space() -> NSView { let v = NSView(); v.setContentHuggingPriority(.init(1), for: .horizontal); return v }
        let top = NSStackView(views: [NSTextField(labelWithString: "From"), places, ejectButton, space(), all, none])
        let bottom = NSStackView(views: [withPreviews, space(), importButton])
        let stack = NSStackView(views: [top, scroll, note, progress, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        w.contentView = stack
        for v in [top, scroll, note, progress, bottom] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func say(_ s: String) { note.stringValue = s }

    // MARK: where

    /// Looks for cards here and on the other Macs, and shows the first one.
    func reload() {
        let here = Footage.cards().map { Place(title: $0.name, path: $0.path, symbol: $0.camera ? "sdcard" : "externaldrive") }
        show(places: here + found.filter { p in p.mac != nil || p.symbol == "folder" && !here.contains { $0.path == p.path } })
        for (name, mac) in mainWindow?.runtime.editor.settings.current.macs ?? [:] {
            for f in mac.footage { add(Place(title: "\((f as NSString).lastPathComponent) on \(name)", path: f, mac: name, symbol: "desktopcomputer")) }
            Task { [weak self] in
                // A Mac that is asleep is no reason for a message here.
                guard let tool = self?.mainWindow?.runtime.tool("footage.cards"), let editor = self?.mainWindow?.runtime.editor,
                      let r = try? await tool.call(editor, arguments: .object(["on": .string(name)])) else { return }
                for c in r["cards"]?.arrayValue ?? [] {
                    if let t = c["name"]?.stringValue, let p = c["path"]?.stringValue { self?.add(Place(title: "\(t) on \(name)", path: p, mac: name, symbol: "desktopcomputer")) }
                }
            }
        }
        if place == nil || !found.contains(place!) {
            if let first = found.first { open(first) } else {
                (place, rows, ticked) = (nil, [], [])
                table.reloadData()
                say("No card is connected. Put one in, or choose a folder.")
                refresh()
            }
        }
    }

    private func add(_ p: Place) {
        guard !found.contains(where: { $0.path == p.path && $0.mac == p.mac }) else { return }
        show(places: found + [p])
        if place == nil { open(p) }
    }

    private func show(places list: [Place]) {
        found = list
        places.removeAllItems()
        for p in found {
            let i = NSMenuItem(title: p.title, action: nil, keyEquivalent: "")
            i.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)
            places.menu?.addItem(i)
        }
        if found.isEmpty { places.menu?.addItem(NSMenuItem(title: "No card", action: nil, keyEquivalent: "")) }
        places.menu?.addItem(.separator())
        places.menu?.addItem(NSMenuItem(title: "Folder…", action: nil, keyEquivalent: ""))
        for name in (mainWindow?.runtime.editor.settings.current.macs.keys.sorted() ?? []) {
            let i = NSMenuItem(title: "Folder on \(name)…", action: nil, keyEquivalent: "")
            i.representedObject = name
            places.menu?.addItem(i)
        }
        selectPlace()
    }

    private func selectPlace() { places.selectItem(at: place.flatMap { p in found.firstIndex { $0.path == p.path && $0.mac == p.mac } } ?? 0) }

    @objc private func choosePlace() {
        let i = places.indexOfSelectedItem
        if found.indices.contains(i) { return open(found[i]) }
        guard let item = places.selectedItem, item.title.hasPrefix("Folder") else { return }
        defer { selectPlace() }
        if let mac = item.representedObject as? String {
            let a = NSAlert(), field = NSTextField(string: "")
            a.messageText = "Folder on \(mac)"
            a.informativeText = "The path of the folder there, for example /Volumes/Footage/Lisbon."
            field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
            a.accessoryView = field
            a.window.initialFirstResponder = field
            a.addButton(withTitle: "Look")
            a.addButton(withTitle: "Cancel")
            let path = a.runModal() == .alertFirstButtonReturn ? field.stringValue.trimmingCharacters(in: .whitespaces) : ""
            if !path.isEmpty { open(Place(title: "\((path as NSString).lastPathComponent) on \(mac)", path: path, mac: mac, symbol: "desktopcomputer")) }
            return
        }
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
        panel.message = "Choose a folder of footage"
        if panel.runModal() == .OK, let u = panel.url { open(Place(title: u.lastPathComponent, path: u.path, symbol: "folder")) }
    }

    /// Lists what is there.
    func open(_ p: Place) {
        if !found.contains(where: { $0.path == p.path && $0.mac == p.mac }) { found.append(p) }
        place = p
        show(places: found)
        (rows, ticked, pictures, asked) = ([], [], [:], [])
        table.reloadData()
        say("Reading \(p.title)…")
        refresh()
        listing?.cancel()
        listing = Task { [weak self] in
            guard let self, let mainWindow, let tool = mainWindow.runtime.tool("footage.list") else { return }
            do {
                let r = try await tool.call(mainWindow.runtime.editor, arguments: .object(p.mac.map { ["path": .string(p.path), "on": .string($0)] } ?? ["path": .string(p.path)]))
                guard !Task.isCancelled else { return }
                fill(r)
            } catch { if !Task.isCancelled { say("\((error as? EditorError)?.message ?? "\(error)")".capitalizedFirst + ".") } }
        }
    }

    private func fill(_ r: JSONValue) {
        let iso = ISO8601DateFormatter()
        rows = (r["files"]?.arrayValue ?? []).map { f in
            var format: [String] = []
            let w = f["width"]?.doubleValue.map { Int($0) }, h = f["height"]?.doubleValue.map { Int($0) }
            if let w, let h { format.append("\(w)×\(h)") }
            if let r = f["frameRate"]?.doubleValue { format.append("\((r * 100).rounded() / 100 == r.rounded() ? String(Int(r.rounded())) : String(format: "%.2f", r)) fps") }
            if let b = f["bitDepth"]?.doubleValue { format.append("\(Int(b)) bit") }
            if f["hdr"]?.boolValue == true { format.append("HDR") }
            if f["kind"]?.stringValue == "sound" { format.append("sound") }
            return Row(path: f["path"]?.stringValue ?? "", name: f["name"]?.stringValue ?? "", picture: f["kind"]?.stringValue != "sound",
                       recorded: f["recorded"]?.stringValue.flatMap { iso.date(from: $0) } ?? .distantPast, seconds: f["seconds"]?.doubleValue,
                       megabytes: f["megabytes"]?.doubleValue ?? 0, width: w, height: h, format: format.joined(separator: " · "),
                       problem: f["problem"]?.stringValue, inProject: f["media"]?.stringValue != nil)
        }
        tickAll()
        table.reloadData()
    }

    // MARK: what

    @objc func tickAll() { ticked = Set(rows.filter { !$0.inProject && $0.problem == nil }.map(\.path)); ticksChanged() }
    @objc func tickNone() { ticked = []; ticksChanged() }

    private func ticksChanged() {
        table.reloadData(forRowIndexes: IndexSet(rows.indices), columnIndexes: [0])
        say(summary)
        refresh()
    }

    private var summary: String {
        guard !rows.isEmpty else { return "No clips, sounds or pictures here." }
        func total(_ r: [Row]) -> String {
            let s = r.compactMap(\.seconds).reduce(0, +), mb = r.map(\.megabytes).reduce(0, +)
            return "\(r.count) file\(r.count == 1 ? "" : "s")" + (s > 0 ? ", \(MainWindowController.format(Time(seconds: s)))" : "") + ", " + Self.size(mb)
        }
        let in_ = rows.filter(\.inProject).count
        return total(rows) + (in_ > 0 ? " · \(in_) in the project" : "") + (ticked.isEmpty ? "" : " · ticked: " + total(rows.filter { ticked.contains($0.path) }))
    }

    static func size(_ mb: Double) -> String { mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : mb >= 10 ? "\(Int(mb.rounded())) MB" : String(format: "%.1f MB", mb) }

    private func refresh() {
        let busy = job != nil
        importButton.title = busy ? "Stop" : ticked.isEmpty ? "Import" : "Import \(ticked.count)"
        importButton.isEnabled = busy || !ticked.isEmpty && mainWindow?.project != nil
        importButton.toolTip = mainWindow?.project == nil ? "Open or create a project first" : nil
        places.isEnabled = !busy
        progress.isHidden = !busy
        ejectButton.isHidden = place == nil || place?.mac != nil || !(place?.path.hasPrefix("/Volumes/") ?? false)
        ejectButton.isEnabled = !busy
        // Another Mac's files are only ever seen as previews.
        withPreviews.isEnabled = !busy && place?.mac == nil
        if place?.mac != nil { withPreviews.state = .on }
    }

    @objc func importTicked() {
        if let job { Task { try? await mainWindow?.runtime.jobs.cancel(job) }; return }
        guard let place, let mainWindow, !ticked.isEmpty else { return }
        var args: [String: JSONValue] = ["paths": .array(rows.filter { ticked.contains($0.path) }.map { .string($0.path) }), "previews": .bool(withPreviews.state == .on)]
        if let m = place.mac { args["on"] = .string(m) }
        Task {
            job = "starting"
            refresh()
            let r = await mainWindow.follow("footage.import", args) { [weak self] id, part, message in
                self?.job = id
                self?.progress.doubleValue = part
                self?.say(message.capitalizedFirst)
            }
            job = nil
            progress.doubleValue = 0
            switch r {
            case .success(let r):
                let ids = (r["added"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }.map { EntityID($0) }
                let failed = r["failed"]?.objectValue ?? [:], bare = r["withoutPreview"]?.objectValue ?? [:]
                for i in rows.indices where ticked.contains(rows[i].path) {
                    if let why = failed[rows[i].path]?.stringValue { rows[i].problem = why } else { rows[i].inProject = true }
                }
                ticked = []
                table.reloadData()
                refresh()
                mainWindow.showTab("Media")
                _ = await mainWindow.until(2) { ids.allSatisfy { id in mainWindow.mediaPanel.rows.contains { $0.id == id } } }
                mainWindow.mediaPanel.select(ids)
                say("\(ids.count) file\(ids.count == 1 ? "" : "s") added to the Media list." + (failed.isEmpty ? "" : " \(failed.count) could not be read.")
                    + (bare.isEmpty ? place.path.hasPrefix("/Volumes/") && withPreviews.state == .on ? " The card can be taken out." : "" : " No preview: " + bare.values.compactMap(\.stringValue).joined(separator: "; ")))
            case .failure(let e):
                refresh()
                say(e.message.capitalizedFirst + ".")
            }
        }
    }

    @objc private func eject() {
        guard let place else { return }
        let url = URL(fileURLWithPath: place.path)
        say("Ejecting \(place.title)…")
        Task {
            do {
                try await NSWorkspace.shared.unmountAndEjectDeviceOffMain(url)
                self.place = nil
                reload()
                say("\(place.title) can be taken out.")
            } catch { say("\(place.title) was not ejected: \(error.localizedDescription)") }
        }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let r = rows[row]
        switch col?.identifier.rawValue {
        case "on":
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(tick(_:)))
            b.tag = row
            b.state = ticked.contains(r.path) ? .on : .off
            b.isEnabled = !r.inProject && r.problem == nil
            b.setAccessibilityLabel(r.name)
            return b
        case "picture":
            let v = NSImageView()
            v.imageScaling = .scaleProportionallyDown
            v.image = pictures[r.path] ?? NSImage(systemSymbolName: r.picture ? "film" : "waveform", accessibilityDescription: nil)
            v.contentTintColor = .tertiaryLabelColor
            if pictures[r.path] == nil, r.picture, r.problem == nil, place?.mac == nil { thumbnail(r.path) }
            return v
        default: break
        }
        let text: String = switch col?.identifier.rawValue {
        case "name": r.name
        case "recorded": r.recorded == .distantPast ? "" : Self.date.string(from: r.recorded)
        case "length": r.seconds.map { MainWindowController.format(Time(seconds: $0)) } ?? ""
        case "size": Self.size(r.megabytes)
        default: r.problem ?? (r.inProject ? "in the project" : r.format)
        }
        let f = NSTextField(labelWithString: text)
        f.lineBreakMode = .byTruncatingMiddle
        f.textColor = r.problem != nil && col?.identifier.rawValue == "format" ? .systemOrange : r.inProject ? .secondaryLabelColor : .labelColor
        f.toolTip = col?.identifier.rawValue == "name" ? r.path : text
        // Labels sit in the middle of the tall rows.
        let box = NSView()
        f.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(f)
        NSLayoutConstraint.activate([f.centerYAnchor.constraint(equalTo: box.centerYAnchor), f.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 2),
                                     f.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor)])
        return box
    }

    private static let date: DateFormatter = {
        let d = DateFormatter()
        d.setLocalizedDateFormatFromTemplate("dMMMjmm")
        return d
    }()

    /// Ticking one of several selected rows ticks them all.
    @objc private func tick(_ b: NSButton) {
        guard rows.indices.contains(b.tag) else { return }
        let which = table.selectedRowIndexes.contains(b.tag) ? Array(table.selectedRowIndexes) : [b.tag]
        for i in which where !rows[i].inProject && rows[i].problem == nil {
            if b.state == .on { ticked.insert(rows[i].path) } else { ticked.remove(rows[i].path) }
        }
        ticksChanged()
    }

    private func thumbnail(_ path: String) {
        guard asked.insert(path).inserted else { return }
        let q = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 68, height: 40), scale: 2, representationTypes: .thumbnail)
        Task { [weak self] in
            guard let t = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: q), let self, let i = rows.firstIndex(where: { $0.path == path }) else { return }
            pictures[path] = t.nsImage
            table.reloadData(forRowIndexes: [i], columnIndexes: [1])
        }
    }
}

extension NSWorkspace {
    /// Waits off the main thread: the app itself is asked to let go of the disk meanwhile.
    nonisolated func unmountAndEjectDeviceOffMain(_ url: URL) async throws {
        try await Task.detached { try NSWorkspace.shared.unmountAndEjectDevice(at: url) }.value
    }
}

extension MainWindowController {
    struct ToolFailure: Error { let message: String }

    /// Runs a tool that starts a job and waits for its result, telling how far it is.
    func follow(_ name: String, _ args: [String: JSONValue], progress: (_ id: String, _ part: Double, _ message: String) -> Void) async -> Result<JSONValue, ToolFailure> {
        guard let tool = runtime.tool(name) else { return .failure(ToolFailure(message: "no tool \(name)")) }
        do {
            let r = try await tool.call(runtime.editor, arguments: .object(args))
            guard let id = r["jobId"]?.stringValue else { return .success(r) }
            while true {
                let i = try await runtime.jobs.info(id)
                switch i.state {
                case .running: progress(id, i.progress, i.message)
                case .done: return .success(i.result ?? .null)
                case .cancelled: return .failure(ToolFailure(message: "stopped"))
                default: return .failure(ToolFailure(message: i.error ?? "it failed"))
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch { return .failure(ToolFailure(message: (error as? EditorError)?.message ?? "\(error)")) }
    }

    /// The same with the status bar for its messages; true when it worked.
    func followInStatus(_ what: String, _ name: String, _ args: [String: JSONValue]) async -> JSONValue? {
        switch await follow(name, args, progress: { _, part, message in show("\(what) \(Int(part * 100))%  \(message)") }) {
        case .success(let r): return r
        case .failure(let e): show("\(what): \(e.message)"); NSSound.beep(); return nil
        }
    }

    /// File › Make Previews.
    func makePreviews() async {
        guard let r = await followInStatus("Previews", "footage.makePreviews", [:]) else { return }
        let bad = r["withoutPreview"]?.objectValue ?? [:]
        show(bad.isEmpty ? "Previews made: \(Int(r["made"]?.doubleValue ?? 0))" : "no preview: " + bad.values.compactMap(\.stringValue).joined(separator: "; "))
    }

    /// File › Copy Used Footage: says what would be copied, then does it.
    func copyFootage(to folder: URL) async {
        guard let plan = await callTool("footage.copy", .object(["folder": .string(folder.path), "dryRun": .bool(true)])) else { return }
        let files = plan["files"]?.arrayValue ?? [], away = plan["notHere"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let a = NSAlert()
        if files.isEmpty {
            a.messageText = away.isEmpty ? "The footage the film uses is on that disk already" : "Nothing to copy"
            a.informativeText = away.isEmpty ? "" : "Not connected: " + away.joined(separator: ", ") + "."
            a.runModal()
            return
        }
        a.messageText = "Copy \(files.count) file\(files.count == 1 ? "" : "s"), \(FootageWindow.size(plan["megabytes"]?.doubleValue ?? 0))?"
        a.informativeText = "Only what the film uses, whole files. Every copy is compared with its original, and the project then uses the copies." + (away.isEmpty ? "" : "\n\nNot connected, so not copied: " + away.joined(separator: ", ") + ".")
        a.addButton(withTitle: "Copy")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, let r = await followInStatus("Copying", "footage.copy", ["folder": .string(folder.path)]) else { return }
        show("Copied \(Int(r["copied"]?.doubleValue ?? 0)) files to \(folder.lastPathComponent)")
    }

    /// File › Find Missing Files.
    func findFootage(in folder: URL?) async {
        guard let r = await callTool("footage.find", .object(folder.map { ["folders": .array([.string($0.path)])] } ?? [:])) else { return }
        let found = r["found"]?.arrayValue?.count ?? 0, left = r["stillMissing"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        show(left.isEmpty ? found == 0 ? "no file is missing" : "Found \(found) file\(found == 1 ? "" : "s")" : "Found \(found); still missing: " + left.joined(separator: ", "))
    }
}
