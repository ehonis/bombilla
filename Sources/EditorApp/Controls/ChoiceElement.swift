import AppKit

/// One choice inside a control that draws several itself, so VoiceOver can
/// read it and press it.
final class ChoiceElement: NSAccessibilityElement {
    private var press: (@MainActor () -> Void)?

    @MainActor
    static func make(_ label: String, role: NSAccessibility.Role = .radioButton, selected: Bool, enabled: Bool,
                     frame: NSRect, in view: NSView, press: @escaping @MainActor () -> Void) -> ChoiceElement {
        let e = ChoiceElement()
        e.setAccessibilityRole(role)
        e.setAccessibilityLabel(label)
        e.setAccessibilityParent(view)
        e.setAccessibilityEnabled(enabled)
        if role == .radioButton { e.setAccessibilityValue(selected ? 1 : 0) }
        // The frame counts from the parent's lower left corner.
        let up = view.isFlipped ? view.bounds.height - frame.maxY : frame.minY
        e.setAccessibilityFrameInParentSpace(NSRect(x: frame.minX, y: up, width: frame.width, height: frame.height))
        e.press = press
        return e
    }

    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityEnabled(), let press else { return false }
        MainActor.assumeIsolated { press() }
        return true
    }
}
