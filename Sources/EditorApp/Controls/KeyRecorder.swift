import AppKit
import EditorKit

/// A key as it is drawn in a list.
final class Keycap: NSView {
    let label: NSTextField
    /// It stands in the chosen row of a list.
    var isOnPicked = false { didSet { layer?.backgroundColor = (isOnPicked ? Theme.ground : Theme.controlHover).cgColor } }

    init(_ key: String) {
        label = NSTextField(labelWithString: key)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.controlHover.cgColor
        layer?.cornerRadius = 4
        label.font = Theme.font(12, .medium)
        label.textColor = Theme.text
        label.alignment = .center
        cover(label, insets: .init(top: 1, left: 5, bottom: 1, right: 5))
        heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// A key that did its work with its first press and is still down: its repeats go
/// nowhere, whichever window is in front by then. It ends with the key let go. macOS
/// does not always tell that of a key pressed with ⌘, so the next press and another
/// app in front end it as well.
@MainActor
enum HeldKey {
    private(set) static var code: UInt16?
    private static var monitor: Any?
    private static var left: NSObjectProtocol?

    static func swallow(_ e: NSEvent) {
        end()
        code = e.keyCode
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { e in
            let (down, again, key) = (e.type == .keyDown, e.type == .keyDown && e.isARepeat, e.keyCode)
            let ours = MainActor.assumeIsolated { () -> Bool in
                if again, key == code { return true }
                if down || key == code { end() }
                return false
            }
            return ours ? nil : e
        }
        left = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { end() } }
    }

    private static func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let left { NotificationCenter.default.removeObserver(left) }
        (code, monitor, left) = (nil, nil, nil)
    }
}

/// Takes a shortcut by having it pressed. While it listens the next key goes
/// to it, also one of the menu bar's; Escape and a click elsewhere end that.
@MainActor
final class KeyRecorder: NSView, KeepsKeysAfterClick {
    /// The key it holds, "cmd+b".
    var key: String? { didSet { says = nil } }
    var onKey: ((String) -> Void)?
    /// It stopped listening without a key.
    var onCancel: (() -> Void)?
    private(set) var isListening = false { didSet { update() } }
    private var says: String? { didSet { update() } }
    private var monitor: Any?
    private var hovered = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    var text: String { says ?? (isListening ? "Press a key…" : key.map(ShortcutsWindow.keyName) ?? "Choose a key") }

    private func update() {
        needsDisplay = true
        setAccessibilityLabel("Key: \(text)")
    }

    // MARK: listening

    func listen() {
        guard !isListening else { return }
        says = nil
        window?.makeFirstResponder(self)
        isListening = true
        NSAccessibility.post(element: self, notification: .focusedUIElementChanged)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let ours = MainActor.assumeIsolated { self?.take(e) == true }
            return ours ? nil : e
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: NSWindow.didResignKeyNotification, object: window)
    }

    private func take(_ e: NSEvent) -> Bool {
        guard isListening, e.windowNumber == window?.windowNumber else { return false }
        guard !e.isARepeat else { return true }
        HeldKey.swallow(e)
        let pressed = Keymap.normalize(MainWindowController.keyString(e))
        if pressed == "escape" { cancel(); return true }
        guard Keymap.canBePressed(pressed) else {
            says = "Press another key…"
            NSSound.beep()
            return true
        }
        stop()
        key = pressed
        onKey?(pressed)
        return true
    }

    private func stop() {
        guard isListening else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        says = nil
        isListening = false
    }

    @objc func cancel() {
        guard isListening else { return }
        stop()
        onCancel?()
    }

    override func viewWillMove(toWindow w: NSWindow?) {
        super.viewWillMove(toWindow: w)
        if w == nil { cancel() }
    }

    // MARK: the control

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { cancel(); needsDisplay = true; return true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { false }
    override func mouseDown(with e: NSEvent) { listen() }
    /// Space starts it, as it presses a button. Return is for the sheet's own button.
    override func keyDown(with e: NSEvent) { if e.keyCode == 49 { listen() } else { super.keyDown(with: e) } }
    override func accessibilityPerformPress() -> Bool { listen(); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    override var intrinsicContentSize: NSSize { NSSize(width: 130, height: 26) }
    /// As a text field's, so they line up under one another.
    override var alignmentRectInsets: NSEdgeInsets { .init(top: 0, left: 2, bottom: 0, right: 2) }

    override func draw(_ dirty: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Theme.controlRadius, yRadius: Theme.controlRadius)
        (isListening ? Theme.ground : hovered ? Theme.controlHover : Theme.control).setFill()
        shape.fill()
        if !isListening { Accessibility.strokeControl(shape) }
        let s = NSAttributedString(string: text, attributes: [.font: Theme.font(12, .medium), .foregroundColor: key != nil && !isListening ? Theme.text : Theme.quiet])
        let size = s.size(), w = min(ceil(size.width), bounds.width - 12)
        s.draw(with: NSRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded() - NSFont.systemFont(ofSize: 12).descender, width: w, height: size.height), options: [.truncatesLastVisibleLine])
        FocusRing.draw(on: self)
    }
}
