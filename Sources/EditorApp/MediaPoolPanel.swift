import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The Media panel: every file in the project's media pool. Drag a row onto
/// the timeline to place it there, double-click to add it at the playhead;
/// relink a moved file or remove unused ones.
@MainActor
final class MediaPoolPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {
    weak var owner: MainWindowController?

    private let table = NSTableView()
    private var project: Project?
    private(set) var rows: [MediaAsset] = []
    private let info = NSTextField(labelWithString: "")
    /// Where each file is; a card may come and go.
    enum Place: String { case here = "", preview = "preview only", missing }
    private(set) var places: [EntityID: Place] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.11, alpha: 1).cgColor
        for (id, title, w) in [("name", "Name", 100.0), ("kind", "Kind", 44.0), ("length", "Length", 60.0), ("used", "Used", 36.0), ("where", "Original", 92.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            (c.width, c.minWidth) = (w, id == "name" ? 60 : w)
            table.addTableColumn(c)
        }
        // All of them fit the panel: the name gives way.
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.intercellSpacing.width = 8
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(addAtPlayhead)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true

        func b(_ t: String, _ a: Selector, _ tip: String) -> NSButton {
            let x = NSButton(title: t, target: self, action: a)
            x.bezelStyle = .rounded
            x.controlSize = .small
            x.toolTip = tip
            return x
        }
        let bar1 = NSStackView(views: [b("Import…", #selector(importFiles), "Add files to the pool and the timeline"),
                                       b("From card…", #selector(fromCard), "See everything on a card and add it with small previews"),
                                       b("Add at playhead", #selector(addAtPlayhead), "Place the selected files at the playhead"),
                                       b("Relink…", #selector(relink), "Point the selected file at a moved or replaced file")])
        let bar2 = NSStackView(views: [b("Remove unused", #selector(removeUnused), "Take files no clip uses out of the pool (the files stay on disk)"),
                                       b("Show in Finder", #selector(reveal), "")])
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: 11)
        info.lineBreakMode = .byTruncatingMiddle
        let stack = NSStackView(views: [bar1, bar2, scroll, info])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
            info.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(project p: Project?) {
        guard p?.media != project?.media || p?.tracks != project?.tracks else { project = p; return }
        let picked = Set(table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil })
        project = p
        rows = p?.media.filter { !$0.isHyperFrames } ?? []
        table.reloadData()
        table.selectRowIndexes(IndexSet(rows.indices.filter { picked.contains(rows[$0].id) }), byExtendingSelection: false)
        summary()
        lookAgain()
    }

    private func summary() {
        let missing = rows.filter { places[$0.id] == .missing }.count, away = rows.filter { places[$0.id] == .preview }.count
        info.stringValue = "\(rows.count) items" + (away > 0 ? " · \(away) edited from previews" : "") + (missing > 0 ? " · \(missing) missing: File › Footage › Find Missing Files" : "")
    }

    /// Checks which files are here, off the main thread: a disk may be slow to answer.
    func lookAgain() {
        let files = rows.filter { $0.layer == nil }, package = owner?.window?.representedURL
        looking?.cancel()
        looking = Task { [weak self] in
            let now = await Task.detached {
                Dictionary(files.map { a -> (EntityID, Place) in
                    (a.id, a.original(package: package) != nil ? .here : package.flatMap { Previews.made(a, package: $0) } != nil ? .preview : .missing)
                }, uniquingKeysWith: { a, _ in a })
            }.value
            guard let self, !Task.isCancelled, now != places else { return }
            places = now
            table.reloadData(forRowIndexes: IndexSet(rows.indices), columnIndexes: IndexSet(table.tableColumns.indices))
            summary()
        }
    }

    private var looking: Task<Void, Never>?

    private var used: Set<EntityID> { Set(project?.tracks.flatMap { $0.clips.map(\.asset) } ?? []) }
    var selected: [MediaAsset] { table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil } }

    func select(_ ids: [EntityID]) {
        table.selectRowIndexes(IndexSet(rows.indices.filter { ids.contains(rows[$0].id) }), byExtendingSelection: false)
    }

    override func layout() {
        super.layout()
        if bounds.width > 300 { table.sizeToFit() }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let a = rows[row]
        let text: String = switch col?.identifier.rawValue {
        case "name": a.name
        case "kind": a.layer.map { $0.engine == .html ? "page" : $0.engine.rawValue } ?? (a.isImage ? "picture" : a.info.video != nil ? "video" : "sound")
        case "length": a.isImage ? "—" : MainWindowController.format(a.info.duration)
        case "where": places[a.id]?.rawValue ?? ""
        default: used.contains(a.id) ? "✓" : ""
        }
        let f = NSTextField(labelWithString: text)
        f.lineBreakMode = .byTruncatingMiddle
        if places[a.id] == .missing { f.textColor = .systemRed }
        if places[a.id] == .preview, col?.identifier.rawValue == "where" { f.textColor = .secondaryLabelColor }
        f.toolTip = a.layer == nil ? a.path + (a.credit?.licence.map { "\nLicence: \($0)" } ?? "") : "Made by code, kept in the project"
        return f
    }

    /// Files drag out as file URLs, so they can also go to other programs; layers by their id.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard rows[row].layer != nil else { return URL(fileURLWithPath: rows[row].path) as NSURL }
        let i = NSPasteboardItem()
        i.setString(rows[row].id.raw, forType: Self.layerType)
        return i
    }

    static let layerType = NSPasteboard.PasteboardType("bombilla.layer")

    // MARK: actions

    @objc private func importFiles() { (NSApp.delegate as? AppDelegate)?.importMedia(nil) }

    @objc private func fromCard() { (NSApp.delegate as? AppDelegate)?.importFromCard(nil) }

    @objc func addAtPlayhead() {
        guard !selected.isEmpty, let owner, let project else { return }
        Task { await owner.place(selected, in: project, at: owner.timeline.pendingSeek ?? owner.runtime.player.currentTime, track: nil) }
    }

    @objc private func relink() {
        guard let a = selected.first(where: { $0.layer == nil }) else { owner?.show("select a file in the Media list"); return }
        let panel = NSOpenPanel()
        panel.message = "Choose the file that replaces \(a.name)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await owner?.runTool("media.relink", .object(["id": .string(a.id.raw), "path": .string(url.path)])) }
    }

    @objc private func removeUnused() {
        let ids = (selected.isEmpty ? rows : selected).filter { !used.contains($0.id) }.map { JSONValue.string($0.id.raw) }
        guard !ids.isEmpty else { owner?.show("every file here is used by a clip"); return }
        Task { await owner?.runTool("media.remove", .object(["ids": .array(ids)])) }
    }

    @objc private func reveal() {
        let urls = selected.filter { $0.layer == nil }.map { URL(fileURLWithPath: $0.path) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}
