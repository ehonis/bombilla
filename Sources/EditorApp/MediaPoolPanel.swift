import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The Media panel: every file in the project's media pool. Drag a row onto
/// the timeline to place it there, double-click or Return adds it at the playhead;
/// relink a moved file or remove unused ones.
@MainActor
final class MediaPoolPanel: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    weak var owner: MainWindowController?

    private let table = NSTableView()
    private let films = Filmstrips()
    private weak var unused: NSView?
    private let empty = NSTextField(wrappingLabelWithString: "Everything you import or an agent makes is listed here. Drop files on the window, or press Import.")
    private var project: Project?
    private(set) var rows: [MediaAsset] = []
    private let info = NSTextField(labelWithString: "")
    /// Where each file is; a card may come and go.
    enum Place: String { case here = "", preview = "preview only", missing }
    private(set) var places: [EntityID: Place] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.pane.cgColor
        table.addTableColumn(NSTableColumn(identifier: .init("file")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 60
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.target = self
        table.doubleAction = #selector(addAtPlayhead)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.menu = rowMenu()
        films.onNew = { [weak self] in self?.showPictures() }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(showPictures), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        func b(_ t: String, _ a: Selector, _ tip: String) -> SoftButton {
            let x = SoftButton(title: t, target: self, action: a)
            x.toolTip = tip
            return x
        }
        let add = b("Import…", #selector(importFiles), "Add files to the project and the timeline (⌘I)")
        add.image = Theme.symbol("plus", 11, .semibold)
        add.imagePosition = .imageLeading
        let spare = b("Remove unused", #selector(removeUnused), "Take files no clip uses out of the project. They stay on disk")
        spare.image = Theme.symbol("trash", 12, .medium, "Remove unused")
        spare.imagePosition = .imageOnly
        spare.setAccessibilityLabel("Remove unused")
        unused = spare
        let bar = NSStackView(views: [add, b("From card…", #selector(fromCard), "See everything on a camera card and take what you want (⇧⌘I)"), spare])
        info.textColor = Theme.quiet
        info.font = Theme.small
        info.lineBreakMode = .byTruncatingMiddle
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        empty.font = Theme.body
        empty.textColor = Theme.quiet
        let stack = NSStackView(views: [bar, empty, scroll, info])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20), empty.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            info.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
        ])
    }

    /// What can be done with a file, on a right-click.
    private func rowMenu() -> NSMenu {
        let m = NSMenu()
        for (t, a) in [("Add at the playhead", #selector(addAtPlayhead)), ("Point at another file…", #selector(relink)), ("Show in Finder", #selector(reveal)), ("Remove from the project", #selector(removeUnused))] {
            m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self
        }
        m.delegate = self
        return m
    }

    /// A right-click acts on the row under the mouse, as in Finder.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let r = table.clickedRow
        if r >= 0, !table.selectedRowIndexes.contains(r) { table.selectRowIndexes([r], byExtendingSelection: false) }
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
        empty.isHidden = !rows.isEmpty
        unused?.isHidden = rows.isEmpty
        info.stringValue = rows.isEmpty ? "" : "\(rows.count) \(rows.count == 1 ? "file" : "files")" + (away > 0 ? " · \(away) edited from previews" : "") + (missing > 0 ? " · \(missing) missing: File › Footage › Find Missing Files" : "")
    }

    /// Checks which files are here, off the main thread: a disk may be slow to answer.
    func lookAgain() {
        let files = rows.filter { $0.layer == nil }, package = owner?.window?.representedURL
        looking?.cancel()
        looking = Task { [weak self] in
            let (now, paths) = await Task.detached { () -> ([EntityID: Place], [EntityID: String]) in
                let places = files.map { a -> (EntityID, Place) in
                    (a.id, a.original(package: package) != nil ? .here : package.flatMap { Previews.made(a, package: $0) } != nil ? .preview : .missing)
                }
                let paths = files.map { a in (a.id, a.here(package: package, small: true).path) }
                return (Dictionary(places, uniquingKeysWith: { a, _ in a }), Dictionary(paths, uniquingKeysWith: { a, _ in a }))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.files = paths
            defer { showPictures() }
            guard now != places else { return }
            places = now
            films.lookAgain()
            owner?.footageChecked()
            table.reloadData(forRowIndexes: IndexSet(rows.indices), columnIndexes: IndexSet(table.tableColumns.indices))
            summary()
        }
    }

    private var looking: Task<Void, Never>?
    /// The file each picture is read from.
    private var files: [EntityID: String] = [:]

    private var used: Set<EntityID> { Set(project?.tracks.flatMap { $0.clips.map(\.asset) } ?? []) }
    var selected: [MediaAsset] { table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil } }

    func select(_ ids: [EntityID]) {
        table.selectRowIndexes(IndexSet(rows.indices.filter { ids.contains(rows[$0].id) }), byExtendingSelection: false)
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MediaRow() }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let a = rows[row], v = MediaCell()
        let kind = a.layer.map { $0.isNative ? "Text or shape" : $0.output == .audio ? "Sound made by code" : "Made by code" } ?? (a.isImage ? "Picture" : a.info.video != nil ? "Video" : "Sound")
        let uses = project?.tracks.reduce(0) { $0 + $1.clips.filter { $0.asset == a.id }.count } ?? 0
        v.name = a.layer == nil ? (a.name as NSString).deletingPathExtension : a.name
        v.about = kind + (a.isImage ? "" : " · " + MainWindowController.format(a.info.duration)) + (uses == 0 ? " · not used" : uses == 1 ? "" : " · \(uses) times")
        v.symbol = a.layer != nil ? "curlybraces" : a.info.video == nil ? "waveform" : "film"
        v.tint = a.info.video == nil ? Theme.soundLight : a.layer != nil ? Theme.layerLight : Theme.footageLight
        switch places[a.id] {
        case .missing: v.warning = "Missing"
        case .preview: v.warning = "From its preview"
        default: break
        }
        v.toolTip = a.layer == nil ? a.path + (a.credit?.license.map { "\nLicense: \($0)" } ?? "") : "Made by code, kept in the project"
        v.picture = picture(a)
        return v
    }

    private func picture(_ a: MediaAsset) -> CGImage? {
        guard a.layer == nil, a.info.video != nil, let path = files[a.id] else { return nil }
        let middle = a.isImage ? 0 : a.info.duration.seconds / 2
        return films.picture(URL(fileURLWithPath: path), at: middle, level: max(0, Filmstrips.level(middle)), still: a.isImage)
    }

    /// Asks for the pictures of the rows in sight, and puts in those that came.
    @objc private func showPictures() {
        films.begin()
        let seen = table.rows(in: table.visibleRect)
        for i in seen.location..<min(rows.count, seen.location + seen.length) {
            guard let v = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? MediaCell, let p = picture(rows[i]) else { continue }
            if v.picture !== p { v.picture = p }
        }
        films.end()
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
        guard !selected.isEmpty, let owner else { return }
        let files = selected
        Task { await owner.addAtPlayhead(files) }
    }

    /// The list has the keys: Return adds what is selected.
    var isListFocused: Bool { window?.firstResponder === table }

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

/// A chosen row is a soft plate, not a bar of color.
private final class MediaRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirty: NSRect) {
        Theme.control.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
    }
}

