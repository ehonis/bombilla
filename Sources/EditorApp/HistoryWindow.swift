import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// Edit › History: every change since the project was opened, newest first.
/// "Go back to here" undoes changes until the project is as it was then
/// (history.revertTo); redo still brings them back.
@MainActor
final class HistoryWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    weak var mainWindow: MainWindowController?
    private let table = NSTableView()
    private(set) var rows: [(revision: Int, op: String, at: String, who: String, commands: String)] = []

    init(mainWindow: MainWindowController) {
        self.mainWindow = mainWindow
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled, .closable, .resizable],
                        backing: .buffered, defer: false)
        w.title = "History"
        Theme.dress(w)
        w.isFloatingPanel = false
        w.hidesOnDeactivate = false
        super.init(window: w)
        for (id, title, width) in [("rev", "Revision", 70.0), ("op", "Kind", 60.0), ("at", "Time", 80.0), ("who", "Who", 110.0), ("what", "Change", 280.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = width
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(revert)
        let scroll = NSScrollView()
        scroll.documentView = table
        Theme.dress(table)
        scroll.hasVerticalScroller = true
        let revertButton = SoftButton(title: "Go back to here", target: self, action: #selector(revert))
        let refresh = SoftButton(title: "Refresh", target: self, action: #selector(reload))
        let note = NSTextField(labelWithString: "Redo (⇧⌘Z) brings undone changes back.")
        note.textColor = Theme.quiet
        let bar = NSStackView(views: [revertButton, refresh, note])
        let stack = NSStackView(views: [scroll, bar])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 14, right: 14)
        w.contentView = stack
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func reload() {
        guard let mainWindow else { return }
        rows = []
        table.reloadData()
        Task {
            guard let r = await mainWindow.callTool("history.list", .object(["limit": .number(500)])) else { return }
            let out = DateFormatter()
            out.timeStyle = .medium
            let iso = ISO8601DateFormatter()
            rows = (r["changes"]?.arrayValue ?? []).reversed().map { c in
                let at = c["at"]?.stringValue.flatMap { iso.date(from: $0) }.map { out.string(from: $0) } ?? ""
                let commands = Self.words((c["commands"]?.arrayValue ?? []).compactMap(\.stringValue)) { mainWindow.runtime.tool($0)?.summary }
                return (Int(c["revision"]?.doubleValue ?? 0), c["op"]?.stringValue ?? "", at,
                        c["by"]?.stringValue == "agent" ? "✦ " + (c["agent"]?.stringValue ?? "Agent") : "You",
                        c["title"]?.stringValue.map { "\($0): \(commands)" } ?? commands)
            }
            table.reloadData()
        }
    }

    /// What was done, as the start of each command's own description: "Add a card to the plan (5)".
    static func words(_ commands: [String], _ summary: (String) -> String?) -> String {
        var said: [(text: String, count: Int)] = []
        for c in commands {
            let text = (summary(c) ?? c).prefix { !".:;,(".contains($0) }.trimmingCharacters(in: .whitespaces)
            if let i = said.firstIndex(where: { $0.text == text }) { said[i].count += 1 } else { said.append((text, 1)) }
        }
        return said.map { $0.count > 1 ? "\($0.text) (\($0.count))" : $0.text }.joined(separator: ", ")
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let r = rows[row]
        let s: String = switch col?.identifier.rawValue {
        case "rev": String(r.revision)
        case "op": r.op == "apply" ? "Edit" : r.op.capitalized
        case "at": r.at
        case "who": r.who
        default: r.commands
        }
        let f = NSTextField(labelWithString: s)
        f.lineBreakMode = .byTruncatingTail
        return f
    }

    /// Goes back to a revision (the self-test, and the button).
    func revert(to revision: Int) async {
        await mainWindow?.runTool("history.revertTo", .object(["revision": .number(Double(revision))]))
        reload()
    }

    @objc private func revert() {
        let i = table.selectedRow
        guard i >= 0, i < rows.count, let mainWindow else { return }
        Task {
            await mainWindow.runTool("history.revertTo", .object(["revision": .number(Double(rows[i].revision))]))
            reload()
        }
    }
}
