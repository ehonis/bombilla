import AppKit
import EditorCore

/// A control the mouse takes hold of. That ends in exactly one of two ways: the
/// mouse lets go and the value is set, or it is given up with `cancelDrag` and
/// nothing is sent. While it is dragged `isFinal` is false and its changes are
/// only a preview.
@MainActor
protocol DragControl: NSView {
    var isFinal: Bool { get }
    /// The mouse is down on it, moved or not.
    var isHeld: Bool { get }
    /// Forgets the drag and sends nothing. Only `cancelDrag` and the panel it is in call this.
    func letGo()
    /// Sends the value under the mouse once more, when the drag has changed it.
    func showAgain()
    /// Sets a value the mouse has let go of already, when it still waits for more to come.
    func settleNow()
}

/// What controls are in: it knows what the project has, and shows that once a drag is given up.
@MainActor
protocol HoldsControls: NSView {
    /// Gives up whatever is held in it, ends the preview and shows the latest project.
    func cancelDrags()
}

extension DragControl {
    var isHeld: Bool { !isFinal }
    func settleNow() {}

    /// It is going out of sight: nobody sees what it would set.
    func leave() {
        settleNow()
        cancelDrag()
    }

    /// The one way to give a drag up, for Escape, another place, another clip and
    /// a control that goes out of sight. A release that comes later does nothing.
    func cancelDrag() {
        guard isHeld else { return }
        var v = superview
        while let up = v {
            if let panel = up as? any HoldsControls { return panel.cancelDrags() }
            v = up.superview
        }
        letGo()
    }
}

/// What every control of the kit that sets a value has in common.
@MainActor
protocol InspectorControl: DragControl {
    var isDefault: Bool { get }
    var onReset: (() -> Void)? { get set }
    var isEnabled: Bool { get set }
}

/// Shared drawing and color helpers for the inspector control kit.
@MainActor
enum ControlDraw {
    /// Draws a subtle warm-dark transparency checkerboard inside `rect`.
    static func checkerboard(in rect: NSRect, cell: CGFloat = 4) {
        NSColor(white: 0.24, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.38, alpha: 1).setFill()
        let cols = Int(ceil(rect.width / cell))
        let rows = Int(ceil(rect.height / cell))
        for r in 0..<rows {
            for c in 0..<cols where (r + c).isMultiple(of: 2) {
                NSRect(x: rect.minX + CGFloat(c) * cell, y: rect.minY + CGFloat(r) * cell, width: cell, height: cell)
                    .intersection(rect).fill()
            }
        }
    }

    /// Draws an amber focus outline when a custom control is first responder.
    static func focusRing(in rect: NSRect, radius: CGFloat) {
        Theme.you.withAlphaComponent(0.9).setStroke()
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: radius, yRadius: radius)
        path.lineWidth = 1.5
        path.stroke()
    }

    /// Vivid sRGB color for an HSL hue angle in degrees.
    static func hueColor(_ degrees: Double, saturation: CGFloat = 0.85, brightness: CGFloat = 0.92) -> NSColor {
        let h = ((degrees.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 360
        return NSColor(hue: CGFloat(h), saturation: saturation, brightness: brightness, alpha: 1)
    }

    /// Hue angle in degrees [0, 360) for an sRGB color.
    static func hueDegrees(of color: NSColor) -> Double {
        let c = color.usingColorSpace(.sRGB) ?? color
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Double(h) * 360
    }

    /// Gradient ramp for an HSL Hue slider centered on `hueDegrees` (±60°).
    static func hslHueRamp(_ degrees: Double) -> [NSColor] {
        [-60, -30, 0, 30, 60].map { hueColor(degrees + $0, saturation: 0.85, brightness: 0.9) }
    }

    /// Gradient ramp for an HSL Saturation slider for `degrees`.
    static func hslSaturationRamp(_ degrees: Double) -> [NSColor] {
        [NSColor(white: 0.45, alpha: 1), hueColor(degrees, saturation: 0.95, brightness: 0.92)]
    }

    /// Gradient ramp for an HSL Luminance slider for `degrees`.
    static func hslLuminanceRamp(_ degrees: Double) -> [NSColor] {
        [NSColor(white: 0.12, alpha: 1), hueColor(degrees, saturation: 0.85, brightness: 0.78), NSColor(white: 0.94, alpha: 1)]
    }

    /// Clean compact number formatting without trailing zeroes.
    static func format(_ value: Double, decimals: Int = 2) -> String {
        let rounded = abs(value) < 1e-9 ? 0 : value
        if decimals == 0 || (rounded == rounded.rounded() && abs(rounded) < 1e9 && decimals <= 2) {
            return String(Int(rounded.rounded()))
        }
        let s = String(format: "%.\(decimals)f", rounded)
        return s.contains(".") ? s.replacing(/\.?0+$/, with: "") : s
    }

    /// True when the control currently owns keyboard focus in its window.
    static func isFocused(_ view: NSView) -> Bool {
        guard let window = view.window, window.isKeyWindow else { return false }
        return window.firstResponder === view
    }
}
