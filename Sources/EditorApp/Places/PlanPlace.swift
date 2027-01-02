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
    private let scroll = NSScrollView(), tools = NSStackView()
    private var selectedShot: EntityID?
    let start = PlanStart()
    private let mode = SoftTabs(labels: ["Board", "On the day"], trackingMode: .selectOne, target: nil, action: nil)
    let remaining = Toggle(checkboxWithTitle: "To shoot", target: nil, action: nil)
    private let add = SoftButton(title: "Add shot", target: nil, action: nil)
    private(set) lazy var toCut = PlanToCut(owner)
    private let list = SoftButton(title: "Shot list for your phone…", target: nil, action: nil)
    private unowned let owner: MainWindowController

    init(_ owner: MainWindowController) {
        self.owner = owner
        inspector = TabbedPane([("Shot", owner.planPanel), ("Agent notes", notes)])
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
        remaining.target = self
        remaining.action = #selector(filter)
        remaining.toolTip = "Show only shots without footage or a filming tick"
        add.look = .main
        add.target = self
        add.action = #selector(addCard)
        list.target = self
        list.action = #selector(checklist)
        list.toolTip = "Save a copy of the checklist as a web page or plain text"

        let pane = Pane()
        tools.setViews([mode, add, remaining, NSView(), bar.input], in: .leading)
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
            start.topAnchor.constraint(equalTo: pane.topAnchor), start.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
        ])
    }

    var actions: [NSView] { [list, toCut.button] }
    var tabs: [String] { ["Board", "On the day", "Agent notes"] }
    var tab: String {
        get { inspector.tab == "Agent notes" ? inspector.tab : board.day ? "On the day" : "Board" }
        set {
            guard tabs.contains(newValue) else { return }
            inspector.tab = newValue == "Agent notes" ? newValue : "Shot"
            if newValue == "Agent notes" { notes.reload(); return }
            board.day = newValue == "On the day"
            mode.selectedSegment = board.day ? 1 : 0
            update()
            board.revealSelection()
        }
    }

    func label(_ keys: [String?]) {
        mode.label(Array(keys.prefix(2)))
        inspector.label([nil] + keys.dropFirst(2))
    }

    func willShow() {
        notes.reload()
        update()
    }

    func didHide() { board.cancel() }

    func refreshTooltips(_ app: AppDelegate) {
        add.toolTip = app.tooltip("Add a shot after this one", tool: "ui.addCard")
        start.new.toolTip = app.tooltip("Add shot", tool: "ui.addCard")
        let keys = [-1.0, 1.0].compactMap { app.glyphs(tool: "ui.moveCard", args: .object(["by": .number($0)])) }
        board.toolTip = "Drag to move a shot" + (keys.isEmpty ? "" : ", or use " + keys.joined(separator: " and ")) + ". The photo symbol marks a reference picture."
    }

    func resized() { board.fit(); board.revealSelection() }

    func update() {
        notes.followFilm()
        let p = owner.project
        var plan = owner.planPanel.plan
        if let p, p.plan.isEmpty { plan = p.comparePlan() }
        let own = plan.rows.filter { $0.state != .suggested }
        let empty = plan.rows.isEmpty
        let count = own.count
        // The words the shots themselves say.
        func has(_ state: PlanComparison.State) -> Int { own.filter { $0.state == state }.count }
        var parts = [PlanToCut.shots(count)]
        if board.day {
            parts += ["\(has(.missing)) to shoot", "\(own.filter { $0.card.shotOnDay }.count) checked off"]
        } else {
            for (n, words) in [(has(.inCut), "in the cut"), (has(.footage), has(.footage) == 1 ? "has footage" : "have footage"),
                               (has(.filmed), "filmed, no file yet"), (has(.missing), "to shoot"), (plan.rows.count - count, "suggested")] where n > 0 {
                parts.append("\(n) \(words)")
            }
        }
        heading!.numbers = empty ? (p == nil ? "No project open" : "Plan the shots before you film.") : parts.joined(separator: " · ")
        list.isEnabled = !own.isEmpty
        toCut.update(plan)
        updateLooks()
        add.isHidden = empty
        remaining.isHidden = !board.day
        if empty { remaining.state = .off }
        board.toShootOnly = remaining.state == .on
        scroll.isHidden = empty
        // There is nothing to measure or to list before the first shot.
        tools.isHidden = empty
        bar.isHidden = empty
        start.isHidden = !empty
        let shape = p.map { CGFloat($0.settings.width) / CGFloat(max(1, $0.settings.height)) } ?? 1
        if empty { start.update(owner.runtime.editor.settings.current.planTemplates) }
        start.shape = shape
        // The inspector may already have picked a fallback in board order.
        // Keep the position in shooting order, including when an agent removes a card.
        let previous = board.order.firstIndex { board.rows[$0].card.id == selectedShot }
        board.update(plan.rows, shape)
        if board.day && board.toShootOnly && !board.order.isEmpty {
            let visible = board.order.contains { board.rows[$0].card.id == board.selected }
            let removed = previous != nil && !board.rows.contains { $0.card.id == selectedShot }
            if !visible || removed {
                let i = board.order[min(previous ?? 0, board.order.count - 1)]
                owner.planPanel.show(card: board.rows[i].card.id)
            }
        }
        selectedShot = board.selected
        bar.update(plan)
        if empty, board.day { tab = "Board" }
    }

    /// Also when a file was found or went away.
    func updateToCut() {
        toCut.update()
        updateLooks()
    }

    private func updateLooks() {
        add.look = toCut.leads ? .plain : .main
    }

    func picked(reveal: Bool) {
        selectedShot = board.selected
        inspector.tab = "Shot"
        board.needsDisplay = true
        NSAccessibility.post(element: board, notification: .selectedChildrenChanged)
        bar.needsDisplay = true
        if reveal { board.revealSelection() }
    }

    @objc private func filter() {
        update()
        board.revealSelection()
        NSAccessibility.post(element: board, notification: .layoutChanged)
    }

    @objc private func pick() { tab = tabs[mode.selectedSegment] }
    @objc func addCard() {
        view.window?.makeFirstResponder(board)
        // On the day a shot is added to the list that is being worked through.
        if tab != "On the day" { tab = "Board" }
        owner.planPanel.addCard()
    }
    @objc private func checklist() { owner.planPanel.saveChecklist() }
}
