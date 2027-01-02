import AppKit

/// A button that does something for as long as it is held, with the mouse or
/// with Space, and undoes it when it is let go: however that happens.
@MainActor
final class HoldButton: SoftButton {
    var onHold: ((Bool) -> Void)?
    private(set) var isHeld = false

    private func hold(_ down: Bool) {
        guard down != isHeld, isEnabled || !down else { return }
        isHeld = down
        isHighlighted = down
        contentTintColor = down ? Theme.you : nil
        onHold?(down)
    }

    func letGo() { hold(false) }

    // Not `super`: it would follow the mouse itself and never say that it is held.
    override func mouseDown(with e: NSEvent) { hold(true) }
    override func mouseUp(with e: NSEvent) { hold(false) }

    override func takes(_ key: String) -> Bool { isEnabled && key == "space" }
    override func keyDown(with e: NSEvent) {
        guard takes(Self.normalizedKey(e)) else { return super.keyDown(with: e) }
        if !e.isARepeat { hold(true) }
    }
    override func keyUp(with e: NSEvent) { isHeld && Self.normalizedKey(e) == "space" ? hold(false) : super.keyUp(with: e) }
    override func resignFirstResponder() -> Bool {
        letGo()
        return super.resignFirstResponder()
    }
    override func viewDidHide() { super.viewDidHide(); letGo() }
    override func viewWillMove(toWindow w: NSWindow?) {
        super.viewWillMove(toWindow: w)
        letGo()
    }

    /// VoiceOver cannot hold: a press turns it on, the next one off.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        hold(!isHeld)
        return true
    }
    override func accessibilityValue() -> Any? { isHeld ? "On" : "Off" }
}
