import AppKit

/// Who has the keyboard when the window comes forward again: what had it
/// before, else the list of the place that is shown, else the timeline.
/// Never the rail, where the arrows change the place, unless Tab went there.
extension MainWindowController {
    /// What takes the keys where the person is when nothing else has them.
    /// Nil leaves them with the window, whose shortcuts work all the same:
    /// Color and Share have no list that should take the arrows.
    var placeKeys: NSView? {
        guard welcome.isHidden else { return nil }
        let view: NSView? = switch here {
        case .plan: planPlace.board
        case .footage: footagePlace.card.browser.grid
        case .edit: timeline
        case .color, .share: nil
        }
        guard let view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
        return view
    }

    func giveKeysToPlace() { window?.makeFirstResponder(placeKeys) }
}
