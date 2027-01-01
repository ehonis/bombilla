import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// Bombilla › Settings (⌘,): every user setting as a searchable
/// list (double-click a value to change it, through settings.set), and the
/// key bindings (keymap.set, keymap.reset). Same tools an agent uses.
@MainActor
final class SettingsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    weak var mainWindow: MainWindowController?

    let settingsTable = NSTableView()
    let keysTable = NSTableView()
    let filter = NSSearchField()
    private(set) var leaves: [(key: String, value: JSONValue)] = []
    private var shown: [(key: String?, label: String, value: JSONValue, unit: String)] = []
    let keyFilter = NSSearchField()
    private let empty = NSTextField(labelWithString: "")
    private lazy var change = SoftButton(title: "Change key…", target: self, action: #selector(changeKey))
    private lazy var remove = SoftButton(title: "Remove", target: self, action: #selector(removeBinding))
    private lazy var paths = Toggle(checkboxWithTitle: "Advanced", target: self, action: #selector(applyFilter))
    private lazy var details = Toggle(checkboxWithTitle: "Advanced", target: self, action: #selector(filterKeys))
    private var visible: [Keymap.Binding] = []
    private(set) var bindings: [Keymap.Binding] = []

    init(mainWindow: MainWindowController) {
        self.mainWindow = mainWindow
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Settings"
        w.contentMinSize = NSSize(width: 600, height: 360)
        Theme.dress(w)
        super.init(window: w)

        let tabs = NSTabView(frame: w.contentLayoutRect)
        // Settings
        for (id, title, width) in [("key", "Setting", 300.0), ("value", "Value", 340.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            settingsTable.addTableColumn(c)
        }
        settingsTable.dataSource = self
        settingsTable.delegate = self
        settingsTable.target = self
        settingsTable.doubleAction = #selector(editSetting)
        filter.placeholderString = "Find a setting or path"
        filter.delegate = self
        let sNote = NSTextField(labelWithString: "Double-click a value to change it.")
        sNote.textColor = Theme.quiet
        let footer = NSStackView(views: [sNote, NSView(), paths])
        settingsTable.tableColumns.last?.resizingMask = .autoresizingMask
        addTab("Settings", to: tabs, filter, settingsTable, footer)

        // Keys
        for (id, title, width) in [("key", "Key", 142.0), ("action", "Action", 310.0), ("group", "Group", 125.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            keysTable.addTableColumn(c)
        }
        keysTable.dataSource = self
        keysTable.delegate = self
        keysTable.target = self
        keysTable.doubleAction = #selector(changeKey)
        keysTable.tableColumns[1].resizingMask = .autoresizingMask
        keysTable.setAccessibilityLabel("Key bindings")
        keyFilter.placeholderString = "Find a key or an action"
        keyFilter.delegate = self
        let add = SoftButton(title: "Add…", target: self, action: #selector(addBinding))
        let reset = SoftButton(title: "Restore defaults", target: self, action: #selector(resetKeys))
        let kBar = NSStackView(views: [change, add, remove, NSView(), details, reset])
        addTab("Keys", to: tabs, keyFilter, keysTable, kBar)
        updateActions()
        w.contentView = tabs
        WindowState.attach(w, name: "Settings", directory: mainWindow.runtime.editor.settings.directory)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A tab first shown after the window opens can give a stack only
    /// its fitting size. Reserve all space between search and footer for the list.
    private func addTab(_ title: String, to tabs: NSTabView, _ search: NSSearchField, _ table: NSTableView, _ bar: NSStackView) {
        let item = NSTabViewItem(identifier: title.lowercased())
        item.label = title
        let page = NSView(frame: tabs.contentRect)
        page.autoresizingMask = [.width, .height]
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        table.rowHeight = 26
        Theme.dress(table)
        for view in [search, scroll, bar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(view)
            view.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 14).isActive = true
            view.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -14).isActive = true
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: page.topAnchor, constant: 8),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            bar.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            bar.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -14),
        ])
        if table === keysTable {
            empty.textColor = Theme.quiet
            empty.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(empty)
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor).isActive = true
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor).isActive = true
        }
        item.view = page
        tabs.addTabViewItem(item)
    }

    /// Brings the Keys tab to the front.
    func showKeys(select key: String? = nil) {
        (window?.contentView as? NSTabView)?.selectTabViewItem(withIdentifier: "keys")
        if let key {
            keyFilter.stringValue = ""
            filterKeys()
            if let i = visible.firstIndex(where: { $0.key == key }) {
                window?.layoutIfNeeded()
                keysTable.selectRowIndexes([i], byExtendingSelection: false)
                keysTable.scrollRowToVisible(i)
                window?.makeFirstResponder(keysTable)
            }
        }
    }

    func reload() {
        guard let mainWindow else { return }
        // The same in-memory map as keymap.get, ready when the tab opens.
        bindings = mainWindow.runtime.keymap.current.bindings
        filterKeys()
        Task {
            if let s = await mainWindow.callTool("settings.get", .object([:])) {
                var out: [(String, JSONValue)] = []
                func walk(_ v: JSONValue, _ path: String) {
                    if case .object(let o) = v, !o.isEmpty {
                        for k in o.keys.sorted() { walk(o[k]!, path.isEmpty ? k : "\(path).\(k)") }
                    } else {
                        out.append((path, v))
                    }
                }
                walk(s, "")
                leaves = out.map { (key: $0.0, value: $0.1) }
                applyFilter()
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSSearchField === keyFilter { filterKeys() } else { applyFilter() }
    }

    @objc func applyFilter() {
        let q = filter.stringValue.lowercased()
        shown = []
        var last = ""
        let named = leaves.map { (path: $0.key, value: $0.value, name: SettingName($0.key)) }
        for (path, value, name) in named.sorted(by: { $0.name.group < $1.name.group }) {
            guard q.isEmpty || "\(path) \(name.group) \(name.label)".lowercased().contains(q) else { continue }
            if name.group != last {
                shown.append((nil, name.group, .null, ""))
                last = name.group
            }
            shown.append((path, paths.state == .on ? path : name.label, value, name.unit))
        }
        settingsTable.reloadData()
    }

    private func actionName(_ b: Keymap.Binding) -> String {
        ShortcutsWindow.describe(b, entries: (NSApp.delegate as? AppDelegate)?.entries ?? [])
    }

    @objc func filterKeys() {
        let q = keyFilter.stringValue.lowercased()
        keysTable.deselectAll(nil)
        visible = bindings.filter { b in
            q.isEmpty || "\(b.key) \(ShortcutsWindow.keyName(b.key)) \(actionName(b)) \(b.tool) \(ShortcutsWindow.group(b.tool))".lowercased().contains(q)
        }
        empty.stringValue = bindings.isEmpty ? "No keys yet. Add one or restore defaults." : "No matching keys."
        empty.isHidden = !visible.isEmpty
        keysTable.reloadData()
        updateActions()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateActions() }

    private func updateActions() {
        change.isEnabled = pickedBinding != nil
        remove.isEnabled = pickedBinding != nil
    }

    static func text(_ v: JSONValue) -> String {
        switch v {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): b ? "true" : "false"
        case .null: "null"
        default: (try? String(decoding: v.data(), as: UTF8.self)) ?? ""
        }
    }

    // MARK: tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === settingsTable ? shown.count : visible.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        tableView === settingsTable && shown[row].key == nil
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        tableView !== settingsTable || shown[row].key != nil
    }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let key = col?.identifier.rawValue
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        if tableView === settingsTable {
            let item = shown[row]
            if item.key == nil {
                f.stringValue = item.label
                f.font = Theme.font(15, .semibold)
                f.textColor = Theme.text
            } else if key == "key" {
                f.stringValue = item.label
                f.toolTip = item.key
            } else {
                switch item.value {
                case .bool(let on): f.stringValue = on ? "On" : "Off"
                case .number: f.stringValue = Self.text(item.value) + (item.unit.isEmpty ? "" : " " + item.unit)
                default: f.stringValue = Self.text(item.value)
                }
            }
        } else {
            let b = visible[row]
            switch key {
            case "key": f.stringValue = ShortcutsWindow.keyName(b.key)
            case "group": f.stringValue = ShortcutsWindow.group(b.tool)
            default: f.stringValue = details.state == .on ? b.tool + (b.args.map { "  " + Self.text($0) } ?? "") : actionName(b)
            }
        }
        if f.toolTip == nil { f.toolTip = f.stringValue }
        return f
    }

    // MARK: settings

    /// Asks for a text in a sheet on this window and returns it, or nil when cancelled.
    private func ask(_ title: String, _ info: String, _ value: String) async -> String? {
        await Sheets.askText(title, info: info, value: value, on: window)
    }

    @objc private func editSetting() {
        let i = settingsTable.clickedRow >= 0 ? settingsTable.clickedRow : settingsTable.selectedRow
        guard i >= 0, i < shown.count, let mainWindow else { return }
        guard let key = shown[i].key else { return }
        let old = shown[i].value, label = shown[i].label, unit = shown[i].unit
        Task {
            guard let input = await ask("Change \(label)", unit.isEmpty ? "Use the same type of value as before." : "Enter a number in \(unit).", Self.text(old)) else { return }
            let value: JSONValue
            switch old {
            case .number:
                guard let n = Double(input.trimmingCharacters(in: .whitespaces)) else { mainWindow.show("\(key) needs a number"); return }
                value = .number(n)
            case .bool: value = .bool(["true", "yes", "1", "on"].contains(input.lowercased().trimmingCharacters(in: .whitespaces)))
            case .string: value = .string(input)
            default:
                guard let v = try? JSONValue.parse(Data(input.utf8)) else { mainWindow.show("\(key) needs JSON"); return }
                value = v
            }
            await mainWindow.runTool("settings.set", .object(["key": .string(key), "value": value]))
            reload()
        }
    }

    // MARK: keys

    var pickedBinding: Keymap.Binding? {
        let i = keysTable.selectedRow
        return visible.indices.contains(i) ? visible[i] : nil
    }

    /// False when the key was refused.
    @discardableResult
    private func setBinding(_ key: String, _ tool: String?, _ args: JSONValue?) async -> Bool {
        var a: [String: JSONValue] = ["key": .string(key)]
        if let tool { a["tool"] = .string(tool) }
        if let args { a["args"] = args }
        return await mainWindow?.callTool("keymap.set", .object(a)) != nil
    }

    @objc private func changeKey() {
        guard let b = pickedBinding else { return }
        Task {
            guard let key = await ask("New key for \(actionName(b))", "For example cmd+b, q, shift+left, cmd+shift+z.", b.key)?.trimmingCharacters(in: .whitespaces),
                  !key.isEmpty, Keymap.normalize(key) != Keymap.normalize(b.key) else { return }
            // A refused key leaves the one it had.
            if await setBinding(key, b.tool, b.args) { await setBinding(b.key, nil, nil) }
            reload()
            (NSApp.delegate as? AppDelegate)?.refreshMenuKeys()
        }
    }

    @objc private func addBinding() {
        Task {
            guard let key = await ask("Key", "For example ctrl+m or shift+s.", "")?.trimmingCharacters(in: .whitespaces), !key.isEmpty,
                  let tool = await ask("Tool for \(key)", "A tool name, for example timeline.split or clip.setSpeed.", "")?.trimmingCharacters(in: .whitespaces), !tool.isEmpty,
                  let argsText = await ask("Arguments", "JSON object, may use $playhead, $selection, $selectedTracks, $copied, $all. Leave empty for none.", "")
            else { return }
            var args: JSONValue?
            if !argsText.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let v = try? JSONValue.parse(Data(argsText.utf8)) else { mainWindow?.show("the arguments are not JSON"); return }
                args = v
            }
            await setBinding(key, tool, args)
            reload()
            (NSApp.delegate as? AppDelegate)?.refreshMenuKeys()
        }
    }

    @objc private func removeBinding() {
        guard let b = pickedBinding else { return }
        Task {
            await setBinding(b.key, nil, nil)
            reload()
            (NSApp.delegate as? AppDelegate)?.refreshMenuKeys()
        }
    }

    @objc private func resetKeys() {
        Task {
            await mainWindow?.runTool("keymap.reset", .object([:]))
            reload()
            (NSApp.delegate as? AppDelegate)?.refreshMenuKeys()
        }
    }
}
