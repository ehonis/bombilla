import AppKit
import EditorCore

/// Unified color control used across Color, Clip, Layer, Cover and Accent:
/// a 24×24 rounded swatch (with alpha checkerboard when `showsAlpha`), an
/// inline hex input (`#RRGGBB` / `#RRGGBBAA`), and a 24×24 eyedropper button.
@MainActor
final class ColorSwatchField: NSView, InspectorControl, NSTextFieldDelegate {
    private static weak var activeColorPanelOwner: ColorSwatchField?

    let swatch = SwatchButton()
    let hexField = ParamField()
    let dropper: SoftButton

    var showsAlpha: Bool = false { didSet { swatch.showsAlpha = showsAlpha; syncDisplay() } }
    var defaultHex: String?
    /// Called live while dragging in the color panel (`isFinal == false`) and once settled or committed (`isFinal == true`).
    var onChange: ((_ hex: String, _ isFinal: Bool) -> Void)?
    var onReset: (() -> Void)?

    private var settling: Timer?
    private var panelTracking = false

    var isFinal: Bool { !panelTracking }
    var isDefault: Bool {
        guard let d = defaultHex else { return true }
        return hex.uppercased() == d.uppercased()
    }

    var isEnabled: Bool = true {
        didSet {
            swatch.isEnabled = isEnabled
            hexField.isEnabled = isEnabled
            dropper.isEnabled = isEnabled
        }
    }

    var rgba: RGBA = RGBA("#FFFFFF")! {
        didSet {
            if rgba != oldValue { syncDisplay() }
        }
    }

    var hex: String {
        get { showsAlpha ? rgba.hex : String(rgba.hex.prefix(7)) }
        set {
            if let parsed = RGBA(newValue) {
                rgba = showsAlpha ? parsed : RGBA(r: parsed.r, g: parsed.g, b: parsed.b, a: 1)
            }
        }
    }

    convenience init(hex: String = "#FFFFFF", showsAlpha: Bool = false, defaultHex: String? = nil) {
        self.init(frame: .zero)
        self.showsAlpha = showsAlpha
        self.defaultHex = defaultHex
        self.hex = hex
        syncDisplay()
    }

    override init(frame: NSRect) {
        dropper = SoftButton(image: Theme.symbol("eyedropper", 11, .medium, "Pick color from screen") ?? NSImage(), target: nil, action: nil)
        super.init(frame: frame)
        swatch.target = self
        swatch.action = #selector(openColorPanel)
        swatch.toolTip = "Choose color"
        swatch.setAccessibilityLabel("Color swatch")

        hexField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        hexField.delegate = self
        hexField.target = self
        hexField.action = #selector(hexCommitted)
        hexField.cell?.sendsActionOnEndEditing = true
        hexField.toolTip = "Hex color (#RRGGBB)"
        hexField.setAccessibilityLabel("Hex color")
        hexField.widthAnchor.constraint(equalToConstant: 82).isActive = true

        dropper.look = .plain
        dropper.side = 24
        dropper.target = self
        dropper.action = #selector(sampleScreen)
        dropper.toolTip = "Pick color from anywhere on screen"
        dropper.setAccessibilityLabel("Eyedropper")

        let stack = NSStackView(views: [swatch, hexField, dropper])
        stack.spacing = 6
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        syncDisplay()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func syncDisplay() {
        swatch.color = NSColor(rgba)
        swatch.showsAlpha = showsAlpha
        let h = hex
        hexField.given = h
        if !hexField.isEditingText {
            hexField.stringValue = h
        }
        swatch.setAccessibilityValue(h)
    }

    @objc private func openColorPanel() {
        guard isEnabled else { return }
        let panel = NSColorPanel.shared
        Self.activeColorPanelOwner = self
        panel.showsAlpha = showsAlpha
        panel.isContinuous = true
        panel.color = NSColor(rgba)
        panel.setTarget(self)
        panel.setAction(#selector(panelColorChanged(_:)))
        panel.orderFront(self)
    }

    @objc private func panelColorChanged(_ panel: NSColorPanel) {
        guard Self.activeColorPanelOwner === self else { return }
        guard let c = panel.color.usingColorSpace(.sRGB) else { return }
        let next = RGBA(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent), a: showsAlpha ? Double(c.alphaComponent) : 1)
        rgba = next
        panelTracking = true
        onChange?(hex, false)
        settling?.invalidate()
        settling = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panelTracking = false
                self.onChange?(self.hex, true)
            }
        }
    }

    @objc private func sampleScreen() {
        guard isEnabled else { return }
        NSColorSampler().show { [weak self] color in
            guard let self, let c = color?.usingColorSpace(.sRGB) else { return }
            MainActor.assumeIsolated {
                self.rgba = RGBA(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent), a: self.showsAlpha ? self.rgba.a : 1)
                self.onChange?(self.hex, true)
            }
        }
    }

    @objc private func hexCommitted() {
        applyHexText()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        applyHexText()
    }

    private func applyHexText() {
        let raw = hexField.stringValue.trimmingCharacters(in: .whitespaces)
        guard let parsed = RGBA(raw) else { syncDisplay(); return }
        let next = showsAlpha ? parsed : RGBA(r: parsed.r, g: parsed.g, b: parsed.b, a: 1)
        let changed = next != rgba
        rgba = next
        if changed { onChange?(hex, true) }
    }
}

/// 24×24 rounded swatch button with alpha checkerboard underlay.
@MainActor
final class SwatchButton: NSButton, Hovering {
    var color: NSColor = .white { didSet { needsDisplay = true } }
    var showsAlpha = false { didSet { needsDisplay = true } }
    var hovered = false { didSet { needsDisplay = true } }

    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    override func draw(_ dirty: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        if showsAlpha { ControlDraw.checkerboard(in: bounds, cell: 4) }
        (isEnabled ? color : color.withAlphaComponent(0.4)).setFill()
        bounds.fill()
        NSGraphicsContext.restoreGraphicsState()

        let border = ControlDraw.isFocused(self) ? Theme.you : hovered && isEnabled ? Theme.text.withAlphaComponent(0.75) : NSColor.white.withAlphaComponent(0.22)
        border.setStroke()
        shape.lineWidth = ControlDraw.isFocused(self) ? 1.5 : 1
        shape.stroke()
    }
}

private extension RGBA {
    init(r: Double, g: Double, b: Double, a: Double) {
        let clamp: (Double) -> Int = { Int((min(1, max(0, $0)) * 255).rounded()) }
        let hex = String(format: "#%02X%02X%02X%02X", clamp(r), clamp(g), clamp(b), clamp(a))
        self = RGBA(hex)!
    }
}
