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
    private lazy var reset = SoftButton(title: "Restore defaults", target: self, action: #selector(resetKeys))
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
        reloadKeys()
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

    /// Refresh only the list. The search field or a sheet may have the keyboard.
    func reloadKeys() {
        guard let latest = mainWindow?.runtime.keymap.current.bindings, latest != bindings || bindings.isEmpty else { return }
        let selected = pickedBinding, origin = keysTable.visibleRect.origin
        bindings = latest
        filterKeys()
        if let selected, let index = visible.firstIndex(of: selected) {
            keysTable.selectRowIndexes([index], byExtendingSelection: false)
        }
        keysTable.scroll(origin)
        updateActions()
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
        reset.isEnabled = changedKeys > 0
    }

    private var changedKeys: Int {
        let defaults = Keymap.capcut.bindings
        let added = bindings.filter { !defaults.contains($0) }
        let removed = defaults.filter { !bindings.contains($0) }
        var changed = Set((added + removed).map(\.key))
        // A shortcut moved to a free key is one change.
        for old in removed where !bindings.contains(where: { $0.key == old.key }) {
            if added.contains(where: { $0.tool == old.tool && $0.args == old.args }) { changed.remove(old.key) }
        }
        return changed.count
    }

    static func text(_ v: JSONValue) -> String {
        switch v {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): b ? "On" : "Off"
        case .null: "null"
        default: (try? String(decoding: v.data(), as: UTF8.self)) ?? ""
        }
    }

    // MARK: tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === settingsTable ? shown.count : visible.count }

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
                guard key == "key" else { return nil }
                f.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
                f.setAccessibilityLabel(item.label)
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
                case .string("makeRoom") where item.key == "timeline.landing": f.stringValue = "Make room"
                case .array(let values) where paths.state != .on && values.allSatisfy({ $0.stringValue != nil }):
                    f.stringValue = values.isEmpty ? "None" : values.map(Self.text).joined(separator: ", ")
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
            let hint = old.boolValue != nil ? "Enter On or Off." : "Use the same type of value as before."
            guard let input = await ask("Change \(label)", unit.isEmpty ? hint : "Enter a number in \(unit).", Self.text(old)) else { return }
            let value: JSONValue
            switch old {
            case .number:
                guard let n = Double(input.trimmingCharacters(in: .whitespaces)) else { mainWindow.show("\(key) needs a number"); return }
                value = .number(n)
            case .bool:
                switch input.lowercased().trimmingCharacters(in: .whitespaces) {
                case "true", "yes", "1", "on": value = .bool(true)
                case "false", "no", "0", "off": value = .bool(false)
                default: mainWindow.show("Enter On or Off for \(label)."); return
                }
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

    @objc private func changeKey() {
        guard let b = pickedBinding else { return }
        Task {
            guard let key = await ask("New key for \(actionName(b))", "For example cmd+b, q, shift+left, cmd+shift+z.", b.key)?.trimmingCharacters(in: .whitespaces),
                  !key.isEmpty, Keymap.normalize(key) != Keymap.normalize(b.key) else { return }
            await replace(b, with: key)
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
            var values: [String: JSONValue] = ["key": .string(key), "tool": .string(tool)]
            values["args"] = args
            await mainWindow?.runTool("keymap.set", .object(values))
            reloadKeys()
        }
    }

    @objc private func removeBinding() {
        guard let b = pickedBinding else { return }
        Task { await replace(b, with: nil) }
    }

    private func replace(_ binding: Keymap.Binding, with key: String?) async {
        guard let store = mainWindow?.runtime.keymap, let window else { return }
        do {
            let taken = try store.current.displaced(by: binding, at: key)
            if let key, !taken.isEmpty {
                let name = ShortcutsWindow.keyName(Keymap.normalize(key))
                let actions = taken.map(actionName).joined(separator: ", ")
                guard await Sheets.sure("Use \(name) for \(actionName(binding))?", "\(actions) will lose \(name).", "Use \(name)", on: window) else { return }
            }
            try store.replace(binding, with: key, displacing: taken)
        } catch { await showKeyError(error) }
        reloadKeys()
    }

    private func showKeyError(_ error: Error) async {
        let alert = NSAlert()
        alert.messageText = "Shortcuts unchanged"
        alert.informativeText = (error as? EditorError)?.message ?? error.localizedDescription
        alert.addButton(withTitle: "OK")
        _ = await Sheets.run(alert, on: window)
    }

    @objc private func resetKeys() {
        let count = changedKeys, shown = bindings
        guard count > 0, let window, window.attachedSheet == nil else { return }
        Task {
            let info = count == 1 ? "Your change to one key will be lost." : "Your changes to \(count) keys will be lost."
            guard await Sheets.sure("Restore the default keys?", info, "Restore Defaults", on: window) else { return }
            do { try mainWindow?.runtime.keymap.reset(ifUnchanged: shown) }
            catch { await showKeyError(error) }
            reloadKeys()
        }
    }
}
