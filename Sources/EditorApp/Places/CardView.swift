import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// One viewport for the project and any card or folder. A listing belongs
/// to its source; changing sources cancels it without touching the files.
@MainActor
final class CardView: NSView {
    struct Source: Equatable {
        var title: String
        var path: String
        var mac: String?
        var symbol = "sdcard"
        var volume: Bool { mac == nil && (symbol == "sdcard" || symbol == "externaldrive") }
    }

    struct Row: Equatable {
        var path: String, name: String, megabytes: Double
        var info: MediaInfo, picture: Bool, fingerprint: String
        var problem: String?
        var inProject: Bool

        func entry(remote: Bool) -> FootageItem {
            let a = MediaAsset(id: EntityID(path), path: path, name: name, fingerprint: fingerprint, info: info, kind: picture ? .image : .file)
            return FootageItem(asset: a, local: remote || problem != nil ? nil : path, source: self)
        }
    }

    weak var mainWindow: MainWindowController?
    weak var heading: PageHeading?
    var projectSummary = ""
    var onSelection: (() -> Void)?
    let browser = FootageBrowser()
    let side = NSScrollView(), sources = FootageSourceStack()
    private let state = FootageState()
    let importButton = SoftButton(title: "Import", target: nil, action: nil)
    let withPreviews = Toggle(checkboxWithTitle: "Keep previews to edit offline", target: nil, action: nil)
    let note = NSTextField(labelWithString: "")
    let showAdded = SoftButton(title: "Show in This project", target: nil, action: nil)
    private var imported: [EntityID] = []
    private let outcome = NSTextField(wrappingLabelWithString: "")
    private let select = SoftButton(title: "Select new", target: nil, action: nil)
    private let none = SoftButton(title: "Deselect", target: nil, action: nil)
    private let add = SoftButton(title: "Import files…", target: nil, action: nil)
    var found: [Source] = []
    private(set) var place: Source?
    private(set) var rows: [Row] = []
    private(set) var ticked: Set<String> = []
    private(set) var listing: Task<Void, Never>?
    private(set) var ejecting = false
    var discovery: Task<Void, Never>?
    var asleep = Set<String>()
    private var projectID: EntityID?
    private(set) var busy = false
    private var job: String?
    private(set) var projectShown = true
    private(set) var offlineMac: String?
    var waitingForCard = false
    override var isFlipped: Bool { true }

