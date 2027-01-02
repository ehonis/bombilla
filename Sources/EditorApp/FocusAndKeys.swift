import AppKit
import EditorCore
import EditorKit

// Which control has the keyboard, and what it does with it. A control that
// takes keys says which through `TakesKeys`; everything else goes to the
// keymap. The controls macOS draws the behavior of say it here.

extension NSButton: TakesKeys {
    /// Space and Return press it; a menu of choices also opens with an arrow.
    @objc func takes(_ key: String) -> Bool {
        isEnabled && (key == "space" || key == "return" || (self is NSPopUpButton && (key == "up" || key == "down")))
    }
}

extension NSTableView: TakesKeys {
    /// Only what moves through the list: Space still plays, Delete still deletes the clip.
    @objc func takes(_ key: String) -> Bool {
        ["up", "down", "shift+up", "shift+down", "pageup", "pagedown"].contains(key)
    }
}

extension NSColorWell: TakesKeys {
    @objc func takes(_ key: String) -> Bool { isEnabled && key == "space" }
}

extension NSView {
    /// The key of an event as the keymap writes it.
    static func normalizedKey(_ e: NSEvent) -> String { Keymap.normalize(MainWindowController.keyString(e)) }
}

/// One consistent 2 pt focus ring for every control the app draws, visible
/// whenever a control has keyboard focus (including under Full Keyboard Access).
@MainActor
enum FocusRing {
    static let width: CGFloat = 2
    static var color: NSColor { Theme.you }

    static func isFocused(_ view: NSView) -> Bool {
        // While another window or another app is in front its keys go nowhere here.
        guard let w = view.window, w.isKeyWindow else { return false }
        if let field = view as? NSTextField, let editor = field.currentEditor() {
            return w.firstResponder === editor
        }
        return w.firstResponder === view
    }

    /// A field typed in has its ring while its window is the key one, and again when it is back.
    static func isLit(_ field: NSTextField, typing: Bool) -> Bool { typing && field.window?.isKeyWindow == true }

    /// Calls `changed` on the field when its window gets or loses the keyboard. For `viewDidMoveToWindow`.
    static func follow(_ field: NSTextField, _ changed: Selector) {
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            nc.removeObserver(field, name: name, object: nil)
            if let w = field.window { nc.addObserver(field, selector: changed, name: name, object: w) }
        }
    }

    static func draw(
        on view: NSView,
        in rect: NSRect? = nil,
        radius: CGFloat = Theme.controlRadius,
        oval: Bool = false,
        onAccent: Bool = false
    ) {
        guard isFocused(view) else { return }
        let target = rect ?? view.bounds
        let box = target.insetBy(dx: width / 2, dy: width / 2)
        guard box.width > 0, box.height > 0 else { return }
        let path = oval
            ? NSBezierPath(ovalIn: box)
            : NSBezierPath(roundedRect: box, xRadius: max(0, radius - width / 2), yRadius: max(0, radius - width / 2))
        if onAccent {
            // Amber-filled controls (.main button, PlayButton) get an inner dark
            // separation cut so the 2 pt focus ring reads clearly against the fill.
            let inner = target.insetBy(dx: width + 0.75, dy: width + 0.75)
            if inner.width > 0, inner.height > 0 {
                let cut = oval
                    ? NSBezierPath(ovalIn: inner)
                    : NSBezierPath(roundedRect: inner, xRadius: max(0, radius - width - 0.75), yRadius: max(0, radius - width - 0.75))
                cut.lineWidth = 1.5
                Theme.ground.setStroke()
                cut.stroke()
            }
        }
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    /// Watches `window.firstResponder` so custom-drawn controls redraw their
    /// focus ring immediately whenever keyboard focus enters or leaves them.
    static func observe(_ window: NSWindow) -> NSKeyValueObservation {
        _ = front
        return window.observe(\.firstResponder, options: [.old, .new]) { _, change in
            MainActor.assumeIsolated {
                Self.redraw(change.oldValue ?? nil)
                Self.redraw(change.newValue ?? nil)
            }
        }
    }

    /// The same whenever a window gets or loses the keyboard: any window, a popover and a sheet too.
    /// What has the keys may leave its ring to a view in it, as a grid does to its tiles.
    private static let front: [NSObjectProtocol] = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { n in
            let window = n.object as? NSWindow
            MainActor.assumeIsolated {
                guard let view = window?.firstResponder as? NSView else { return }
                redraw(view)
                view.allSubviews.forEach { $0.needsDisplay = true }
            }
        }
    }

    private static func redraw(_ responder: NSResponder?) {
        if let view = responder as? NSView {
            view.needsDisplay = true
            view.superview?.needsDisplay = true
        }
    }
}
