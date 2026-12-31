import AppKit

/// Standard flexible inspector row: optional 13 pt SF Symbol (only where it
/// helps recognition), label that never truncates at 340 pt, a 5 pt amber dot
/// when changed from default (turning into a reset arrow on hover), primary
/// control, optional scrubby number field, and optional keyframe button.
@MainActor
final class ParameterRow: NSView, Hovering {
    let iconView: NSImageView?
    let labelField: NSTextField
    let resetDot = ChangedDotButton()
    let primaryControl: NSView
    let numberField: ScrubNumberField?
    let keyframeButton: KeyframeButton?

    var hovered = false {
        didSet {
            if hovered != oldValue {
                resetDot.rowHovered = hovered
                updateLabelStyle()
            }
        }
    }

    var isModified = false {
        didSet {
            if isModified != oldValue {
                resetDot.isModified = isModified
                updateLabelStyle()
            }
        }
    }

    var isEnabled = true {
        didSet {
            resetDot.isEnabled = isEnabled
            (primaryControl as? NSControl)?.isEnabled = isEnabled
            (primaryControl as? InspectorControl)?.isEnabled = isEnabled
            numberField?.isEnabled = isEnabled
            keyframeButton?.isEnabled = isEnabled
            iconView?.alphaValue = isEnabled ? 1 : 0.4
            updateLabelStyle()
        }
    }

    var onReset: (() -> Void)? {
        didSet { resetDot.onReset = onReset }
    }

    init(label: String, symbol: String? = nil, labelWidth: CGFloat = 92,
         control: NSView, number: ScrubNumberField? = nil, keyframe: KeyframeButton? = nil,
         onReset: (() -> Void)? = nil) {
        self.primaryControl = control
        self.numberField = number
        self.keyframeButton = keyframe
        self.onReset = onReset

        if let symbol, let img = Theme.symbol(symbol, 12, .medium) {
            let iv = NSImageView(image: img)
            iv.contentTintColor = Theme.quiet
            iv.setContentHuggingPriority(.required, for: .horizontal)
            iv.widthAnchor.constraint(equalToConstant: 15).isActive = true
            iconView = iv
        } else {
            iconView = nil
        }

        labelField = NSTextField(labelWithString: label)
        labelField.font = Theme.body
        labelField.textColor = Theme.quiet
        labelField.lineBreakMode = .byClipping
        labelField.setContentCompressionResistancePriority(.required, for: .horizontal)
        labelField.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        super.init(frame: .zero)
        resetDot.onReset = onReset
        resetDot.toolTip = "Reset \(label.lowercased())"
        resetDot.setAccessibilityLabel("Reset \(label)")

        // Left group: optional icon + label + changed/reset dot inside fixed label column
        var leftViews: [NSView] = []
        if let iconView { leftViews.append(iconView) }
        leftViews.append(labelField)
        leftViews.append(resetDot)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        leftViews.append(spacer)

        let leftGroup = NSStackView(views: leftViews)
        leftGroup.spacing = 4
        leftGroup.alignment = .centerY
        leftGroup.widthAnchor.constraint(greaterThanOrEqualToConstant: labelWidth).isActive = true

        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var rowViews: [NSView] = [leftGroup, control]
        if let number { rowViews.append(number) }
        if let keyframe { rowViews.append(keyframe) }

        let row = NSStackView(views: rowViews)
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    private func updateLabelStyle() {
        if !isEnabled {
            labelField.textColor = Theme.faint
        } else if isModified || hovered {
            labelField.textColor = Theme.text
        } else {
            labelField.textColor = Theme.quiet
        }
    }
}

/// 5 pt amber dot that marks a changed-from-default value and turns into a
/// clickable 10 pt `arrow.counterclockwise` reset button on hover.
@MainActor
final class ChangedDotButton: NSButton, Hovering {
    var isModified = false { didSet { isHidden = !isModified; needsDisplay = true } }
    var rowHovered = false { didSet { needsDisplay = true } }
    var hovered = false { didSet { needsDisplay = true } }
    var onReset: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        isBordered = false
        title = ""
        target = self
        action = #selector(clicked)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 14, height: 14) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

    override func updateTrackingAreas() { super.updateTrackingAreas(); trackHover() }
    override func mouseEntered(with e: NSEvent) { hovered = true }
    override func mouseExited(with e: NSEvent) { hovered = false }

    override func draw(_ dirty: NSRect) {
        guard isModified else { return }
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        if (rowHovered || hovered) && isEnabled {
            if hovered {
                Theme.controlHover.setFill()
                NSBezierPath(ovalIn: bounds).fill()
            }
            if let img = Theme.symbol("arrow.counterclockwise", 9, hovered ? Theme.you : Theme.quiet, .semibold) {
                let r = NSRect(x: ((bounds.width - img.size.width) / 2).rounded(),
                               y: ((bounds.height - img.size.height) / 2).rounded(),
                               width: img.size.width, height: img.size.height)
                img.draw(in: r, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            }
        } else {
            Theme.you.withAlphaComponent(alpha).setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - 2.5, y: bounds.midY - 2.5, width: 5, height: 5)).fill()
        }
    }

    @objc private func clicked() { onReset?() }
}