/// A file in the list: its picture, its name and what it is.
private final class MediaCell: NSView {
    var name = "", about = "", symbol = "film", warning: String?
    var tint = Theme.quiet
    var picture: CGImage? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let box = NSRect(x: 7, y: 7, width: 78, height: bounds.height - 14), shape = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        Theme.raised.setFill()
        shape.fill()
        if let picture, let c = NSGraphicsContext.current?.cgContext {
            c.saveGState()
            shape.addClip()
            c.translateBy(x: box.midX, y: box.midY)
            c.scaleBy(x: 1, y: -1)
            let own = CGFloat(picture.width) / CGFloat(max(1, picture.height)), fit = own > box.width / box.height ? NSSize(width: box.height * own, height: box.height) : NSSize(width: box.width, height: box.width / own)
            c.draw(picture, in: CGRect(x: -fit.width / 2, y: -fit.height / 2, width: fit.width, height: fit.height))
            c.restoreGState()
        } else if let i = Theme.symbol(symbol, 16, tint) {
            i.draw(in: NSRect(x: box.midX - i.size.width / 2, y: box.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let left = box.maxX + 12, room = max(0, bounds.width - left - 10), options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        NSAttributedString(string: name, attributes: [.font: Theme.font(12.5, .medium), .foregroundColor: Theme.text])
            .draw(with: NSRect(x: left, y: bounds.midY - 17, width: room, height: 17), options: options)
        let line = NSMutableAttributedString()
        if let warning { line.append(NSAttributedString(string: warning + " · ", attributes: [.font: Theme.font(11, .medium), .foregroundColor: warning == "Missing" ? Theme.wrong : Theme.you])) }
        line.append(NSAttributedString(string: about, attributes: [.font: Theme.small, .foregroundColor: Theme.quiet]))
        line.draw(with: NSRect(x: left, y: bounds.midY + 1, width: room, height: 15), options: options)
    }
}
