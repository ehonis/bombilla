import AppKit
import EditorCore
import EditorKit

/// Help › Keyboard Shortcuts: every key, grouped, with what it does. The
/// timeline keys come from the current keymap (so a changed key shows
/// here); the menu keys are listed after them. Settings › Keys changes them.
@MainActor
final class ShortcutsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    weak var app: AppDelegate?
    let table = KeysTable()
    let filter: NSSearchField = SoftSearchField()
    private(set) var rows: [(group: String, key: String, action: String)] = []
    struct Action {
        let group: String, title: String
        var keys: [String]
        var bindings: [Keymap.Binding]
    }
    private var actions: [Action] = []
    private(set) var shown: [Action] = []
    lazy var change = SoftButton(title: "Change key…", target: self, action: #selector(changeKeys))

    init(app: AppDelegate) {
        self.app = app
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 620), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Keyboard Shortcuts"
        w.contentMinSize = NSSize(width: 590, height: 380)
        Theme.dress(w)
        super.init(window: w)
        for (id, title, width) in [("group", "", 90.0), ("key", "Keys", 184.0), ("action", "Action", 286.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 30
        table.headerView = nil
        table.setAccessibilityLabel("Keyboard shortcuts")
        table.target = self
        table.doubleAction = #selector(changeKeys)
        table.onReturn = { [weak self] in self?.changeKeys() }
        table.tableColumns.last?.resizingMask = .autoresizingMask
        let scroll = NSScrollView()
        scroll.documentView = table
        Theme.dress(table)
        scroll.layer?.cornerRadius = Theme.cardRadius
        scroll.hasVerticalScroller = true
        filter.placeholderString = "Find a key or an action"
        filter.delegate = self
        change.isEnabled = false
        change.bezelStyle = .rounded
        let note = NSTextField(labelWithString: "Keys act on the film while the editor is in front and you are not typing.")
        note.textColor = Theme.quiet
        note.font = .systemFont(ofSize: 11)
        let bar = NSStackView(views: [note, NSView(), change])
        let stack = NSStackView(views: [filter, scroll, bar])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        for v in [filter, scroll, bar] as [NSView] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true }
        w.contentView = stack
        WindowState.attach(w, name: "Shortcuts", directory: app.runtime.editor.settings.directory)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What a binding does, for a list: one without words of its own is a custom action.
    static func describe(_ b: Keymap.Binding, entries: [NSMenuItem]) -> String { words(b, entries: entries) ?? "Custom action" }

    /// The tool and its arguments as they are written, for who asked for that.
    static func written(_ b: Keymap.Binding) -> String { b.tool + (b.args.map { "  " + SettingsWindow.text($0) } ?? "") }

    /// What a binding does, in words: the menu title of the same tool and
    /// arguments, or nil when it has none.
    static func words(_ b: Keymap.Binding, entries: [NSMenuItem]) -> String? {
        for i in entries {
            guard let e = i.representedObject as? AppDelegate.Entry, e.tool == b.tool,
                  (e.args ?? .object([:])) == (b.args ?? .object([:])) else { continue }
            return e.title
        }
        if b.tool == "player.jump", let to = b.args?["to"]?.stringValue {
            return ["previousEdge": "Previous edit (start of the clip)", "nextEdge": "Next edit (end of the clip)", "start": "Go to start", "end": "Go to end"][to]
        }
        if b.tool == "player.step", let f = b.args?["frames"]?.doubleValue {
            // A saved file can hold any number.
            return "\(f < 0 ? "Back" : "Forward") \(SettingsWindow.text(.number(abs(f)))) frame\(abs(f) == 1 ? "" : "s")"
        }
        if b.tool == "ui.zoom", let to = b.args?["to"]?.stringValue { return ["in": "Zoom in", "out": "Zoom out", "fit": "Zoom to fit"][to] }
        guard (b.args ?? .object([:])) == .object([:]) else { return nil }
        return ["ui.copy": "Copy", "ui.paste": "Paste at the playhead", "ui.landing": "Switch Between Make Room and Overwrite"][b.tool]
    }

    static func keyName(_ key: String) -> String { spelled(AppDelegate.glyphs(key)) }

    private static func spelled(_ key: String) -> String {
        key.replacingOccurrences(of: "⇞", with: "Page Up").replacingOccurrences(of: "⇟", with: "Page Down")
            .replacingOccurrences(of: "↩", with: "Return").replacingOccurrences(of: "⌦", with: "Forward Delete")
            .replacingOccurrences(of: "⌫", with: "Delete")
    }

    static func group(_ tool: String) -> String {
        if ["ui.fullPicture", "ui.loop", "ui.followPlayhead"].contains(tool) { return "Playback" }
        if ["ui.landing", "ui.snap", "ui.tool", "ui.split", "ui.mark", "ui.follow", "ui.deleteRange", "ui.comment", "ui.zoom"].contains(tool) { return "Timeline" }
        if ["ui.copyGrade", "ui.pasteGrade"].contains(tool) { return "Color" }
        if ["ui.copy", "ui.paste", "ui.duplicate", "ui.nudge"].contains(tool) { return "Clips" }
        if tool == "ui.addCard" || tool == "ui.moveCard" { return "Plan" }
        if tool == "ui.place" { return "Places" }
        return switch tool.split(separator: ".").first.map(String.init) ?? "" {
        case "player": "Playback"
        case "history": "Edit"
        case "ui": "Selection"
        case "marker", "timeline": "Timeline"
        default: "Clips"
        }
    }

    /// What the keys do together with the mouse on the timeline.
    static let mouse: [(group: String, key: String, action: String)] = [
        ("Drag", "Box: select what it touches"), ("⇧ Drag", "Box: add or take out"), ("⌥ Drag", "Drag a copy of a clip"),
        ("Drag, then ⌥", "Cut in exactly at the mouse"), ("⌘ Drag", "Overwrite, or make room, for this one"), ("⌃ Drag", "Move without catching on edges"),
        ("⌥⌘ Drag", "Slip: other footage, same place"), ("⇧⌘ Drag", "Slide: between its neighbors"),
        ("⌥ Drag edge", "Trim the other way"), ("⌘ Drag edge", "Move the cut between two clips"), ("⌥ Drag ruler", "Mark a range"),
        ("Drag a mark", "Move the in or out mark"), ("Drag a name", "Put the track elsewhere"), ("Drag under it", "Make the track taller; double-click resets"),
        ("⌥ Scroll names", "Make all tracks taller"), ("Double-click", "Volume line: as recorded"), ("⇧ Click", "Blade: cut every track"), ("Hold B", "Blade until you let go"),
        ("Click a gap", "Delete then closes it"), ("Tab in a drag", "Plan shot: its next take"),
    ].map { (group: "Mouse", key: $0.0, action: $0.1) }

    /// What is held in the Color place, where no command runs.
    static let color: [(group: String, key: String, action: String)] = [("Color", "Hold \\", "See the original while it is held"),
                                                                        ("Color", "⌘ Click, ⇧ Click", "Pick several clips in the strip")]

    func reload() {
        guard let app else { return }
        let order = ["Places", "Playback", "Timeline", "Clips", "Color", "Selection", "Edit"]
        let bindings = app.runtime.keymap.current.working
        var out: [(row: (group: String, key: String, action: String), binding: Keymap.Binding?)] = Self.color.map { ($0, nil) } + bindings.map { b in
            (row: (group: Self.group(b.tool), key: AppDelegate.glyphs(b.key), action: Self.describe(b, entries: app.entries)), binding: b)
        }
        // By name, and the places in the order of the rail, which is that of their keys.
        func rank(_ r: (group: String, key: String, action: String)) -> (Int, String) { (order.firstIndex(of: r.group) ?? 9, r.group == "Places" ? r.key : r.action) }
        out.sort { rank($0.row) < rank($1.row) }
        let boundItems = Set(app.entries.map(ObjectIdentifier.init))
        var menuKeys: [(String, String, String)] = []
        func collectMenuKeys(_ menu: NSMenu, prefix: String) {
            for i in menu.items {
                // macOS adds items of its own, some of them hidden twins.
                if i.isHidden { continue }
                if let sub = i.submenu {
                    collectMenuKeys(sub, prefix: "\(prefix) › \(i.title)")
                    continue
                }
                guard !boundItems.contains(ObjectIdentifier(i)),
                      let glyphs = KeyChord.glyphs(of: i) else { continue }
                menuKeys.append(("Menus", glyphs, "\(prefix) › \(i.title)"))
            }
        }
        for top in NSApp.mainMenu?.items ?? [] {
            if let sub = top.submenu { collectMenuKeys(sub, prefix: top.title) }
        }
        rows = out.map(\.row) + Self.mouse + menuKeys.map { (group: $0.0, key: $0.1, action: $0.2) }
        actions = []
        for (i, row) in rows.enumerated() {
            let b = i < out.count ? out[i].binding : nil
            let key = Self.spelled(row.key)
            if let b, let index = actions.firstIndex(where: { $0.bindings.first?.tool == b.tool && $0.bindings.first?.args == b.args }) {
                actions[index].keys.append(key)
                actions[index].bindings.append(b)
            } else {
                actions.append(Action(group: row.group, title: row.action, keys: [key], bindings: b.map { [$0] } ?? []))
            }
        }
        applyFilter()
    }

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    /// Return in the search field goes on to what was found, and Esc back to everything, as in Settings › Keys.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        let leaves = command == #selector(NSResponder.cancelOperation(_:))
        guard leaves || command == #selector(NSResponder.insertNewline(_:)) else { return false }
        if leaves { filter.clearSearch() }
        if table.selectedRow < 0, !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        window?.makeFirstResponder(table)
        return true
    }

    func applyFilter() {
        let q = filter.stringValue.lowercased()
        table.deselectAll(nil)
        shown = actions.filter { row in
            q.isEmpty || ([row.title, row.group] + row.keys + row.bindings.map(\.key)).contains { $0.lowercased().contains(q) }
        }
        table.reloadData()
        change.isEnabled = false
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        change.isEnabled = shown.indices.contains(table.selectedRow) && !shown[table.selectedRow].bindings.isEmpty
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { QuietRow() }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let r = shown[row]
        let f: NSTextField
        switch col?.identifier.rawValue {
        case "group":
            f = NSTextField(labelWithString: row > 0 && shown[row - 1].group == r.group ? "" : r.group)
            f.font = Theme.font(12, .semibold)
            f.textColor = Theme.quiet
        case "key":
            let stack = NSStackView()
            stack.spacing = 5
            stack.setViews(r.keys.map(Keycap.init), in: .leading)
            stack.toolTip = r.keys.joined(separator: " or ")
            return stack
        default:
            f = NSTextField(labelWithString: r.title)
        }
        f.lineBreakMode = .byTruncatingTail
        f.toolTip = f.stringValue
        let cell = NSView()
        f.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(f)
        NSLayoutConstraint.activate([
            f.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            f.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            f.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
        ])
        return cell
    }

    @objc private func changeKeys() {
        guard change.isEnabled, shown.indices.contains(table.selectedRow) else { return }
        let row = shown[table.selectedRow], q = filter.stringValue.lowercased()
        guard let b = row.bindings.first(where: { $0.key.contains(q) || Self.keyName($0.key).lowercased().contains(q) }) ?? row.bindings.first else { return }
        app?.showSettings(nil)
        app?.settingsWindow?.showKeys(select: b.key)
    }
}
