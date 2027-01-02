import AppKit
import EditorCore
import EditorKit

/// The controls of where a clip is and how it is animated.
@MainActor
struct PlaceControls {
    var section: FoldingSection
    var pad: XYPad
    var dial: RotaryDial
    var sliders: [KeyframeProperty: TrackSlider] = [:]
    var fields: [KeyframeProperty: ScrubNumberField] = [:]
    var rows: [KeyframeProperty: ParameterRow] = [:]
    /// Position has two values in one row, each with its own dot.
    var dots: [KeyframeProperty: ChangedDotButton] = [:]
    var keys: [KeyframeProperty: KeyframeButton] = [:]
    var easing: SegmentedChoice
    var scope: NSTextField
    var previous, next, clear: SoftButton
}

/// Position, scale, rotation and opacity in the Effects panel, with a keyframe
/// button each. A value that is animated is set as one keyframe at the
/// playhead; the others stay as they are.
extension EffectsInspectorView {
    static func first(_ p: KeyframeProperty) -> Double {
        switch p {
        case .x, .y: 0.5
        case .scale, .opacity: 1
        case .rotation: 0
        }
    }

    private static func value(_ p: KeyframeProperty, _ now: (transform: Transform, opacity: Double)) -> Double {
        switch p {
        case .x: now.transform.x
        case .y: now.transform.y
        case .scale: now.transform.scale
        case .rotation: now.transform.rotation
        case .opacity: now.opacity
        }
    }

    func buildTransform() {
        let sec = FoldingSection(key: "effects.transform", title: "Move and scale", defaultOpen: true, showDivider: true) { [weak self] in self?.resetTransform() }

        let easing = SegmentedChoice(labels: ["Linear", "Ease", "Hold"], selected: Keyframe.Easing.allCases.firstIndex(of: easing), height: 24)
        easing.toolTip = "How a value moves to the next one: Linear is steady, Ease is slow at both ends, Hold jumps"
        easing.setAccessibilityLabel("Keyframe easing")
        easing.identifier = .init("easing")
        easing.onSelect = { [weak self] in self?.setEasing($0) }
        let clear = icon("keyframes.clear", "trash", "Remove all keyframes of the clip") { [weak self] in
            guard let self else { return }
            self.batch(self.clips.filter { !$0.keyframes.isEmpty }.map { ("clip.removeKeyframes", ["clip": .string($0.id.raw)]) }, final: true)
        }
        let previous = icon("keyframes.previous", "chevron.left", "Previous keyframe") { [weak self] in self?.stepKey(false) }
        let next = icon("keyframes.next", "chevron.right", "Next keyframe") { [weak self] in self?.stepKey(true) }
        let scope = label("")
        scope.widthAnchor.constraint(equalToConstant: 58).isActive = true
        let bar = NSStackView(views: [previous, next, scope, easing, NSView(), clear])
        bar.alignment = .centerY
        bar.spacing = 4
        sec.addFull(bar)

        let pad = XYPad()
        pad.xRange = -0.25...1.25
        pad.yRange = -0.25...1.25
        if let s = project?.settings, s.height > 0 { pad.aspectRatio = CGFloat(s.width) / CGFloat(s.height) }
        pad.setAccessibilityLabel("Position")
        let dial = RotaryDial()
        dial.setAccessibilityLabel("Rotation")
        var c = PlaceControls(section: sec, pad: pad, dial: dial, easing: easing, scope: scope, previous: previous, next: next, clear: clear)

        register(pad, "position") { [weak self] in
            guard let pad = $0 as? XYPad else { return }
            self?.put((pad.moves.x ? [(.x, Double(pad.point.x))] : []) + (pad.moves.y ? [(.y, Double(pad.point.y))] : []), final: pad.isFinal)
        }
        let axes = NSStackView(views: [KeyframeProperty.x, .y].map { axisRow($0, &c) })
        axes.orientation = .vertical
        axes.alignment = .leading
        axes.spacing = 6
        for row in axes.arrangedSubviews { row.widthAnchor.constraint(equalTo: axes.widthAnchor).isActive = true }
        axes.setContentHuggingPriority(.init(1), for: .horizontal)
        let position = NSStackView(views: [pad, axes])
        position.spacing = 14
        position.alignment = .centerY
        sec.addFull(position)

        let scale = percentSlider(0.1...4, .log2(center: 1), "Scale")
        scale.detents = [0.5, 1, 2]
        sec.addFull(sliderRow(.scale, "Scale", scale, limits: 1...10_000, &c))

        let turn = ScrubNumberField(value: 0, range: -180...180, step: 1, unit: "°", width: 54)
        turn.shy = false
        turn.defaultValue = 0
        turn.setAccessibilityLabel("Rotation value")
        register(turn, "rotation.value") { [weak self] v, final in self?.put([(.rotation, v)], final: final) }
        register(dial, "rotation") { [weak self] in
            guard let dial = $0 as? RotaryDial else { return }
            self?.put([(.rotation, dial.angle)], final: dial.isFinal)
        }
        let dialRow = NSStackView(views: [dial, NSView()])
        let rotation = ParameterRow(label: "Rotation", control: dialRow, number: turn, keyframe: keyButton(.rotation, &c)) { [weak self] in self?.put([(.rotation, 0)], final: true) }
        c.fields[.rotation] = turn
        c.rows[.rotation] = rotation
        sec.addFull(rotation)

        let opacity = percentSlider(0...1, .checkerboard(to: .white), "Opacity")
        opacity.origin = 1
        sec.addFull(sliderRow(.opacity, "Opacity", opacity, limits: 0...100, &c))

        sec.addFull(note("Click a diamond to set a keyframe at the playhead. Right-click one to remove all of its keyframes."))
        addFull(sec)
        place = c
        refreshTransform()
    }

