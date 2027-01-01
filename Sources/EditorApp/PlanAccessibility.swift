import AppKit
import EditorCore

extension PlanBoard {
    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityChildren() -> [Any]? {
        var kept: [PlanElement.Key: PlanElement] = [:]
        var children: [PlanElement] = []
        func append(_ id: EntityID, check: Bool) {
            let key = PlanElement.Key(id: id, check: check)
            let item = spoken[key] ?? PlanElement(key, in: self)
            kept[key] = item
            children.append(item)
        }
        for i in order {
            let id = rows[i].card.id
            append(id, check: false)
            if day { append(id, check: true) }
        }
        spoken = kept
        return children
    }
}

/// VoiceOver keeps elements across moves. Look up the shot by id each time
/// so an old element can never select or tick a different card in its place.
final class PlanElement: NSAccessibilityElement {
    struct Key: Hashable, Sendable {
        let id: EntityID
        let check: Bool
    }
    private let key: Key
    private weak var board: PlanBoard?

    @MainActor
    init(_ key: Key, in board: PlanBoard) {
        self.key = key
        self.board = board
        super.init()
    }

    private func ask<T: Sendable>(_ answer: @MainActor (PlanBoard, Int) -> T?) -> T? {
        let view = board, key = key
        return MainActor.assumeIsolated {
            guard let view, !key.check || view.day,
                  let i = view.order.first(where: { view.rows[$0].card.id == key.id }) else { return nil }
            return answer(view, i)
        }
    }

    override func accessibilityParent() -> Any? { board }
    override func accessibilityRole() -> NSAccessibility.Role? { key.check ? .checkBox : .button }

    override func accessibilityLabel() -> String? {
        let check = key.check
        return ask { view, i in
            let row = view.rows[i], c = row.card
            let title = (row.number.map { "Shot \($0), " } ?? "Suggested shot, ") + (c.what.isEmpty ? "Untitled shot" : c.what)
            if check { return "Filmed, " + title }
            let parts = [title, c.mustHave ? "Must have" : "", c.shot, c.camera, PlanBoard.state(row),
                         PlanBoard.length(row), view.day ? c.notes : ""]
            return parts.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    override func isAccessibilitySelected() -> Bool {
        !key.check && (ask { view, i in view.rows[i].card.id == view.selected } ?? false)
    }

    override func accessibilityValue() -> Any? {
        guard key.check else { return isAccessibilitySelected() ? "Selected" : "Not selected" }
        let on = ask { view, i in view.rows[i].card.shotOnDay }
        return on.map { NSNumber(value: $0) }
    }

    override func accessibilityFrame() -> NSRect {
        let check = key.check
        return ask { view, i in
            var rect = view.frames[i]
            if view.day {
                let pieces = rect.divided(atDistance: 60, from: .minXEdge)
                rect = check ? pieces.slice : pieces.remainder
            }
            return NSAccessibility.screenRect(fromView: view, rect: rect)
        } ?? .zero
    }

    override func accessibilityPerformPress() -> Bool {
        let check = key.check
        return ask { view, i in
            guard let owner = view.owner, view.window != nil else { return false }
            let card = view.rows[i].card
            view.window?.makeFirstResponder(view)
            owner.planPanel.show(card: card.id)
            if check { view.tick(card) }
            return true
        } ?? false
    }
}
