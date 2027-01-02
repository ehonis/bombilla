import AppKit
import EditorCore
import EditorKit

/// Settings › Keys › Add…: an action from a list that can be searched, and a
/// key that is pressed. With Advanced on also any tool with its arguments.
@MainActor
final class AddKeySheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    struct Action {
        let title: String, tool: String, args: JSONValue?
        var keys: [String]
    }

    private unowned let app: AppDelegate
    private let advanced: Bool
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
    let search: NSSearchField = SoftSearchField(), table = KeysTable(), recorder = KeyRecorder()
    let tool = SoftField(frame: .zero), arguments = SoftField(frame: .zero)
    let note = NSTextField(wrappingLabelWithString: "")
    private(set) lazy var add = SoftButton(title: "Add", target: self, action: #selector(finish))
    private lazy var cancel = SoftButton(title: "Cancel", target: self, action: #selector(leave))
    let all: [Action]
    private(set) var shown: [Action] = []

    init(app: AppDelegate, advanced: Bool) {
        (self.app, self.advanced) = (app, advanced)
        all = Self.actions(app, advanced: advanced)
        super.init()
        build()
        find()
    }

    /// What the menus can do and what has a key already, each once. An action
    /// without words of its own is a tool, and shows as one with Advanced on.
    static func actions(_ app: AppDelegate, advanced: Bool) -> [Action] {
        let bindings = app.runtime.keymap.current.working
        var out: [Action] = []
        func put(_ title: String, _ tool: String, _ args: JSONValue?) {
            guard !out.contains(where: { $0.tool == tool && $0.args == args }) else { return }
            out.append(Action(title: title, tool: tool, args: args, keys: bindings.filter { $0.tool == tool && $0.args == args }.map { ShortcutsWindow.keyName($0.key) }))
        }
        for item in app.entries {
            guard let e = item.representedObject as? AppDelegate.Entry else { continue }
            // "0.5×" alone says nothing; its menu is called Speed.
            let inside = item.menu.flatMap { m in m.supermenu === NSApp.mainMenu ? nil : m.title }
            put(inside.map { "\($0) \(e.title)" } ?? e.title, e.tool, e.args)
        }
        for b in bindings + Keymap.capcut.bindings where app.window.keyTool(b.tool) != nil {
            if let title = ShortcutsWindow.words(b, entries: app.entries) ?? (advanced ? ShortcutsWindow.written(b) : nil) { put(title, b.tool, b.args) }
        }
        return out.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func build() {
        Theme.dress(panel)
        panel.title = "Add a key"
        panel.backgroundColor = Theme.pane
        let title = NSTextField(labelWithString: "Add a key")
        title.font = Theme.heading
        search.placeholderString = "Find an action"
        search.delegate = self
        for (id, width) in [("action", 240.0), ("keys", 100.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.width = width
            table.addTableColumn(c)
        }
        table.tableColumns[0].resizingMask = .autoresizingMask
        Theme.dress(table)
        table.backgroundColor = Theme.ground
        table.headerView = nil
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Actions")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Theme.controlRadius
        scroll.layer?.masksToBounds = true
        recorder.onKey = { [weak self] _ in self?.check() }
        recorder.onCancel = { [weak self] in self?.check() }
        note.font = Theme.small
        note.textColor = Theme.quiet
        note.maximumNumberOfLines = 2
        add.look = .main
        add.keyEquivalent = "\r"
        tool.placeholderString = "clip.setSpeed"
        arguments.placeholderString = "{\"ids\": \"$selection\", \"speed\": 2}"
        arguments.toolTip = "JSON. May use $playhead, $selection, $selectedTracks, $copied and $all. Leave empty for none."
        for f in [tool, arguments] { f.delegate = self }

        func line(_ word: String, _ control: NSView) -> NSStackView {
            let label = NSTextField(labelWithString: word)
            label.textColor = Theme.quiet
            label.widthAnchor.constraint(equalToConstant: 76).isActive = true
            let row = NSStackView(views: [label, control])
            row.spacing = 8
            return row
        }
        let key = line("Key", recorder)
        let buttons = NSStackView(views: [NSView(), cancel, add])
        let more = advanced ? [line("Tool", tool), line("Arguments", arguments)] : []
        let stack = NSStackView(views: [title, search, scroll] + more + [key, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 16, right: 18)
        for v in [search, scroll, buttons, note] + more as [NSView] { v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true }
        // Two lines of room, so nothing moves when it has something to say.
        note.heightAnchor.constraint(equalToConstant: 28).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        panel.contentView = stack
        panel.setContentSize(NSSize(width: 440, height: advanced ? 540 : 480))
        panel.autorecalculatesKeyViewLoop = true
        panel.initialFirstResponder = search
    }

    // MARK: asking

    /// The chosen action and key, or nil when it was cancelled.
    func ask(on window: NSWindow) async -> Keymap.Binding? {
        let answer = await Sheets.escaping(panel, { [weak self] in self?.escape() }) { await window.beginSheet(panel) }
        recorder.cancel()
        return answer == .OK ? chosen : nil
    }

    /// Escape ends the wait for a key first, and then the sheet.
    private func escape() { if recorder.isListening { recorder.cancel() } else { leave() } }
    @objc private func leave() { panel.sheetParent?.endSheet(panel, returnCode: .cancel) }
    @objc private func finish() {
        check()
        if add.isEnabled { panel.sheetParent?.endSheet(panel, returnCode: .OK) }
    }

    private var picked: Action? { shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil }

    /// The tool and its arguments as they stand, or what is wrong with them.
    private var action: Result<(tool: String, args: JSONValue?), EditorError>? {
        guard advanced, !tool.stringValue.isEmpty else { return picked.map { .success(($0.tool, $0.args)) } }
        let name = tool.stringValue.trimmingCharacters(in: .whitespaces), text = arguments.stringValue.trimmingCharacters(in: .whitespaces)
        guard let known = app.window.keyTool(name) else {
            let all = Set((app.window.runtime.tools + app.window.uiTools).map(\.name))
            guard let real = Keymap.tool(name, among: all), all.contains(real) else { return .failure(.invalid("There is no tool \(name)")) }
            return .failure(.invalid("No key can run \(real)"))
        }
        if text.isEmpty { return .success((known.name, nil)) }
        guard let v = try? JSONValue.parse(Data(text.utf8)), case .object(let given) = v else { return .failure(.invalid("The arguments are not a JSON object")) }
        for p in known.parameters where given[p.name] != nil {
            // No placeholder stands for a count.
            guard case .integer = p.kind else { continue }
            do { _ = try Args(given).int(p.name) } catch { return .failure(.invalid(PlainWords.message(error))) }
        }
        return .success((known.name, v))
    }

    private var chosen: Keymap.Binding? {
        guard let key = recorder.key, case .success(let a) = action else { return nil }
        return .init(key, a.tool, a.args)
    }

    /// Says what a choice means before it is made, and lets Add work once it can.
    private func check() {
        var said = "", wrong = false
        if case .failure(let e) = action { (said, wrong) = (e.message, true) }
        if let b = chosen {
            do {
                let holders = try app.runtime.keymap.current.holders(of: b.key, for: b)
                if holders.contains(where: { $0.tool == b.tool && $0.args == b.args }) {
                    (said, wrong) = ("It has \(ShortcutsWindow.keyName(b.key)) already", true)
                } else if let h = holders.first {
                    said = "\(ShortcutsWindow.keyName(b.key)) is \(ShortcutsWindow.describe(h, entries: app.entries)) now"
                }
            } catch { (said, wrong) = (app.window.plain("keymap.set", error).text, true) }
        } else if let key = recorder.key, let item = Keymap.reserved[key] {
            (said, wrong) = ("That key stays with \(item). Choose another key", true)
        }
        note.stringValue = said
        note.textColor = wrong ? Theme.wrong : Theme.quiet
        add.isEnabled = chosen != nil && !wrong
    }

    // MARK: the list

    private func find() {
        let q = search.stringValue.lowercased()
        shown = all.filter { a in q.isEmpty || "\(a.title) \(a.keys.joined(separator: " ")) \(advanced ? a.tool : "")".lowercased().contains(q) }
        table.reloadData()
        // What was found is one Return away.
        if !q.isEmpty, !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) } else { table.deselectAll(nil) }
        check()
    }

    func controlTextDidChange(_ n: Notification) { if n.object as? NSSearchField === search { find() } else { check() } }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === search, !shown.isEmpty else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let next = table.selectedRow + (command == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            table.selectRowIndexes([min(shown.count - 1, max(0, next))], byExtendingSelection: false)
            table.scrollRowToVisible(table.selectedRow)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if add.isEnabled { finish() } else if picked != nil { recorder.listen() }
            return true
        default: return false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { QuietRow() }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let a = shown[row], keys = col?.identifier.rawValue == "keys"
        let f = NSTextField(labelWithString: keys ? a.keys.joined(separator: "  ") : a.title)
        f.lineBreakMode = .byTruncatingTail
        f.alignment = keys ? .right : .left
        f.textColor = keys ? Theme.quiet : Theme.text
        f.toolTip = f.stringValue
        let cell = NSTableCellView()
        f.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(f)
        NSLayoutConstraint.activate([f.centerYAnchor.constraint(equalTo: cell.centerYAnchor), f.leadingAnchor.constraint(equalTo: cell.leadingAnchor), f.trailingAnchor.constraint(equalTo: cell.trailingAnchor)])
        return cell
    }

    func tableViewSelectionDidChange(_ n: Notification) {
        if advanced, let a = picked {
            tool.stringValue = a.tool
            arguments.stringValue = a.args.map(SettingsWindow.text) ?? ""
        }
        check()
    }
}

extension MainWindowController {
    /// The tool a key may run under this name, as `keymap.set` takes it and here.
    func keyTool(_ written: String) -> Tool? {
        guard let name = Keymap.tool(written, among: runtime.keyTools) else { return nil }
        return runtime.tool(name) ?? uiTools.first { $0.name == name }
    }

    static let noKey = "This action can’t have a key"

    /// Runs what a key is bound to, from wherever it is asked. A keymap written by hand
    /// can name any tool; the rule that Add and `keymap.set` follow holds here too.
    func runKey(_ b: Keymap.Binding) {
        guard let tool = keyTool(b.tool) else { return show(Self.noKey) }
        runBinding(tool: tool.name, args: b.args)
    }
}