    init(_ owner: MainWindowController) {
        mainWindow = owner
        super.init(frame: .zero)
        owner.mediaPanel.full = browser
        browser.grid.pool = owner.mediaPanel
        browser.grid.toggle = { [weak self] item, on in self?.tick(item, on) }
        browser.onFilter = { [weak self] in self?.refresh() }
        browser.grid.onSelection = { [weak self] in self?.showSelection() }
        for v in [side, browser, state, note, outcome, importButton, withPreviews, select, none, add, showAdded] as [NSView] { addSubview(v) }
        side.drawsBackground = false
        side.hasVerticalScroller = true
        sources.orientation = .vertical
        sources.alignment = .leading
        sources.spacing = 5
        side.documentView = sources
        sources.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([sources.topAnchor.constraint(equalTo: side.contentView.topAnchor), sources.leadingAnchor.constraint(equalTo: side.contentView.leadingAnchor),
                                     sources.widthAnchor.constraint(equalTo: side.contentView.widthAnchor, constant: -8)])
        importButton.look = .main
        (importButton.target, importButton.action) = (self, #selector(importTicked))
        (select.target, select.action) = (self, #selector(tickAll))
        (none.target, none.action) = (self, #selector(tickNone))
        (add.target, add.action) = (owner.mediaPanel, #selector(MediaPoolPanel.importFiles))
        (showAdded.target, showAdded.action) = (self, #selector(revealImport))
        withPreviews.state = .on
        outcome.font = Theme.body
        outcome.textColor = Theme.text
        outcome.isSelectable = true
        note.font = Theme.body
        note.textColor = Theme.quiet
        note.lineBreakMode = .byTruncatingTail
        state.isHidden = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w: CGFloat = bounds.width < 1000 ? 168 : 200
        side.frame = NSRect(x: 20, y: 5, width: w, height: max(0, bounds.height - 20))
        let x = side.frame.maxX + 14, end = bounds.width - 20, y = bounds.height - 44
        let width = max(0, end - x)
        let h = outcome.isHidden ? 0 : ceil(outcome.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 150)).height ?? 0) + 8
        outcome.frame = NSRect(x: x, y: y - 29 - h, width: width, height: h)
        browser.frame = NSRect(x: x, y: 2, width: width, height: max(0, y - (projectShown ? 12 : 38 + h)))
        state.frame = NSRect(x: x, y: 0, width: max(0, end - x), height: bounds.height)
        func button(_ b: NSButton, _ x: CGFloat) {
            b.frame = NSRect(origin: NSPoint(x: x, y: y), size: b.intrinsicContentSize)
        }
        button(add, end - add.intrinsicContentSize.width)
        button(select, x)
        button(none, select.frame.maxX + 6)
        button(importButton, end - importButton.intrinsicContentSize.width)
        button(withPreviews, none.frame.maxX + 16)
        showAdded.frame = NSRect(origin: NSPoint(x: end - showAdded.intrinsicContentSize.width, y: y - 30), size: showAdded.intrinsicContentSize)
        let right = showAdded.isHidden ? end : showAdded.frame.minX - 8
        note.frame = NSRect(x: x, y: projectShown ? y + 5 : y - 25, width: max(0, (projectShown ? add.frame.minX - 10 : right) - x), height: 20)
    }

    func projectChanged() {
        guard let owner = mainWindow else { return }
        let changed = projectID != owner.project?.id
        projectID = owner.project?.id
        if changed { outcome.stringValue = "" }
        if projectShown {
            heading?.numbers = projectSummary
            if owner.mediaPanel.rows.isEmpty {
                if owner.project == nil {
                    message("film", "Start a project", "Create a project to bring in footage, or browse a card first.", "New project…") { (NSApp.delegate as? AppDelegate)?.newProject(nil) }
                } else {
                    message("photo.on.rectangle", "Bring in footage", "Choose files here, or browse a card or folder on the left.", "Import files…") { [weak owner] in owner?.mediaPanel.importFiles() }
                }
            } else {
                state.isHidden = true
                browser.isHidden = false
                browser.show(owner.mediaPanel.items, reset: changed)
                browser.grid.picked = owner.mediaPanel.browser.grid.picked
                refresh()
            }
        } else if !busy, let place, !rows.isEmpty {
            let paths = Set(owner.mediaPanel.rows.map(\.path))
            let names = Set(owner.mediaPanel.rows.map { $0.fingerprint + "/" + ($0.path as NSString).lastPathComponent })
            for i in rows.indices {
                rows[i].inProject = paths.contains(rows[i].path) || names.contains(rows[i].fingerprint + "/" + rows[i].name)
            }
            ticked.subtract(rows.filter(\.inProject).map(\.path))
            if changed { ticked.removeAll() }
            showRows(place, reset: false)
        }
    }

    func showProject() {
        guard !busy else { return }
        outcome.stringValue = ""
        listing?.cancel()
        projectShown = true
        offlineMac = nil
        waitingForCard = false
        place = nil
        rows = []
        ticked = []
        browser.showAll()
        projectChanged()
        sidebar()
    }

    func showOffline(_ name: String) {
        guard !busy else { return }
        outcome.stringValue = ""
        listing?.cancel()
        (projectShown, waitingForCard, place, rows, ticked) = (false, false, nil, [], [])
        offlineMac = name
        heading?.numbers = name
        message("desktopcomputer", "Mac asleep or offline", "Wake \(name) and check its connection.", "Look again") { [weak self] in self?.reload() }
        sidebar()
    }

    func firstCard() {
        guard !busy else { return }
        offlineMac = nil
        if let card = found.first(where: \.volume) { open(card); return }
        outcome.stringValue = ""
        listing?.cancel()
        (projectShown, waitingForCard, place, rows, ticked) = (false, true, nil, [], [])
        heading?.numbers = "Camera cards"
        message("sdcard", "No card connected", "Insert a camera card or choose a folder of footage.", "Choose folder…") { [weak self] in self?.chooseFolder() }
        sidebar()
    }

    func message(_ icon: String, _ title: String, _ detail: String, _ action: String = "", _ block: (() -> Void)? = nil) {
        browser.isHidden = true
        browser.grid.showVisible()
        state.isHidden = false
        state.show(icon, title, detail, action, block)
        refresh()
    }

    func letGo() {
        browser.grid.letGo()
        guard let listing, let place, place.mac == nil, Disks.isLeaving(place.path) else { return }
        listing.cancel()
        showEject(place)
    }

    private func showEject(_ source: Source) {
        listing = nil
        ejecting = true
        message("eject", "Ejecting \(source.title)…", "")
    }

    func open(_ source: Source) {
        guard !busy else { return }
        var p = source
        if p.mac == nil { p.path = (p.path as NSString).expandingTildeInPath }
        ejecting = false
        outcome.stringValue = ""
        listing?.cancel()
        offlineMac = nil
        if let volume = found.first(where: { $0.volume && $0.path == p.path && p.mac == nil }), p != volume {
            open(volume)
            return
        }
        if !found.contains(p) { found.append(p) }
        (projectShown, waitingForCard, place, rows, ticked) = (false, false, p, [], [])
        browser.grid.picked = []
        sidebar()
        heading?.numbers = p.title
        if p.mac == nil, Disks.isLeaving(p.path) { return showEject(p) }
        message("", "Reading \(p.title)…", "Looking for video, sound and pictures.")
        listing = Task { [weak self] in
            guard let self, let mainWindow, let tool = mainWindow.runtime.tool("footage.list") else { return }
            do {
                let r = try await tool.call(mainWindow.runtime.editor, arguments: .object(p.mac.map { ["path": .string(p.path), "on": .string($0)] } ?? ["path": .string(p.path)]))
                guard !Task.isCancelled else { return }
                listing = nil
                fill(r, p)
            } catch {
                guard !Task.isCancelled else { return }
                if p.mac == nil, Disks.isLeaving(p.path) { return letGo() }
                listing = nil
                let remote = p.mac != nil && asleep.contains(p.mac ?? "")
                let reason = ((error as? EditorError)?.message ?? error.localizedDescription).replacingOccurrences(of: p.path, with: p.title)
                message(p.symbol, remote ? "Mac asleep or offline" : "Can’t read this source",
                        remote ? "Wake the Mac and check its connection." : "\(reason.capitalizedFirst)\nCheck the connection and permission to read this folder.", "Look again") { [weak self] in self?.open(p) }
            }
        }
    }

    private func fill(_ r: JSONValue, _ p: Source) {
        let iso = ISO8601DateFormatter()
        rows = (r["files"]?.arrayValue ?? []).map { f in
            let sound = f["kind"]?.stringValue == "sound", still = f["kind"]?.stringValue == "picture"
            let date = f["recorded"]?.stringValue.flatMap { iso.date(from: $0) }
            let video = sound ? nil : VideoInfo(width: Int(f["width"]?.doubleValue ?? 0), height: Int(f["height"]?.doubleValue ?? 0),
                                               frameRate: f["frameRate"]?.doubleValue ?? 0, codec: f["codec"]?.stringValue ?? "",
                                               bitDepth: f["bitDepth"]?.doubleValue.map { Int($0) },
                                               transfer: f["transfer"]?.stringValue ?? (f["hdr"]?.boolValue == true ? "HDR" : nil))
            var info = MediaInfo(duration: Time(seconds: f["seconds"]?.doubleValue ?? 0), video: video,
                                 audio: sound || f["hasAudio"]?.boolValue == true ? AudioInfo(sampleRate: 48000, channels: 1, codec: "") : nil)
            info.recorded = date?.timeIntervalSince1970
            return Row(path: f["path"]?.stringValue ?? "", name: f["name"]?.stringValue ?? "",
                       megabytes: (f["bytes"]?.doubleValue ?? 0) / 1e6, info: info, picture: still, fingerprint: f["fingerprint"]?.stringValue ?? "",
                       problem: f["problem"]?.stringValue, inProject: f["media"]?.stringValue != nil)
        }
        guard !rows.isEmpty else {
            message(p.symbol, "No footage here", "No video, sound or pictures in this folder.", "Choose folder…") { [weak self] in self?.chooseFolder() }
            return
        }
        browser.grid.lookAgain()
        showRows(p, reset: true)
        tickAll()
    }

    private func showRows(_ p: Source, reset: Bool) {
        state.isHidden = true
        browser.isHidden = false
        browser.show(rows.map { $0.entry(remote: p.mac != nil) }, source: true, reset: reset)
        if reset { browser.grid.picked = [] }
        heading?.numbers = "\(p.title) · \(rows.count) file\(rows.count == 1 ? "" : "s") · \(rows.filter { !$0.inProject && $0.problem == nil }.count) new"
        refresh()
    }

    private var shown: [Row] {
        browser.grid.items.compactMap(\.source).filter { !$0.inProject && $0.problem == nil }
    }

    @objc func tickAll() { ticked.formUnion(shown.map(\.path)); refresh() }
    @objc func tickNone() { ticked.subtract(shown.map(\.path)); refresh() }

    private func tick(_ entry: FootageItem, _ on: Bool) {
        guard !busy else { refresh(); return }
        let picked = browser.grid.picked
        let which = picked.contains(entry.id) ? picked : [entry.id]
        for row in shown where which.contains(EntityID(row.path)) {
            if on { ticked.insert(row.path) } else { ticked.remove(row.path) }
        }
        refresh()
    }

    nonisolated static func size(_ mb: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(mb * 1e6), countStyle: .file)
    }

    private func showSelection() {
        onSelection?()
        guard projectShown else { return }
        let files = browser.grid.selection
        note.lineBreakMode = .byTruncatingMiddle
        guard !files.isEmpty else {
            note.stringValue = "Skim to preview · I and O mark a range"
            note.toolTip = note.stringValue
            return
        }
        let attach = mainWindow?.footagePlace.link.number.map { "Return attaches to shot \($0)" }
        if files.count == 1, let file = files.first {
            let duration = file.marks?.duration ?? (file.isImage ? Time(seconds: MediaAsset.stillDefaultSeconds) : file.info.duration)
            let length = (duration.seconds * 100).rounded() / 100
            let action = attach.map { $0 + " · " } ?? "Return adds "
            let mark = file.kind == .file && mainWindow?.mediaPanel.places[file.id] != .missing ? " · I and O mark a range" : ""
            note.stringValue = "\(action)\(file.name) · \(length.formatted()) s" + mark
        } else {
            let action = attach.map { "\($0) · \(files.count) selected" } ?? "Return adds \(files.count) selected at the playhead"
            note.stringValue = action
        }
        note.toolTip = note.stringValue
    }

    private func refresh() {
        showSelection()
        let from = !projectShown && state.isHidden
        for v in [select, none, withPreviews, importButton] as [NSView] { v.isHidden = !from }
        add.isHidden = !projectShown || !state.isHidden
        note.isHidden = !state.isHidden
        showAdded.isHidden = !from || busy || imported.isEmpty || outcome.stringValue.isEmpty
        outcome.isHidden = !from || outcome.stringValue.isEmpty
        select.isEnabled = !busy
        none.isEnabled = !busy
        withPreviews.isEnabled = !busy && place?.mac == nil
        if place?.mac != nil { withPreviews.state = .on }
        if browser.grid.ticked != ticked { browser.grid.ticked = ticked }
        let available = shown, chosen = available.filter { ticked.contains($0.path) }
        let hidden = ticked.count - chosen.count
        let mb = chosen.map(\.megabytes).reduce(0, +)
        let noProject = mainWindow?.project == nil
        importButton.title = busy ? "Stop" : noProject ? "New project…" : chosen.isEmpty ? "Import" : "Import \(chosen.count) · \(Self.size(mb))"
        importButton.isEnabled = busy ? job != nil : noProject || !chosen.isEmpty
        if from, !busy {
            note.lineBreakMode = .byTruncatingTail
            let bad = browser.grid.items.filter { $0.source?.problem != nil }.count
            let count = available.isEmpty ? "No new files shown" : "\(chosen.count) checked for import"
            note.stringValue = count + (hidden > 0 ? " · \(hidden) hidden, excluded from import" : "")
                + (bad > 0 ? " · \(bad) unreadable" : "")
                + (available.isEmpty ? "" : " · Space toggles highlighted files")
            note.toolTip = note.stringValue
        }
        needsLayout = true
    }

    @objc private func revealImport() {
        showProject()
        mainWindow?.mediaPanel.select(imported)
        browser.grid.revealPicked()
    }

    @objc func importTicked() {
        if busy { if let job { Task { try? await mainWindow?.runtime.jobs.cancel(job) } }; return }
        guard let place, let mainWindow else { return }
        guard let session = mainWindow.openSession else { (NSApp.delegate as? AppDelegate)?.newProject(nil); return }
        let requested = shown.filter { ticked.contains($0.path) }.map(\.path)
        let paths = requested.map(JSONValue.string)
        guard !paths.isEmpty else { return }
        var args: [String: JSONValue] = ["paths": .array(paths), "previews": .bool(withPreviews.state == .on)]
        if let m = place.mac { args["on"] = .string(m) }
        let previews = withPreviews.state == .on
        let previous = Set(mainWindow.mediaPanel.rows.map(\.id))
        outcome.stringValue = ""
        busy = true
        refresh()
        sidebar()
        Task {
            defer { job = nil; busy = false; importButton.progress = nil; refresh(); sidebar(); projectChanged() }
            guard await mainWindow.runtime.editor.session === session else { return }
            let result = await mainWindow.follow("footage.import", args) { [weak self] id, part, message in
                self?.job = id
                self?.importButton.isEnabled = true
                self?.importButton.progress = part
                self?.note.stringValue = message.capitalizedFirst
            }
            guard mainWindow.openSession === session else { ticked = []; return }
            let media = await session.project.media
            let added: [MediaAsset]
            switch result {
            case .success(let r):
                let ids = Set((r["added"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue })
                added = media.filter { ids.contains($0.id.raw) }
            case .failure:
                // A cancelled job has no result. The command may already
                // have added the files before it started making previews.
                let paths = Set(requested.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
                added = media.filter { !previous.contains($0.id) && paths.contains(URL(fileURLWithPath: $0.path).standardizedFileURL.path) }
            }
            let ids = added.map(\.id)
            _ = await mainWindow.until(2) { ids.allSatisfy { id in mainWindow.mediaPanel.rows.contains { $0.id == id } } }
            guard mainWindow.openSession === session else { return }
            ticked.subtract(added.map(\.path))
            imported = ids
            if !ids.isEmpty {
                mainWindow.mediaPanel.browser.showAll()
                mainWindow.mediaPanel.select(ids)
            }
            let package = session.url
            let bare = previews ? (try? await MediaReads.files.run {
                added.filter { Previews.made($0, package: package) == nil }.count
            }) ?? 0 : 0
            guard mainWindow.openSession === session else { return }
            var report = "\(ids.count) of \(requested.count) added."
            switch result {
            case .success(let r):
                for key in ["failed", "withoutPreview"] {
                    if let reason = r[key]?.objectValue?.values.compactMap(\.stringValue).sorted().first { report += " " + reason.capitalizedFirst }
                }
            case .failure(let error):
                report = (error.message == "stopped" ? "Import stopped." : error.message.capitalizedFirst) + " " + report
            }
            if bare > 0 { report += " \(bare) without previews. Connect the originals and choose Manage › Make previews." }
            if ids.count < requested.count { report += " Check the source and retry the remaining files." }
            outcome.stringValue = report
            outcome.toolTip = report
            mainWindow.mediaPanel.lookAgain()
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
        } catch { return .failure(ToolFailure(message: (error as? EditorError)?.message ?? error.localizedDescription)) }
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
            _ = await Sheets.run(a, on: window, about: self)
            return
        }
        a.messageText = "Copy \(files.count) file\(files.count == 1 ? "" : "s"), \(CardView.size(plan["megabytes"]?.doubleValue ?? 0))?"
        a.informativeText = "Only what the film uses, whole files. Every copy is compared with its original, and the project then uses the copies." + (away.isEmpty ? "" : "\n\nNot connected, so not copied: " + away.joined(separator: ", ") + ".")
        a.addButton(withTitle: "Copy")
        a.addButton(withTitle: "Cancel")
        guard await Sheets.run(a, on: window, about: self) == .alertFirstButtonReturn, let r = await followInStatus("Copying", "footage.copy", ["folder": .string(folder.path)]) else { return }
        show("Copied \(Int(r["copied"]?.doubleValue ?? 0)) files to \(folder.lastPathComponent)")
    }

    /// File › Find Missing Files.
    func findFootage(in folder: URL?) async {
        guard let r = await callTool("footage.find", .object(folder.map { ["folders": .array([.string($0.path)])] } ?? [:])) else { return }
        let found = r["found"]?.arrayValue?.count ?? 0, left = r["stillMissing"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        show(left.isEmpty ? found == 0 ? "no file is missing" : "Found \(found) file\(found == 1 ? "" : "s")" : "Found \(found); still missing: " + left.joined(separator: ", "))
    }
}
