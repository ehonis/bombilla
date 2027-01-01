import AppKit

/// A focused view that takes some keys before the window's shortcuts see them:
/// Delete removes the picked curve point, not the clip; an arrow turns the
/// dial, not the playhead. The window's key monitor asks its first responder.
@MainActor
protocol TakesKeys: NSView {
    /// Whether it handles `key` (as `Keymap.normalize` writes it) at this moment.
    func takes(_ key: String) -> Bool
}

/// What the kit's controls share about keys.
enum ControlKeys {
    /// An arrow alone or with Shift or Option; ⌘ and ⌃ stay with the app.
    static func isArrow(_ key: String, _ arrows: Set<String> = ["left", "right", "up", "down"]) -> Bool {
        var parts = key.split(separator: "+").map(String.init)
        guard let last = parts.popLast(), arrows.contains(last) else { return false }
        return parts.allSatisfy { $0 == "shift" || $0 == "alt" }
    }
}
