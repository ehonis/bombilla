import AppKit
import EditorCore
import EditorKit

/// Bombilla › Settings (⌘,): General has every user setting with the control
/// its kind asks for, Keys the key bindings. Both write what settings.set and
/// keymap.set write for an agent.
@MainActor
final class SettingsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    weak var mainWindow: MainWindowController?

    let tabs = SoftTabs(labels: ["General", "Keys"], trackingMode: .selectOne, target: nil, action: nil)
    private let general = NSView(), keys = NSView()

    let list = SettingList()
    let filter: NSSearchField = SoftSearchField()
    private let noSettings = NSTextField(labelWithString: "No matching settings.")
    private(set) var leaves: [(key: String, value: JSONValue)] = []
    private lazy var paths = Toggle(checkboxWithTitle: "Advanced", target: self, action: #selector(applyFilter))

    let keysTable = KeysTable()
    let keyFilter: NSSearchField = SoftSearchField()
    private let empty = NSTextField(labelWithString: "")
    private lazy var change = SoftButton(title: "Change key…", target: self, action: #selector(changeKey))
    private lazy var add = SoftButton(title: "Add…", target: self, action: #selector(addBinding))
    private lazy var remove = SoftButton(title: "Remove", target: self, action: #selector(removeBinding))
    private lazy var reset = SoftButton(title: "Restore defaults", target: self, action: #selector(resetKeys))
    private lazy var details = Toggle(checkboxWithTitle: "Advanced", target: self, action: #selector(filterKeys))
    /// What the list shows. An action that lost its key stands there with an empty one.
    private(set) var visible: [Keymap.Binding] = []
    private(set) var bindings: [Keymap.Binding] = []
    /// Stands in the key's place while a new one is waited for.
    let recorder = KeyRecorder()
    private(set) var changing: Keymap.Binding?
    private(set) var adding: AddKeySheet?
    private var focus: NSKeyValueObservation?
    private var follow: Task<Void, Never>?
    /// Why a value was refused, by the setting's path: rows come and go with a search.
    private var refusals: [String: (why: String, over: JSONValue)] = [:]
    /// The list changed while someone typed in it; it is drawn again when they are done.
    private var late = false

    init(mainWindow: MainWindowController) {
        self.mainWindow = mainWindow
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Settings"
        w.contentMinSize = NSSize(width: 600, height: 360)
        Theme.dress(w)
        super.init(window: w)

        let content = NSView()
        tabs.tray = Theme.pane
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(pickTab)
        tabs.setAccessibilityLabel("Settings")
        for v in [tabs, general, keys] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: content.topAnchor, constant: 12), tabs.centerXAnchor.constraint(equalTo: content.centerXAnchor),
        ] + [general, keys].flatMap { [
            $0.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 12), $0.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            $0.leadingAnchor.constraint(equalTo: content.leadingAnchor), $0.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ] })

        // General
        filter.placeholderString = "Find a setting"
        filter.delegate = self
        paths.toolTip = "Also show lists, raw values and the key each setting has for agents"
        lay(out: general, filter, list, NSStackView(views: [NSView(), paths]), noSettings)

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
        keysTable.onReturn = { [weak self] in self?.changeKey() }
        keysTable.tableColumns[1].resizingMask = .autoresizingMask
        keysTable.setAccessibilityLabel("Key bindings")
        keysTable.headerView = nil
        keysTable.rowHeight = 30
        Theme.dress(keysTable)
        keysTable.addSubview(recorder)
        recorder.isHidden = true
        // Rows that are drawn again come after it, and putting it in again would take its keyboard.
        recorder.wantsLayer = true
        recorder.layer?.zPosition = 1
        recorder.onKey = { [weak self] key in self?.recorded(key) }
        recorder.onCancel = { [weak self] in self?.stopChanging() }
        keyFilter.placeholderString = "Find a key or an action"
        keyFilter.delegate = self
        lay(out: keys, keyFilter, keysTable, NSStackView(views: [change, add, remove, NSView(), details, reset]), empty)
        updateActions()

        w.contentView = content
        w.autorecalculatesKeyViewLoop = true
        show(keys: false)
        // Tab reaches controls that are scrolled out of sight.
        focus = w.observe(\.firstResponder) { [weak self] w, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.late { DispatchQueue.main.async { if self.late { self.draw(now: false) } } }
                guard let view = (w.firstResponder as? NSTextView)?.delegate as? NSView ?? w.firstResponder as? NSView,
                      let row = sequence(first: view, next: \.superview).first(where: { $0 is SettingRow }), row.isDescendant(of: self.list) else { return }
                row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -8))
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cameForward), name: NSWindow.didBecomeKeyNotification, object: w)
        // An agent sets them too, also while this window is open.
        let changes = mainWindow.runtime.editor.settings.changes()
        follow = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                if self.window?.isVisible == true { self.reloadSettings() }
            }
        }
        WindowState.attach(w, name: "Settings", directory: mainWindow.runtime.editor.settings.directory)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A page: what to look for, the list, and a bar under it.
    private func lay(out page: NSView, _ search: NSSearchField, _ body: NSView, _ bar: NSStackView, _ none: NSTextField) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = body
        if body === list {
            body.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                body.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), body.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                body.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            ])
        } else {
            scroll.wantsLayer = true
            scroll.layer?.cornerRadius = Theme.cardRadius
            scroll.layer?.masksToBounds = true
        }
        none.textColor = Theme.quiet
        for view in [search, scroll, bar, none] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(view)
        }
        for view in [search, scroll, bar] as [NSView] {
            view.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 14).isActive = true
            view.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -14).isActive = true
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: page.topAnchor),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            bar.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            bar.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -14),
            none.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), none.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    var showsKeys: Bool { tabs.selectedSegment == 1 }
    /// The search field of the page in front.
    var search: NSSearchField { showsKeys ? keyFilter : filter }

    func show(keys on: Bool) {
        if !on { recorder.cancel() }
        tabs.selectedSegment = on ? 1 : 0
        (general.isHidden, keys.isHidden) = (on, !on)
    }

    @objc private func pickTab() { show(keys: showsKeys) }

    /// Brings the Keys tab to the front.
    func showKeys(select key: String? = nil) {
        show(keys: true)
        if let key {
            keyFilter.stringValue = ""
            filterKeys()
            select { $0.key == key }
        }
    }

    private func select(_ which: (Keymap.Binding) -> Bool) {
        if !visible.contains(where: which), !keyFilter.stringValue.isEmpty {
            keyFilter.stringValue = ""
            filterKeys()
        }
        guard let i = visible.firstIndex(where: which) else { return }
        window?.layoutIfNeeded()
        keysTable.selectRowIndexes([i], byExtendingSelection: false)
        keysTable.scrollRowToVisible(i)
        window?.makeFirstResponder(keysTable)
    }

    func reload() {
        reloadKeys()
        reloadSettings()
    }

    deinit { follow?.cancel() }

    /// An agent may have set something while the window was closed.
    @objc private func cameForward() { reloadSettings() }

    private func reloadSettings() {
        guard let tree = try? mainWindow?.runtime.editor.settings.publicJSON() else { return }
        var out: [(key: String, value: JSONValue)] = []
        func walk(_ v: JSONValue, _ path: String) {
            if case .object(let o) = v, !o.isEmpty {
                for k in o.keys.sorted() { walk(o[k]!, path.isEmpty ? k : "\(path).\(k)") }
            } else {
                out.append((path, v))
            }
        }
        walk(tree, "")
        leaves = out
        draw(now: false)
    }

    private var typesInList: Bool {
        ((window?.firstResponder as? NSTextView)?.delegate as? NSView)?.isDescendant(of: list) == true
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSSearchField === keyFilter { filterKeys() } else { applyFilter() }
    }

    /// Return in the search field goes on to what was found, and Esc back to everything.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        let leaves = command == #selector(NSResponder.cancelOperation(_:))
        guard leaves || command == #selector(NSResponder.insertNewline(_:)) else { return false }
        if leaves { (control as? NSSearchField)?.clearSearch() }
        if control === keyFilter {
            if keysTable.selectedRow < 0, !visible.isEmpty { keysTable.selectRowIndexes([0], byExtendingSelection: false) }
            window?.makeFirstResponder(keysTable)
        } else {
            window?.makeFirstResponder(nil)
        }
        return true
    }

    // MARK: settings

    private var drawn: [String] = []

    @objc func applyFilter() { draw(now: true) }

    /// Shows the settings as they are. Other rows than now, for a setting that came or
    /// went, would take the field away from someone who types in one: unless `now` they wait.
    private func draw(now: Bool) {
        guard let settings = mainWindow?.runtime.editor.settings else { return }
        let q = filter.stringValue.lowercased(), advanced = paths.state == .on
        let kinds = settings.current.kinds()
        let found = leaves.map { (path: $0.key, value: $0.value, name: SettingName($0.key), kind: kinds[$0.key] ?? .json) }.filter { item in
            guard q.isEmpty || "\(item.path) \(item.name.group) \(item.name.label)".lowercased().contains(q) else { return false }
            return advanced || item.kind != .json && !UserSettings.remembered.contains { item.path == $0 || item.path.hasPrefix($0 + ".") }
        }
        noSettings.isHidden = !found.isEmpty
        // The rows that stand already keep their place, their keyboard and their refusal.
        let wanted = found.map(\.path) + [advanced ? "advanced" : ""]
        late = wanted != drawn && !now && typesInList
        if wanted != drawn, !late {
            drawn = wanted
            var groups: [(title: String, rows: [SettingRow])] = []
            let ordered = found.enumerated().sorted { a, b in
                let (x, y) = (a.element.name.place, b.element.name.place)
                return x == y ? a.offset < b.offset : x < y
            }
            for item in ordered.map(\.element) {
                let row = SettingRow(path: item.path, name: item.name, kind: item.kind, advanced: advanced,
                                     save: { [weak self] in self?.save(item.path, $0) }, edit: { [weak self] in self?.editJSON($0) })
                // Said about the value that stood there; another one came in its place meanwhile.
                if let said = refusals[item.path], said.over == item.value { row.refuse(said.why, again: true) }
                row.onRefusal = { [weak self, weak row] why in self?.refusals[item.path] = why.flatMap { w in row.map { (w, $0.value) } } }
                if groups.last?.title != item.name.group { groups.append((item.name.group, [])) }
                groups[groups.count - 1].rows.append(row)
            }
            list.fill(groups)
        }
        let values = Dictionary(uniqueKeysWithValues: leaves.map { ($0.key, $0.value) })
        for row in list.rows { if let v = values[row.path] { row.show(v) } }
    }

    private func save(_ key: String, _ value: JSONValue) -> String? {
        do {
            try mainWindow?.runtime.editor.settings.set(key: key, value: value)
            mainWindow?.refreshStatus()
            reloadSettings()
            return nil
        } catch {
            // The row says which setting it is.
            let said = PlainWords.message(error), prefix = key + ": "
            return mainWindow?.plain("settings.set", said.hasPrefix(prefix) ? String(said.dropFirst(prefix.count)) : said).text ?? PlainWords.sentence(said)
        }
    }

    /// Lists have no control of their own.
    private func editJSON(_ row: SettingRow) {
        Task {
            guard let input = await Sheets.askText("Change \(SettingName(row.path).label)", info: "Written as JSON.", value: row.json, on: window) else { return }
            guard let v = try? JSONValue.parse(Data(input.utf8)) else { return row.refuse("That was not JSON, so nothing was changed") }
            row.set(v)
        }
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

    // MARK: the list of keys

    private func actionName(_ b: Keymap.Binding) -> String {
        let entries = (NSApp.delegate as? AppDelegate)?.entries ?? []
        return ShortcutsWindow.words(b, entries: entries) ?? (details.state == .on ? ShortcutsWindow.written(b) : ShortcutsWindow.describe(b, entries: entries))
    }

    /// Refresh only the list. The search field, the recorder or a sheet may have the keyboard.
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

    /// The bindings, and where the defaults have them the actions that lost their last key.
    private var rows: [Keymap.Binding] {
        var out = bindings
        for (i, b) in Keymap.capcut.bindings.enumerated() where !out.contains(where: { $0.tool == b.tool && $0.args == b.args }) {
            let before = Keymap.capcut.bindings[..<i].last { d in out.contains { $0.tool == d.tool && $0.args == d.args } }
            let at = before.flatMap { d in out.lastIndex { $0.tool == d.tool && $0.args == d.args } }.map { $0 + 1 } ?? 0
            out.insert(.init("", b.tool, b.args), at: at)
        }
        return out
    }

    @objc func filterKeys() {
        let q = keyFilter.stringValue.lowercased()
        keysTable.deselectAll(nil)
        visible = rows.filter { b in
            q.isEmpty || "\(b.key) \(ShortcutsWindow.keyName(b.key)) \(actionName(b)) \(details.state == .on ? b.tool : "") \(ShortcutsWindow.group(b.tool))".lowercased().contains(q)
        }
        empty.stringValue = bindings.isEmpty ? "No keys yet. Add one or restore defaults." : "No matching keys."
        empty.isHidden = !visible.isEmpty
        keysTable.reloadData()
        placeRecorder()
        updateActions()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateActions() }

    private func updateActions() {
        change.isEnabled = pickedBinding != nil
        remove.isEnabled = pickedBinding?.key.isEmpty == false
        reset.isEnabled = changedKeys > 0
    }

    private var changedKeys: Int {
        let defaults = Keymap.capcut.bindings
        var added = bindings.filter { !defaults.contains($0) }
        let removed = defaults.filter { !bindings.contains($0) }
        var changed = Set((added + removed).map(\.key))
        // A shortcut moved to a free key is one change. Each new key makes up for one old one.
        for old in removed where !bindings.contains(where: { $0.key == old.key }) {
            guard let i = added.firstIndex(where: { $0.tool == old.tool && $0.args == old.args }) else { continue }
            added.remove(at: i)
            changed.remove(old.key)
        }
        return changed.count
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { QuietRow() }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let b = visible[row], cell = NSTableCellView()
        let view: NSView
        if col?.identifier.rawValue == "key", !b.key.isEmpty {
            view = Keycap(ShortcutsWindow.keyName(b.key))
        } else {
            let words = switch col?.identifier.rawValue {
            case "key": "No key"
            case "group": ShortcutsWindow.group(b.tool)
            default: details.state == .on ? ShortcutsWindow.written(b) : actionName(b)
            }
            let f = NSTextField(labelWithString: words)
            f.lineBreakMode = .byTruncatingTail
            f.toolTip = f.stringValue
            if b.key.isEmpty { f.textColor = Theme.quiet }
            f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view = f
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerYAnchor.constraint(equalTo: cell.centerYAnchor), view.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            view.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
        ])
        return cell
    }

    var pickedBinding: Keymap.Binding? {
        let i = keysTable.selectedRow
        return visible.indices.contains(i) ? visible[i] : nil
    }

    // MARK: changing keys

    @objc private func changeKey() {
        guard let b = pickedBinding else { return }
        recorder.cancel()
        changing = b
        recorder.key = b.key.isEmpty ? nil : b.key
        placeRecorder()
        keysTable.scrollRowToVisible(keysTable.selectedRow)
        recorder.listen()
    }

    /// Keeps the recorder on its row; one that is gone has nothing to change.
    private func placeRecorder() {
        guard let changing else { recorder.isHidden = true; return }
        guard let row = visible.firstIndex(of: changing) else { return recorder.cancel() }
        let cell = keysTable.frameOfCell(atColumn: 0, row: row)
        recorder.frame = NSRect(x: cell.minX - 2, y: cell.midY - 12, width: max(118, min(cell.width, 130)), height: 24)
        recorder.isHidden = false
    }

    private func stopChanging() {
        changing = nil
        // Before it is hidden: the window would take the keyboard from it.
        if window?.firstResponder === recorder { window?.makeFirstResponder(keysTable) }
        recorder.isHidden = true
    }

    private func recorded(_ key: String) {
        guard let b = changing else { return }
        stopChanging()
        window?.makeFirstResponder(keysTable)
        guard key != Keymap.normalize(b.key) else { return }
        Task { await give(b, key) }
    }

    @objc private func addBinding() {
        guard let window, window.attachedSheet == nil, let app = NSApp.delegate as? AppDelegate else { return }
        recorder.cancel()
        let sheet = AddKeySheet(app: app, advanced: details.state == .on)
        adding = sheet
        Task {
            let chosen = await sheet.ask(on: window)
            if adding === sheet { adding = nil }
            if let chosen { await give(.init("", chosen.tool, chosen.args), chosen.key) }
        }
    }

    @objc private func removeBinding() {
        guard let b = pickedBinding, !b.key.isEmpty else { return }
        // The button goes off with the row, and a Space still held must not land in the search field.
        window?.makeFirstResponder(keysTable)
        Task { await give(b, nil) }
    }

    /// Gives an action a key in place of the one it has (none: an empty one), or takes that away.
    private func give(_ binding: Keymap.Binding, _ key: String?) async {
        guard let store = mainWindow?.runtime.keymap, let window else { return }
        do {
            let more = binding.key.isEmpty
            let taken = more ? try store.current.holders(of: key ?? "", for: binding) : try store.current.displaced(by: binding, at: key)
            // Its own action on that key loses nothing, and a name is said once.
            var names: [String] = []
            for b in taken where b.tool != binding.tool || b.args != binding.args {
                let name = actionName(b)
                if !names.contains(name) { names.append(name) }
            }
            if let key, !names.isEmpty {
                let name = ShortcutsWindow.keyName(Keymap.normalize(key))
                guard await Sheets.sure("Use \(name) for \(actionName(binding))?", "\(names.joined(separator: ", ")) will lose \(name).", "Use \(name)", on: window) else { return }
            }
            if more { try store.add(.init(key ?? "", binding.tool, binding.args), displacing: taken) }
            else { try store.replace(binding, with: key, displacing: taken) }
            reloadKeys()
            if let key { select { $0.key == Keymap.normalize(key) && $0.tool == binding.tool && $0.args == binding.args } }
        } catch {
            await showKeyError(error)
            reloadKeys()
        }
    }

    private func showKeyError(_ error: Error) async {
        let alert = NSAlert()
        alert.messageText = "Shortcuts unchanged"
        alert.informativeText = mainWindow?.plain("keymap.set", error).text ?? PlainWords.sentence(error)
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

/// A list of keys or actions: Return changes the one that is chosen.
final class KeysTable: NSTableView {
    var onReturn: (() -> Void)?

    /// Tab comes to a list nobody has picked anything in: its first row then shows where the keyboard is.
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, selectedRow < 0, numberOfRows > 0, NSApp.currentEvent?.type == .keyDown { selectRowIndexes([0], byExtendingSelection: false) }
        return ok
    }

    override func keyDown(with e: NSEvent) {
        if let onReturn, [36, 76].contains(e.keyCode), selectedRow >= 0 { onReturn() } else { super.keyDown(with: e) }
    }
}
