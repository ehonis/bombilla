import AppKit
import EditorCore

/// What every control of the kit has in common. While it is dragged `isFinal`
/// is false and its changes are only a preview; the last one sets the value.
@MainActor
protocol InspectorControl: NSView {
    var isFinal: Bool { get }
    var isDefault: Bool { get }
    var onReset: (() -> Void)? { get set }
    var isEnabled: Bool { get set }
    /// Ends a drag without setting anything: the clip it was for is gone, or Esc.
    func letGo()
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
