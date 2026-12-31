import AppKit

/// Log2-scaled speed control centered on 1×, paired with a scrubby `×` field,
/// a 6-stop quick-preset segmented bar, and a muted resulting-duration readout.
@MainActor
final class SteppedSpeedControl: NSView, InspectorControl {
    static let presets: [Double] = [0.25, 0.5, 1, 1.5, 2, 4]

    let slider = TrackSlider(value: 1, minValue: 0.1, maxValue: 4, target: nil, action: nil)
    let numberField = ScrubNumberField(value: 1, range: 0.1...4, step: 0.05, unit: "×", width: 54)
    let quickStops: SegmentedChoice
    let durationLabel = NSTextField(labelWithString: "")

    var onChange: ((_ speed: Double, _ isFinal: Bool) -> Void)?
    var onReset: (() -> Void)?

    var speed: Double = 1 {
        didSet { syncUI() }
    }

    /// Source duration in seconds, used to show resulting duration (`"3.0s → 1.5s"`).
    var sourceDuration: Double? {
        didSet { updateDuration() }
    }

    var isFinal: Bool { slider.isFinal && numberField.isFinal }
    var isDefault: Bool { abs(speed - 1) < 0.005 }
    var isEnabled: Bool = true {
        didSet {
            slider.isEnabled = isEnabled
            numberField.isEnabled = isEnabled
            quickStops.isEnabled = isEnabled
        }
    }

    override init(frame: NSRect) {
        quickStops = SegmentedChoice(
            segments: Self.presets.map { v in
                SegmentedChoice.Segment("\(ControlDraw.format(v, decimals: 2))×", toolTip: "Set speed to \(ControlDraw.format(v, decimals: 2))×")
            },
            selected: 2,
            height: 24
        )
        super.init(frame: frame)

        slider.style = .log2(center: 1)
        slider.origin = 1
        slider.detents = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 4]
        slider.fineStep = 0.05
        slider.coarseStep = 0.25
        slider.identifier = .init("speed")
        slider.setAccessibilityLabel("Speed")
        slider.valueFormatter = { "\(ControlDraw.format($0, decimals: 2))×" }
        slider.setContentHuggingPriority(.init(100), for: .horizontal)
        slider.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        slider.target = self
        slider.action = #selector(sliderMoved)

        numberField.follow(slider, unit: "×", step: 0.05, format: { "\(ControlDraw.format($0, decimals: 2))×" }, width: 54)
        numberField.setAccessibilityLabel("Speed value")

        quickStops.setAccessibilityLabel("Speed presets")
        quickStops.setContentHuggingPriority(.init(100), for: .horizontal)
        quickStops.onSelect = { [weak self] idx in
            guard let self, Self.presets.indices.contains(idx) else { return }
            self.speed = Self.presets[idx]
            self.onChange?(self.speed, true)
        }

        durationLabel.font = Theme.digits(11, .regular)
        durationLabel.textColor = Theme.faint
        durationLabel.alignment = .right
        durationLabel.isHidden = true

        let topRow = NSStackView(views: [slider, numberField])
        topRow.spacing = 8
        topRow.alignment = .centerY

        let bottomRow = NSStackView(views: [quickStops, durationLabel])
        bottomRow.spacing = 8
        bottomRow.alignment = .centerY

        let stack = NSStackView(views: [topRow, bottomRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bottomRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        syncUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func syncUI() {
        if slider.isFinal { slider.doubleValue = speed }
        numberField.value = speed
        quickStops.selectedIndex = Self.presets.firstIndex { abs($0 - speed) < 0.005 }
        updateDuration()
    }

    private func updateDuration() {
        guard let src = sourceDuration, src > 0 else { durationLabel.isHidden = true; return }
        let out = src / max(0.1, speed)
        durationLabel.stringValue = String(format: "%.1fs", out)
        durationLabel.isHidden = false
    }

    @objc private func sliderMoved() {
        let v = max(0.1, (slider.doubleValue * 100).rounded() / 100)
        speed = v
        onChange?(v, slider.isFinal)
    }
}
