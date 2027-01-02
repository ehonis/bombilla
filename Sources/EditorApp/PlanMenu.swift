import AppKit
import EditorCore
import EditorKit

/// What the board and the list for the day do with one shot, beside dragging it and its keys.
/// The menu is the same in both.
extension PlanBoard: NSMenuItemValidation {
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let i = index(at: convert(e.locationInWindow, from: nil)) else { return nil }
        owner?.planPanel.show(card: rows[i].card.id, reveal: false)
        return menu(shot: i)
    }

    private func menu(shot i: Int) -> NSMenu {
        let menu = NSMenu(), c = rows[i].card, id = c.id, session = owner?.openSession, film = owner?.film
        menu.autoenablesItems = false
        func add(_ title: String, _ on: Bool = true, _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
            let item = ShotAction(title, run)
            item.isEnabled = on
            menu.addItem(item)
            return item
        }
        if c.suggested != nil {
            _ = add("Add to plan") { [weak self] in self?.owner?.planPanel.run("plan.accept", ["id": .string(id.raw)]) }
            _ = add("Dismiss") { [weak self] in self?.remove(id) }
            return menu
        }
        // The first take that can go in. When that is a later one the item says so: another take is a choice.
        let takes = c.takes.filter { $0.suggested == nil }, n = takes.firstIndex { owner?.fits($0) == true }
        let adds = add(n.map { $0 > 0 ? "Add take \($0 + 1) at playhead" : "Add at playhead" } ?? "Add at playhead", n != nil) { [weak self] in
            if let n, let session { self?.owner?.start(for: film) { await self?.owner?.addTake(takes[n].id, of: id, in: session) } }
        }
        if n != 0, let first = takes.first, let why = owner?.unfit(first) { adds.toolTip = n == nil ? why : "Take 1: " + why }
        _ = add("Find footage…") { [weak self] in self?.owner?.footagePlace.link.find(id) }
        menu.addItem(.separator())
        add("Must have") { [weak self] in self?.change(id) { _, _ in [UpdateCard(id: id, mustHave: !c.mustHave)] } }.state = c.mustHave ? .on : .off
        _ = add("Duplicate") { [weak self] in self?.duplicate(id) }
        if !day {
            for (label, delta) in [("Move left", -1), ("Move right", 1)] {
                let item = add(label, rows.indices.contains(i + delta)) { [weak self] in self?.move(delta) }
                let key = owner?.runtime.keymap.current.key(for: "ui.moveCard", .object(["by": .number(Double(delta))]))
                KeyChord.apply(key, baseTitle: label, to: item, tabStop: 120)
            }
        }
        menu.addItem(.separator())
        _ = add("Remove") { [weak self] in self?.remove(id) }
        return menu
    }

    /// The same shot again, right after it: what was planned, without its footage and its check.
    func duplicate(_ id: EntityID) {
        let copy = EntityID.random("card")
        change(id, making: copy) { p, i in
            let c = p.plan[i]
            let add = AddCard(what: c.what, shot: c.shot, camera: c.camera, length: c.length, feel: c.feel, notes: c.notes, mustHave: c.mustHave, index: i + 1, id: copy)
            return c.reference.map { [add, UpdateCard(id: copy, reference: $0)] } ?? [add]
        }
    }

    /// Takes a shot out. The one after it is selected, as when the next is removed too.
    func remove(_ id: EntityID) {
        var ids = ordered
        guard let at = ids.firstIndex(of: id) else { return }
        ids.remove(at: at)
        if !day { expect(ids) }
        if !ids.isEmpty { owner?.planPanel.show(card: ids[min(at, ids.count - 1)], reveal: false) }
        change(id) { _, _ in [RemoveCards(ids: [id])] }
    }

    /// Edit › Delete.
    @objc func delete(_ sender: Any?) {
        if canDelete, let id = selected { remove(id) }
    }

    private var canDelete: Bool { owner?.takesCommands() == true && drag == nil && selected.map(ordered.contains) == true }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(NSText.delete(_:)) ? canDelete : true
    }
}

/// An item that runs what it was made with.
@MainActor
final class ShotAction: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }
    @objc private func chosen() { run() }
}
