import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The source of a layer: its files, the command that runs it and its
/// controls, to read and change by hand. Saving is one step that can be
/// undone, the same as an agent's layer.write.
@MainActor
final class CodeWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
    weak var main: MainWindowController?
    let layer: EntityID
    let list = NSTableView()
    let text = NSTextView()
    let save = SoftButton(title: "Save", target: nil, action: nil)
    private let info = NSTextField(wrappingLabelWithString: "")
    private let removeButton = SoftButton(title: "Remove", target: nil, action: nil)

    /// The layer as it was when what is shown was read.
    private var asset: MediaAsset?
    private var rows: [Row] = []
    /// Text changed here and not saved yet.
    private var edited: [Row: String] = [:]
    private var showing: Row?

    enum Row: Hashable {
        case command, controls, file(String)
        var name: String {
            switch self {
            case .command: "Command"
            case .controls: "Controls"
            case .file(let p): p
            }
        }
    }

    init(main: MainWindowController, layer: EntityID) {
        self.main = main
        self.layer = layer
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.minSize = NSSize(width: 600, height: 360)
        w.isReleasedWhenClosed = false
        Theme.dress(w)
        super.init(window: w)
        w.delegate = self
        let c = NSTableColumn(identifier: .init("name"))
        c.title = "Files"
        list.addTableColumn(c)
        list.headerView = nil
        list.dataSource = self
        list.delegate = self
        list.rowHeight = 22
        let files = NSScrollView()
        files.documentView = list
        files.hasVerticalScroller = true
        Theme.dress(list)

        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textColor = Theme.text
        text.backgroundColor = Theme.pane
        text.insertionPointColor = Theme.you
        text.isRichText = false
        text.allowsUndo = true
        text.usesFindBar = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.delegate = self
        let source = NSScrollView()
        source.documentView = text
        source.hasVerticalScroller = true
        source.backgroundColor = Theme.pane
        Theme.round(source)

        let split = GapSplitView()
        split.isVertical = true
        split.addArrangedSubview(files)
        split.addArrangedSubview(source)
        files.widthAnchor.constraint(greaterThanOrEqualToConstant: 170).isActive = true
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)

        func b(_ x: NSButton, _ a: Selector, _ key: String = "") -> NSButton {
            x.bezelStyle = .rounded
            x.target = self
            x.action = a
            x.keyEquivalent = key
            return x
        }
        info.font = .systemFont(ofSize: 11)
        info.textColor = Theme.quiet
        info.maximumNumberOfLines = 4
        info.isSelectable = true
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [b(SoftButton(title: "Add file…", target: nil, action: nil), #selector(addFile)), b(removeButton, #selector(removeFile)),
                                      info, NSView(), b(save, #selector(saveAll), "s")])
        save.keyEquivalentModifierMask = .command
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let all = NSStackView(views: [split, bar])
        all.orientation = .vertical
        all.spacing = 0
        all.distribution = .fill
        all.translatesAutoresizingMaskIntoConstraints = false
        w.contentView!.addSubview(all)
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: w.contentView!.leadingAnchor), all.trailingAnchor.constraint(equalTo: w.contentView!.trailingAnchor),
            all.topAnchor.constraint(equalTo: w.contentView!.topAnchor), all.bottomAnchor.constraint(equalTo: w.contentView!.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: all.widthAnchor), split.widthAnchor.constraint(equalTo: all.widthAnchor),
        ])
        WindowState.attach(w, name: "Code", directory: main.runtime.editor.settings.directory, split: split, defaultSplitPosition: 210)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: what is shown

    /// Follows the project: an agent's changes show at once, except over text
    /// that was changed here and not saved.
    func update() {
        guard let a = main?.project?.media.first(where: { $0.id == layer }), a.layer != nil else {
            // Unsaved text stays until the layer is back or the window is closed.
            if edited.isEmpty { close() } else { info.stringValue = Self.gone; info.textColor = Theme.wrong }
            return
        }
        window?.title = "Code of \(a.name)"
        showState()
        guard a.layer != asset?.layer else { return }
        asset = a
        rows = (a.layer!.engine == .script ? [.command] : []) + [.controls] + a.layer!.files.keys.sorted().map { .file($0) }
        rows += edited.keys.filter { !rows.contains($0) }
        list.reloadData()
        let i = showing.flatMap(rows.firstIndex) ?? rows.firstIndex { $0 == .file(a.layer!.entry ?? "") } ?? rows.firstIndex { if case .file = $0 { true } else { false } } ?? 0
        list.selectRowIndexes([i], byExtendingSelection: false)
        show(rows[i])
    }

    func showState() {
        let changed = edited.isEmpty ? "" : "Not saved yet. "
        info.textColor = Theme.quiet
        switch main?.layerStates[layer] {
        case .failed(let why): info.stringValue = changed + why; info.textColor = Theme.wrong
        case .rendering(let f): info.stringValue = changed + "Rendering \(Int(f * 100))%"
        case .ready: info.stringValue = changed
        case .notAllowed: info.stringValue = changed + "Its code came with the project and has not run on this Mac."
        case nil: info.stringValue = changed
        }
        save.isEnabled = !edited.isEmpty
        window?.isDocumentEdited = !edited.isEmpty
    }

    private func stored(_ r: Row) -> String? {
        guard let l = asset?.layer, let package = main?.window?.representedURL else { return nil }
        switch r {
        case .command: return Self.pretty(l.command ?? [])
        case .controls: return Self.pretty(l.params.map { p in var p = p; p.marker = nil; return p })
        case .file(let path):
            guard let f = l.files[path], let d = try? ProjectFiles(package: package).read(f), d.count < 5_000_000 else { return nil }
            return String(data: d, encoding: .utf8)
        }
    }

    private static func pretty(_ v: some Encodable) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(data: e.encode(v), encoding: .utf8)) ?? ""
    }

    private func show(_ r: Row) {
        let s = edited[r] ?? stored(r), same = showing == r && text.string == s
        showing = r
        if !same {
            text.string = s ?? "This file is not text."
            text.undoManager?.removeAllActions(withTarget: text.textStorage!)
        }
        text.isEditable = s != nil
        if case .file(let p) = r { removeButton.isEnabled = p != asset?.layer?.entry } else { removeButton.isEnabled = false }
    }

    func textDidChange(_ n: Notification) {
        guard let r = showing else { return }
        edited[r] = text.string == stored(r) ? nil : text.string
        showState()
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { QuietRow() }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let l = NSTextField(labelWithString: rows[row].name)
        l.font = .systemFont(ofSize: 12, weight: { if case .file = rows[row] { .regular } else { .semibold } }())
        l.lineBreakMode = .byTruncatingMiddle
        let cell = NSTableCellView()
        l.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(l)
        NSLayoutConstraint.activate([l.centerYAnchor.constraint(equalTo: cell.centerYAnchor), l.leadingAnchor.constraint(equalTo: cell.leadingAnchor), l.trailingAnchor.constraint(equalTo: cell.trailingAnchor)])
        return cell
    }
    func tableViewSelectionDidChange(_ n: Notification) {
        guard rows.indices.contains(list.selectedRow), rows[list.selectedRow] != showing else { return }
        show(rows[list.selectedRow])
    }

    // MARK: changing it

    /// Shows a file and types into it (the self-test).
    func type(_ s: String, into path: String) {
        guard let i = rows.firstIndex(of: .file(path)) else { return }
        list.selectRowIndexes([i], byExtendingSelection: false)
        show(rows[i])
        text.string = s
        textDidChange(Notification(name: NSText.didChangeNotification))
    }

    private static let gone = "This layer is not in the open project any more, so the changes cannot be saved. Copy them, or open its project again."

    @objc func saveAll() { Task { await saveNow() } }

    /// Whether everything typed is saved.
    @discardableResult
    private func saveNow() async -> Bool {
        guard let editor = main?.runtime.editor, main?.project?.media.contains(where: { $0.id == layer }) == true else {
            complain(EditorError.invalid(Self.gone))
            return false
        }
        var c = LayerEdit.Change()
        do {
            for (r, s) in edited {
                switch r {
                case .file(let p): c.files[p] = .some(Data(s.utf8))
                case .command:
                    guard let list = try JSONValue.parse(Data(s.utf8)).arrayValue, list.allSatisfy({ $0.stringValue != nil }) else {
                        throw EditorError.invalid("the command is a list of texts: [\"python3\", \"draw.py\", \"{out}\"]")
                    }
                    c.command = list.compactMap(\.stringValue)
                case .controls:
                    c.params = try LayerTools.params(try JSONValue.parse(Data(s.utf8)))
                    // A control keeps its value unless another one was written here.
                    for p in c.params! where asset?.layer?.params.first(where: { $0.name == p.name }).map({ $0.value != p.value }) == true { c.values[p.name] = p.value }
                }
            }
        } catch {
            complain(error)
            return false
        }
        let sent = edited
        do {
            try await LayerEdit.write(c, to: layer, editor: editor)
            // What was typed meanwhile stays.
            edited = edited.filter { sent[$0.key] != $0.value }
            showState()
            return edited.isEmpty
        } catch {
            complain(error)
            return false
        }
    }

    private func complain(_ error: Error) {
        info.stringValue = (error as? EditorError)?.message ?? "\(error)"
        info.textColor = Theme.wrong
    }

    @objc private func addFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Files are copied into the project: scripts, pictures, fonts, libraries."
        Task {
            guard await Sheets.run(panel, on: self.window, about: main) == .OK, let editor = main?.runtime.editor else { return }
            var c = LayerEdit.Change()
            do { for u in panel.urls { c.files[u.lastPathComponent] = .some(try Data(contentsOf: u)) } } catch { return complain(error) }
            write(c, editor)
        }
    }

    @objc private func removeFile() {
        guard case .file(let p) = showing, let editor = main?.runtime.editor else { return }
        edited[.file(p)] = nil
        showing = nil
        var c = LayerEdit.Change()
        c.files[p] = .some(nil)
        write(c, editor)
    }

    private func write(_ c: LayerEdit.Change, _ editor: Editor) {
        Task { do { try await LayerEdit.write(c, to: layer, editor: editor) } catch { complain(error) } }
    }

    func windowShouldClose(_ w: NSWindow) -> Bool {
        guard !edited.isEmpty else { return true }
        Task { if await mayGo() { close() } }
        return false
    }

    /// Asks about text that is not saved. True when the window may go.
    func mayGo() async -> Bool {
        guard !edited.isEmpty else { return true }
        window?.makeKeyAndOrderFront(nil)
        let a = NSAlert()
        a.messageText = "Save the changes to this code?"
        a.informativeText = window?.title ?? ""
        for t in ["Save", "Cancel", "Don't Save"] { a.addButton(withTitle: t) }
        switch await Sheets.run(a, on: window) {
        case .alertFirstButtonReturn: return await saveNow()
        case .alertSecondButtonReturn: return false
        default:
            edited = [:]
            return true
        }
    }

    func windowWillClose(_ n: Notification) { main?.codeClosed(layer) }
}
