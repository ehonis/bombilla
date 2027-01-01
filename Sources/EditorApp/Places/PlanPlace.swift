import AppKit
import EditorCore
import EditorKit

@MainActor
final class PlanPlace: Place {
    let name = PlaceName.plan
    let view = NSView()
    let heading: PageHeading? = PageHeading("Plan")
    let notes = NotesView()
    let board = PlanBoard()
    let bar = PlanBar()
    let inspector: TabbedPane
    private let scroll = NSScrollView()
    let start = PlanStart()
    private let mode = SoftTabs(labels: ["Board", "On the day"], trackingMode: .selectOne, target: nil, action: nil)
    private let add = SoftButton(title: "Add card", target: nil, action: nil)
    private let list = SoftButton(title: "Shot list for your phone…", target: nil, action: nil)
    private unowned let owner: MainWindowController
    private var keys: Any?

    init(_ owner: MainWindowController) {
        self.owner = owner
        inspector = TabbedPane([("Card", owner.planPanel), ("Agent notes", notes)])
        notes.owner = owner
        inspector.onPick = { [weak self] name in
            if name == "Agent notes" { self?.notes.reload() }
        }
        board.owner = owner
        start.owner = owner
        bar.owner = owner
        mode.selectedSegment = 0
        mode.target = self
        mode.action = #selector(pick)
        add.look = .main
        add.target = self
        add.action = #selector(addCard)
        add.toolTip = "Add a shot after this one (⌘N)"
        list.target = self
        list.action = #selector(checklist)
        list.toolTip = "Save a copy of the checklist as a web page or plain text"

        let pane = Pane(), tools = NSStackView(views: [mode, add, NSView(), bar.input])
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = board
        board.autoresizingMask = [.width]
        for v in [heading!, pane, inspector] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        for v in [tools, bar, scroll, start] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(v)
        }
        let share = inspector.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.31)
        share.priority = .init(490)
        NSLayoutConstraint.activate([
            heading!.leadingAnchor.constraint(equalTo: view.leadingAnchor), heading!.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            heading!.topAnchor.constraint(equalTo: view.topAnchor),
            pane.leadingAnchor.constraint(equalTo: view.leadingAnchor), pane.topAnchor.constraint(equalTo: heading!.bottomAnchor),
            pane.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            inspector.leadingAnchor.constraint(equalTo: pane.trailingAnchor, constant: Theme.gap), inspector.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inspector.topAnchor.constraint(equalTo: pane.topAnchor), inspector.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            share, inspector.widthAnchor.constraint(greaterThanOrEqualToConstant: 312), inspector.widthAnchor.constraint(lessThanOrEqualToConstant: 370),
            tools.topAnchor.constraint(equalTo: pane.topAnchor, constant: 12), tools.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 16),
            tools.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -16),
            bar.leadingAnchor.constraint(equalTo: tools.leadingAnchor), bar.trailingAnchor.constraint(equalTo: tools.trailingAnchor),
            bar.topAnchor.constraint(equalTo: tools.bottomAnchor, constant: 10), bar.heightAnchor.constraint(equalToConstant: 44),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            start.leadingAnchor.constraint(equalTo: scroll.leadingAnchor), start.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            start.topAnchor.constraint(equalTo: scroll.topAnchor), start.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
        ])
    }

    var actions: [NSView] { [list] }
    var tabs: [String] { ["Board", "On the day", "Agent notes"] }
    var tab: String {
        get { inspector.tab == "Agent notes" ? inspector.tab : board.day ? "On the day" : "Board" }
        set {
            guard tabs.contains(newValue) else { return }
            inspector.tab = newValue == "Agent notes" ? newValue : "Card"
            if newValue == "Agent notes" { notes.reload(); return }
            board.day = newValue == "On the day"
            mode.selectedSegment = board.day ? 1 : 0
            update()
            board.revealSelection()
        }
    }

    func willShow() {
        notes.reload()
        update()
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let key = MainWindowController.keyString(e), number = e.windowNumber
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, number == self.view.window?.windowNumber, self.owner.window?.attachedSheet == nil, self.owner.project != nil else { return false }
                if key == "cmd+n" { self.addCard(); return true }
                if key == "escape", self.board.drag != nil { self.board.cancel(); return true }
                if !(self.view.window?.firstResponder is NSText), key == "alt+cmd+left" || key == "alt+cmd+right" {
                    self.board.move(key.hasSuffix("left") ? -1 : 1)
                    return true
                }
                return false
            }
            return handled ? nil : e
        }
    }

    func didHide() {
        board.cancel()
        if let keys { NSEvent.removeMonitor(keys); self.keys = nil }
    }

    func resized() { board.fit(); board.revealSelection() }

    func update() {
        let p = owner.project
        var plan = owner.planPanel.plan
        if let p, p.plan.isEmpty { plan = p.comparePlan() }
        let own = plan.rows.filter { $0.state != .suggested }
        let empty = plan.rows.isEmpty
        let waiting = plan.missing.filter { !$0.card.shotOnDay }.count
        let count = board.day ? own.count : plan.rows.count
        var parts = ["\(count) card\(count == 1 ? "" : "s")"]
        if board.day {
            parts.append("\(own.filter(\.card.shotOnDay).count) checked off")
        } else {
            let cut = own.filter { $0.state == .inCut }.count
            if cut > 0 { parts.append("\(cut) in the cut") }
            let shot = own.count - cut - waiting
            if shot > 0 { parts.append("\(shot) shot") }
            if waiting > 0 { parts.append("\(waiting) to shoot") }
            if own.count < plan.rows.count { parts.append("\(plan.rows.count - own.count) suggested") }
        }
        heading!.numbers = empty ? (p == nil ? "No project open" : "Plan the shots before you film.") : parts.joined(separator: " · ")
        list.isEnabled = !own.isEmpty
        mode.isEnabled = !empty
        add.isHidden = empty
        scroll.isHidden = empty
        start.isHidden = !empty
        let shape = p.map { CGFloat($0.settings.width) / CGFloat(max(1, $0.settings.height)) } ?? 1
        if empty { start.update(owner.runtime.editor.settings.current.planTemplates) }
        start.shape = shape
        board.update(plan.rows, shape)
        bar.update(plan)
        if empty, board.day { tab = "Board" }
    }

    func picked(reveal: Bool) {
        inspector.tab = "Card"
        board.needsDisplay = true
        NSAccessibility.post(element: board, notification: .selectedChildrenChanged)
        bar.needsDisplay = true
        if reveal { board.revealSelection() }
    }

    @objc private func pick() { tab = tabs[mode.selectedSegment] }
    @objc func addCard() {
        view.window?.makeFirstResponder(board)
        tab = "Board"
        owner.planPanel.addCard()
    }
    @objc private func checklist() { owner.planPanel.saveChecklist() }
}