    private func axisRow(_ p: KeyframeProperty, _ c: inout PlaceControls) -> NSView {
        let name = p == .x ? "X" : "Y"
        let dot = ChangedDotButton()
        dot.onReset = { [weak self] in self?.put([(p, 0.5)], final: true) }
        dot.toolTip = "Reset \(name)"
        dot.setAccessibilityLabel("Reset \(name)")
        let field = ScrubNumberField(value: 50, range: -50...150, step: 1, unit: "%", width: 62)
        field.shy = false
        field.defaultValue = 50
        field.setAccessibilityLabel("Position \(name)")
        register(field, "position." + p.rawValue) { [weak self] v, final in self?.put([(p, v / 100)], final: final) }
        c.fields[p] = field
        c.dots[p] = dot
        // The dot has its place also while hidden, so the numbers do not move.
        let row = NSStackView(views: [fixed(label(name), 12), fixed(NSStackView(views: [dot]), 14), field, NSView(), keyButton(p, &c)])
        row.spacing = 6
        row.alignment = .centerY
        return row
    }

    private func percentSlider(_ range: ClosedRange<Double>, _ style: TrackSlider.TrackStyle, _ name: String) -> TrackSlider {
        let s = TrackSlider(value: 1, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        s.style = style
        s.fineStep = 0.05
        s.coarseStep = 0.1
        s.setAccessibilityLabel(name)
        s.valueFormatter = { "\(ControlDraw.format($0 * 100, decimals: 1))%" }
        return s
    }

    private func sliderRow(_ p: KeyframeProperty, _ name: String, _ s: TrackSlider, limits: ClosedRange<Double>, _ c: inout PlaceControls) -> ParameterRow {
        let field = ScrubNumberField(width: 54)
        field.follow(s, unit: "%", step: 1, limits: limits, toSlider: { $0 / 100 }, fromSlider: { $0 * 100 })
        field.setAccessibilityLabel("\(name) value")
        register(s, p.rawValue) { [weak self] c in self?.put([(p, (c.doubleValue * 10_000).rounded() / 10_000)], final: TrackSlider.isFinal(c)) }
        let row = ParameterRow(label: name, control: s, number: field, keyframe: keyButton(p, &c)) { [weak self] in self?.put([(p, 1)], final: true) }
        c.sliders[p] = s
        c.fields[p] = field
        c.rows[p] = row
        return row
    }

    private func keyButton(_ p: KeyframeProperty, _ c: inout PlaceControls) -> KeyframeButton {
        let k = KeyframeButton(property: p.rawValue, target: self, action: #selector(toggleKeyframe(_:)))
        k.onClearAll = { [weak self] in
            guard let self else { return }
            self.batch(self.clips.filter { $0.keyframes[p.rawValue] != nil }
                .map { ("clip.removeKeyframes", ["clip": .string($0.id.raw), "property": .string(p.rawValue)]) }, final: true)
        }
        c.keys[p] = k
        return k
    }

    // MARK: showing

    /// Shows the values at the playhead. A control being dragged is left alone.
    func refreshTransform() {
        let clips = self.clips
        guard let c = place, !clips.isEmpty, PanelFocus.held(in: content) == nil else { return }
        let navigation = self.navigation
        c.showKeys(navigation, new: preferredEasing)
        let now = clips.map { $0.animated(at: navigation.moment($0)) }
        for p in KeyframeProperty.allCases {
            let values = zip(clips, now).map { navigation.value(p, of: $0, animated: Self.value(p, $1)) }
            show(p, values[0], mixed: values.contains { $0 != values[0] })
            let count = clips.reduce(0) { $0 + (navigation.key(p, of: $1) == nil ? 0 : 1) }, here = count == clips.count
            let animated = clips.contains { $0.keyframes[p.rawValue]?.isEmpty == false }
            c.keys[p]?.isPartly = count > 0 && !here
            c.keys[p]?.keyframeState = here ? .here : animated ? .animatedElsewhere : .off
        }
        let animated = clips.contains { !$0.keyframes.isEmpty }
        c.clear.isHidden = !animated
        c.section.isDirty = animated || clips.contains { clip in
            KeyframeProperty.allCases.contains { abs(Self.value($0, (clip.transform, clip.opacity)) - Self.first($0)) > 0.0001 }
        }
    }

    private func show(_ p: KeyframeProperty, _ v: Double, mixed: Bool) {
        guard let c = place else { return }
        let changed = mixed || abs(v - Self.first(p)) > 0.0001
        c.fields[p]?.value = p == .rotation ? v : v * 100
        c.sliders[p]?.doubleValue = v
        switch p {
        case .x: c.pad.point.x = v
        case .y: c.pad.point.y = v
        case .rotation: c.dial.angle = v
        default: break
        }
        if mixed {
            c.fields[p]?.isMixed = true
            c.sliders[p]?.isMixed = true
            if p == .x || p == .y { c.pad.isMixed = true }
            if p == .rotation { c.dial.isMixed = true }
        }
        c.rows[p]?.isModified = changed
        c.dots[p]?.isModified = changed
    }

    // MARK: setting

    /// Sets values of every clip selected, at the playhead where they are animated.
    private func put(_ values: [(KeyframeProperty, Double)], final: Bool) {
        // Slider, number and pad show the same value while one of them is dragged.
        for (p, v) in values { show(p, v, mixed: false) }
        var steps: [(String, [String: JSONValue])] = []
        var plain: [Set<String>: [EntityID]] = [:]
        let keys = navigation, ease = easing(for: keys)
        for c in clips {
            for (p, v) in values {
                guard c.keyframes[p.rawValue] != nil else { continue }
                steps.append(("clip.setKeyframes", keys.keyframe(v, p, of: c, easing: ease)))
            }
            plain[Set(values.map(\.0.rawValue).filter { c.keyframes[$0] == nil }), default: []].append(c.id)
        }
        for (names, clips) in plain.sorted(by: { $0.value[0] < $1.value[0] }) where !names.isEmpty {
            var a: [String: JSONValue] = ["ids": .array(clips.map { .string($0.raw) })]
            for (p, v) in values where names.contains(p.rawValue) { a[p.rawValue] = .number(v) }
            steps.append(("clip.setTransform", a))
        }
        batch(steps, final: final)
    }

    /// Several commands as one undo step.
    private func batch(_ steps: [(String, [String: JSONValue])], final: Bool) {
        if steps.count == 1 { return set(steps[0].0, steps[0].1, final: final) }
        guard !steps.isEmpty else { return }
        set("batch.apply", ["commands": .array(steps.map { .object(["name": .string($0.0), "args": .object($0.1)]) })], final: final)
    }

    /// Back to the middle at full size, and no longer animated.
    func resetTransform() {
        var a: [String: JSONValue] = ["ids": ids]
        for p in KeyframeProperty.allCases { a[p.rawValue] = .number(Self.first(p)) }
        batch(clips.filter { !$0.keyframes.isEmpty }.map { ("clip.removeKeyframes", ["clip": .string($0.id.raw)]) } + [("clip.setTransform", a)], final: true)
    }

    /// The same for where the picture stands, its size and its turn. What it shows
    /// through, and an animation of that, stays.
    func resetPlace() {
        var a: [String: JSONValue] = ["ids": ids]
        for p in KeyframeProperty.place { a[p.rawValue] = .number(Self.first(p)) }
        let keys = clips.flatMap { c in KeyframeProperty.place.filter { c.keyframes[$0.rawValue] != nil }.map { ("clip.removeKeyframes", ["clip": JSONValue.string(c.id.raw), "property": .string($0.rawValue)]) } }
        batch(keys + [("clip.setTransform", a)], final: true)
    }

    @objc private func toggleKeyframe(_ b: KeyframeButton) {
        guard let p = KeyframeProperty(rawValue: b.identifier?.rawValue ?? "") else { return }
        let adding = (b.pressedState ?? b.keyframeState) != .here
        let keys = navigation, ease = easing(for: keys)
        // A number typed right before the click is on its way to the project, and not in it yet.
        let shown = place?.fields[p].flatMap { $0.isMixed ? nil : p == .rotation ? $0.value : $0.value / 100 }
        batch(clips.compactMap { c in
            let existing = keys.key(p, of: c)
            if adding {
                guard existing == nil else { return nil }
                let stored = Self.value(p, c.animated(at: keys.moment(c)))
                let value = shown.flatMap { abs($0 - stored) > 0.000_01 ? $0 : nil } ?? stored
                return ("clip.setKeyframes", keys.keyframe(value, p, of: c, easing: ease))
            }
            guard let k = existing else { return nil }
            return ("clip.removeKeyframes", ["clip": .string(c.id.raw), "property": .string(p.rawValue), "timeBase": .string("source"),
                                             "from": .number(k.time.seconds), "to": .number(k.time.seconds)])
        }, final: true)
    }

    private func setEasing(_ i: Int) {
        guard Keyframe.Easing.allCases.indices.contains(i) else { return }
        let keys = navigation, choice = Keyframe.Easing.allCases[i]
        preferredEasing = choice
        batch(keys.changes(to: choice), final: true)
    }
}

extension KeyframeProperty {
    /// Where the picture stands, its size and its turn.
    static let place: [KeyframeProperty] = [.x, .y, .scale, .rotation]
}
