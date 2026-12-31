import AppKit
import EditorCore

/// Where the film is planned: the cards, and what the agents wrote down beside them.
@MainActor
final class PlanPlace: Place {
    let name = PlaceName.plan
    let view = NSView()
    let notes = NotesView()
    let heading: PageHeading? = PageHeading("Plan")
    private unowned let owner: MainWindowController
    private let add = SoftButton(title: "Add card", target: nil, action: nil), list = SoftButton(title: "Checklist…", target: nil, action: nil)

    init(_ owner: MainWindowController) {
        self.owner = owner
        notes.owner = owner
        let cards = Pane()
        cards.fill(owner.planPanel)
        for v in [heading!, cards, notes] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let share = notes.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.34)
        share.priority = .init(490)
        NSLayoutConstraint.activate([
            heading!.leadingAnchor.constraint(equalTo: view.leadingAnchor), heading!.trailingAnchor.constraint(equalTo: view.trailingAnchor), heading!.topAnchor.constraint(equalTo: view.topAnchor),
            cards.leadingAnchor.constraint(equalTo: view.leadingAnchor), cards.topAnchor.constraint(equalTo: heading!.bottomAnchor), cards.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            notes.leadingAnchor.constraint(equalTo: cards.trailingAnchor, constant: Theme.gap), notes.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            notes.topAnchor.constraint(equalTo: cards.topAnchor), notes.bottomAnchor.constraint(equalTo: cards.bottomAnchor),
            share, notes.widthAnchor.constraint(greaterThanOrEqualToConstant: 300), notes.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
        add.look = .main
        for (b, action, tip) in [(add, #selector(addCard), "A card for one more shot"), (list, #selector(checklist), "The plan as a page with ticks for the phone")] {
            b.target = self
            b.action = action
            b.toolTip = tip
        }
    }

    var actions: [NSView] { [list, add] }

    func willShow() { notes.reload() }

    func update() {
        let p = owner.project, c = owner.planPanel.plan, shot = c.rows.filter { $0.state == .inCut || $0.state == .footage }.count, missing = c.missing.count
        let planned = c.rows.filter { $0.state != .suggested }.compactMap(\.card.length).map(\.seconds).reduce(0, +)
        var parts: [String] = []
        if !c.rows.isEmpty {
            parts = ["\(c.rows.count) card\(c.rows.count == 1 ? "" : "s")", "\(shot) with footage"]
            if missing > 0 { parts.append("\(missing) to shoot") }
            if planned > 0 { parts.append("\(MainWindowController.short(planned)) planned") }
        }
        heading!.numbers = parts.isEmpty ? (p == nil ? "No project open" : "No cards yet") : parts.joined(separator: " · ")
        for b in [add, list] { b.isEnabled = p != nil }
        list.isEnabled = !c.rows.isEmpty
        if view.window != nil { notes.reload() }
    }

    @objc private func addCard() { owner.planPanel.addCard() }
    @objc private func checklist() { owner.planPanel.saveChecklist() }
}
