import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The Effects panel: collapsible effect cards with SF Symbol reorder/remove
/// buttons and unit-preserving sliders, plus spatial transform controls
/// (log2 Scale, XYPad Position, RotaryDial Rotation, checkerboard Opacity)
/// and three-state `KeyframeButton`s.
@MainActor
final class EffectsInspectorView: NSView {
    weak var owner: MainWindowController?

    private let content = NSStackView()
    private var project: Project?
    private var selection: [EntityID] = []

    // Transform controls
    private var scaleSlider: TrackSlider?
    private var scaleField: ScrubNumberField?
    private var scaleRow: ParameterRow?
    private var xyPad: XYPad?
    private var xField: ScrubNumberField?
    private var yField: ScrubNumberField?
    private var xDot: ChangedDotButton?
    private var yDot: ChangedDotButton?
    private var rotDial: RotaryDial?
    private var rotField: ScrubNumberField?
    private var rotRow: ParameterRow?
    private var opacitySlider: TrackSlider?
    private var opacityField: ScrubNumberField?
    private var opacityRow: ParameterRow?
    private var keyframeButtons: [KeyframeProperty: KeyframeButton] = [:]
    private var clearAllButton: SoftButton?

    /// Effect slider fields keyed by `"<effectID>|<paramName>"` so dragging preserves units.
    private var effectFields: [String: (ScrubNumberField, ParameterRow, Double)] = [:]

    /// Easing for new keyframes, and set on keyframes at the playhead.
    private(set) var easing: Keyframe.Easing = .ease
    private let easingChoice = SegmentedChoice(labels: ["Linear", "Ease", "Hold"], selected: 1, height: 24)
    private var playhead = Time.zero
    private var stale = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.pane.cgColor
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 16, right: 14)
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(content)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: doc.leadingAnchor), content.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            content.topAnchor.constraint(equalTo: doc.topAnchor), content.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        easingChoice.toolTip = "How a value moves to the next one: Linear is steady, Ease is slow at both ends, Hold jumps"
        easingChoice.setAccessibilityLabel("Keyframe easing")
        easingChoice.onSelect = { [weak self] idx in self?.easingChanged(index: idx) }
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(project p: Project?, selection: [EntityID]) {
        project = p
        self.selection = selection
        guard window != nil else { stale = true; return }
        stale = false
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if stale, window != nil { stale = false; rebuild() }
    }

    func playheadMoved(_ t: Time) {
        guard t != playhead else { return }
        playhead = t
        if !stale { refreshTransform() }
    }

    private var clip: Clip? {
        guard let p = project, let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return nil }
        return p.tracks[t].clips[c]
    }

    private var clipIsAudioOnly: Bool {
        guard let p = project, let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return false }
        if p.tracks[t].kind == .audio { return true }
        return (try? p.asset(p.tracks[t].clips[c].asset).info.video) == nil
    }

    private func addFull(_ view: NSView) {
        content.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -28).isActive = true
    }

    // MARK: building

    private func rebuild() {
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        keyframeButtons = [:]
        effectFields = [:]
        scaleSlider = nil; scaleField = nil; scaleRow = nil
        xyPad = nil; xField = nil; yField = nil; xDot = nil; yDot = nil
        rotDial = nil; rotField = nil; rotRow = nil
        opacitySlider = nil; opacityField = nil; opacityRow = nil
        clearAllButton = nil

        guard let clip else {
            addFull(note("Select a clip to add effects or animate its position, scale, rotation and opacity."))
            return
        }
        if clipIsAudioOnly {
            addFull(note("Visual effects and transforms apply to video clips and layers. Use the Clip panel to adjust this sound's volume and fades."))
            return
        }

        // Effects header + stack
        let title = label("Effects", bold: true)
        let add = SoftPopUp(frame: .zero, pullsDown: true)
        add.addItem(withTitle: "Add effect")
        for e in EffectCatalog.shared.all {
            add.addItem(withTitle: "\(e.manifest.name)  (\(e.manifest.kind.rawValue))")
            add.lastItem?.representedObject = e.manifest.id
            add.lastItem?.toolTip = e.manifest.summary
        }
        add.target = self
        add.action = #selector(addEffect(_:))
        add.controlSize = .small
        let reloadBtn = iconButton("arrow.clockwise", "Look for new effects", #selector(reloadEffects))
        let fxHead = NSStackView(views: [title, NSView(), add, reloadBtn])
        fxHead.alignment = .centerY
        fxHead.spacing = 6
        addFull(fxHead)

        if clip.effects.isEmpty {
            addFull(note("No effects on this clip yet."))
        }
        for (i, fx) in clip.effects.enumerated() {
            addFull(effectCard(fx, index: i, count: clip.effects.count))
        }
        let bad = EffectCatalog.shared.currentProblems
        if !bad.isEmpty {
            let why = bad.prefix(3).map { "\(($0.folder as NSString).lastPathComponent): \($0.message)" }.joined(separator: "\n")
            addFull(note("\(bad.count) effect\(bad.count == 1 ? "" : "s") could not be read:\n\(why)"))
        }

        // Move and scale section with distinct spatial layout
        let transformSec = FoldingSection(key: "effects.transform", title: "Move and scale", defaultOpen: true, showDivider: true) { [weak self] in
            self?.resetTransform()
        }

        let clear = button("Clear keys", #selector(clearKeyframes))
        clear.toolTip = "Remove all keyframes from this clip"
        clearAllButton = clear
        easingChoice.selectedIndex = Keyframe.Easing.allCases.firstIndex(of: easing) ?? 1
        let easingLbl = label("Easing")
        let keyBar = NSStackView(views: [easingLbl, easingChoice, NSView(), clear])
        keyBar.alignment = .centerY
        keyBar.spacing = 8
        transformSec.add(keyBar)
        keyBar.widthAnchor.constraint(equalTo: transformSec.body.widthAnchor).isActive = true

        // 1. Spatial Position card: XYPad on the left, stacked X / Y fields + keyframes on the right
        let pad = XYPad()
        pad.xRange = -0.5...1.5
        pad.yRange = -0.5...1.5
        pad.defaultPoint = CGPoint(x: 0.5, y: 0.5)
        if let s = project?.settings, s.height > 0 { pad.aspectRatio = CGFloat(s.width) / CGFloat(s.height) }
        pad.target = self
        pad.action = #selector(xyPadChanged(_:))
        pad.setAccessibilityLabel("Clip position")
        xyPad = pad

        let (xRowView, xf, xd) = positionAxisRow(.x, title: "X")
        let (yRowView, yf, yd) = positionAxisRow(.y, title: "Y")
        xField = xf; yField = yf; xDot = xd; yDot = yd
        let posRight = NSStackView(views: [xRowView, yRowView])
        posRight.orientation = .vertical
        posRight.alignment = .leading
        posRight.spacing = 8
        let posBox = NSStackView(views: [pad, posRight])
        posBox.spacing = 12
        posBox.alignment = .centerY
        let posCard = cardWrap(posBox, inset: 10)
        transformSec.add(posCard)
        posCard.widthAnchor.constraint(equalTo: transformSec.body.widthAnchor).isActive = true

        // 2. Scale (log2 centered on 100%)
        let sc = TrackSlider(value: 1, minValue: 0.1, maxValue: 4, target: self, action: #selector(transformSliderChanged(_:)))
        sc.identifier = .init(KeyframeProperty.scale.rawValue)
        sc.style = .log2(center: 1)
        sc.origin = 1
        sc.detents = [0.5, 1, 2]
        sc.fineStep = 0.05
        sc.coarseStep = 0.1
        sc.setAccessibilityLabel("Scale")
        sc.valueFormatter = { "\(Int(($0 * 100).rounded()))%" }
        let scField = ScrubNumberField(value: 100, range: 10...400, step: 1, unit: "%", width: 52)
        scField.follow(sc, unit: "%", step: 1, format: { "\(Int($0.rounded()))%" },
                       toSlider: { $0 / 100 }, fromSlider: { $0 * 100 }, width: 52)
        let scKey = makeKeyframeButton(.scale)
        let scRow = ParameterRow(label: "Scale", labelWidth: 86, control: sc, number: scField, keyframe: scKey) { [weak self] in
            self?.commitTransformValue(.scale, 1)
        }
        scaleSlider = sc; scaleField = scField; scaleRow = scRow
        transformSec.add(scRow)
        scRow.widthAnchor.constraint(equalTo: transformSec.body.widthAnchor).isActive = true

        // 3. Rotation (RotaryDial + ° scrub field + keyframe)
        let dial = RotaryDial(angle: 0, range: -180...180, defaultAngle: 0, detents: [0, -90, 90, -180, 180])
        dial.identifier = .init(KeyframeProperty.rotation.rawValue)
        dial.target = self
        dial.action = #selector(rotDialChanged(_:))
        dial.setAccessibilityLabel("Rotation")
        let rField = ScrubNumberField(value: 0, range: -180...180, step: 1, unit: "°", width: 54)
        rField.shy = false
        rField.defaultValue = 0
        rField.onValueChange = { [weak self, weak dial] v, final in
            dial?.angle = v
            self?.applyTransformValue(.rotation, v, isFinal: final)
        }
        let rKey = makeKeyframeButton(.rotation)
        let dialSpacer = NSView()
        dialSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let dialWrap = NSStackView(views: [dial, dialSpacer])
        dialWrap.alignment = .centerY
        let rRow = ParameterRow(label: "Rotation", symbol: "rotate.right", labelWidth: 86, control: dialWrap, number: rField, keyframe: rKey) { [weak self] in
            self?.commitTransformValue(.rotation, 0)
        }
        rotDial = dial; rotField = rField; rotRow = rRow
        transformSec.add(rRow)
        rRow.widthAnchor.constraint(equalTo: transformSec.body.widthAnchor).isActive = true

        // 4. Opacity (checkerboard ramp, default/origin = 1 so untouched bar is NOT amber!)
        let op = TrackSlider(value: 1, minValue: 0, maxValue: 1, target: self, action: #selector(transformSliderChanged(_:)))
        op.identifier = .init(KeyframeProperty.opacity.rawValue)
        op.style = .checkerboard(to: .white)
        op.origin = 1
        op.detents = [0, 0.5, 1]
        op.fineStep = 0.05
        op.coarseStep = 0.1
        op.setAccessibilityLabel("Opacity")
        op.valueFormatter = { "\(Int(($0 * 100).rounded()))%" }
        let opField = ScrubNumberField(value: 100, range: 0...100, step: 1, unit: "%", width: 52)
        opField.follow(op, unit: "%", step: 1, format: { "\(Int($0.rounded()))%" },
                       toSlider: { $0 / 100 }, fromSlider: { $0 * 100 }, width: 52)
        let opKey = makeKeyframeButton(.opacity)
        let opRow = ParameterRow(label: "Opacity", labelWidth: 86, control: op, number: opField, keyframe: opKey) { [weak self] in
            self?.commitTransformValue(.opacity, 1)
        }
        opacitySlider = op; opacityField = opField; opacityRow = opRow
        transformSec.add(opRow)
        opRow.widthAnchor.constraint(equalTo: transformSec.body.widthAnchor).isActive = true

        transformSec.add(note("Click a diamond to keyframe at the playhead. Right-click a diamond to clear its keyframes."))
        addFull(transformSec)
        refreshTransform()
    }

    private func positionAxisRow(_ prop: KeyframeProperty, title: String) -> (NSView, ScrubNumberField, ChangedDotButton) {
        let l = label(title)
        l.widthAnchor.constraint(equalToConstant: 14).isActive = true
        let dot = ChangedDotButton()
        dot.onReset = { [weak self] in self?.commitTransformValue(prop, 0.5) }
        dot.toolTip = "Reset position \(title)"
        let field = ScrubNumberField(value: 50, range: -50...150, step: 1, unit: "%", width: 62)
        field.shy = false
        field.defaultValue = 50
        field.setAccessibilityLabel("Position \(title)")
        field.onValueChange = { [weak self] pct, final in
            let v = (pct / 100 * 1000).rounded() / 1000
            if prop == .x { self?.xyPad?.point.x = CGFloat(v) } else { self?.xyPad?.point.y = CGFloat(v) }
            self?.applyTransformValue(prop, v, isFinal: final)
        }
        let key = makeKeyframeButton(prop)
        let row = NSStackView(views: [l, dot, field, key])
        row.spacing = 6
        row.alignment = .centerY
        return (row, field, dot)
    }

    private func makeKeyframeButton(_ prop: KeyframeProperty) -> KeyframeButton {
        let k = KeyframeButton(property: prop.rawValue, target: self, action: #selector(toggleKeyframe(_:)))
        k.onClearAll = { [weak self] in self?.clearProperty(prop) }
        keyframeButtons[prop] = k
        return k
    }

    private func effectCard(_ fx: EffectInstance, index: Int, count: Int) -> NSView {
        let m = EffectCatalog.shared.entry(fx.effect)?.manifest
        let on = Toggle(checkboxWithTitle: "", target: self, action: #selector(toggleEffect(_:)))
        on.state = fx.enabled ? .on : .off
        on.identifier = .init(fx.id.raw)
        on.toolTip = fx.enabled ? "Disable effect" : "Enable effect"
        on.setAccessibilityLabel("Enable \(m?.name ?? fx.effect)")

        var head: [NSView] = [on, label("\(m?.name ?? fx.effect)", bold: true)]
        let badge = NSTextField(labelWithString: fx.kind.rawValue)
        badge.font = Theme.font(10, .medium)
        badge.textColor = Theme.faint
        head.append(badge)
        head.append(NSView())
        for (sym, tip, a, enabled) in [("chevron.up", "Move effect up", #selector(effectUp(_:)), index > 0),
                                       ("chevron.down", "Move effect down", #selector(effectDown(_:)), index < count - 1),
                                       ("xmark", "Remove effect", #selector(removeEffect(_:)), true)] {
            let b = iconButton(sym, tip, a)
            b.identifier = .init(fx.id.raw)
            b.isEnabled = enabled
            head.append(b)
        }
        let headRow = NSStackView(views: head)
        headRow.alignment = .centerY
        headRow.spacing = 4

        let box = NSStackView(views: [headRow])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        headRow.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true

        guard let m else {
            box.addArrangedSubview(note("\(fx.effect) is not on this Mac, so the clip is shown without it."))
            return cardWrap(box, inset: 10)
        }
        if fx.kind != .filter, let d = m.duration {
            let r = paramSlider(fx, name: "duration", label: "Duration", value: fx.duration?.seconds ?? d.default,
                                defaultValue: d.default, range: (d.min ?? 0.04)...(d.max ?? 10), unit: " s")
            r.isEnabled = fx.enabled
            box.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        }
        for p in m.parameters {
            let value = fx.params[p.name] ?? p.defaultValue
            switch p.type {
            case .number:
                let unitStr = p.unit.map { $0 == "%" || $0 == "°" || $0 == "×" ? $0 : " \($0)" } ?? ""
                let r = paramSlider(fx, name: p.name, label: p.label ?? p.name, value: value,
                                    defaultValue: p.defaultValue, range: (p.min ?? 0)...(p.max ?? 100), unit: unitStr)
                r.isEnabled = fx.enabled
                box.addArrangedSubview(r)
                r.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
            case .boolean:
                let c = Toggle(checkboxWithTitle: p.label ?? p.name, target: self, action: #selector(paramChanged(_:)))
                c.state = value == 1 ? .on : .off
                c.identifier = .init("\(fx.id.raw)|\(p.name)")
                c.toolTip = p.summary
                c.isEnabled = fx.enabled
                box.addArrangedSubview(c)
            case .choice:
                let choices = p.choices ?? []
                if choices.count <= 3 {
                    let seg = SegmentedChoice(labels: choices, selected: Int(value), height: 24)
                    seg.identifier = .init("\(fx.id.raw)|\(p.name)")
                    seg.target = self
                    seg.action = #selector(paramChanged(_:))
                    seg.isEnabled = fx.enabled
                    let row = ParameterRow(label: p.label ?? p.name, labelWidth: 82, control: seg)
                    box.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
                } else {
                    let pop = SoftPopUp(frame: .zero, pullsDown: false)
                    pop.addItems(withTitles: choices)
                    pop.selectItem(at: Int(value))
                    pop.controlSize = .small
                    pop.identifier = .init("\(fx.id.raw)|\(p.name)")
                    pop.target = self
                    pop.action = #selector(paramChanged(_:))
                    pop.isEnabled = fx.enabled
                    let row = ParameterRow(label: p.label ?? p.name, labelWidth: 82, control: pop)
                    box.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
                }
            }
        }
        return cardWrap(box, inset: 10)
    }

    private func paramSlider(_ fx: EffectInstance, name: String, label text: String, value: Double,
                             defaultValue: Double, range: ClosedRange<Double>, unit: String) -> ParameterRow {
        let key = "\(fx.id.raw)|\(name)"
        let step = (range.upperBound - range.lowerBound) <= 10 ? 0.05 : 1.0
        let s = TrackSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound, target: self, action: #selector(paramChanged(_:)))
        s.identifier = .init(key)
        s.style = range.lowerBound < 0 && range.upperBound > 0 ? .neutral : .unipolar
        s.origin = defaultValue
        s.fineStep = step
        s.coarseStep = step * 10
        s.setAccessibilityLabel(text)
        let field = ScrubNumberField(value: value, range: range, step: step, unit: unit, width: 54)
        field.follow(s, unit: unit, step: step, width: 54)
        let row = ParameterRow(label: text, labelWidth: 82, control: s, number: field) { [weak self] in
            guard let self else { return }
            s.doubleValue = defaultValue
            field.value = defaultValue
            self.paramChanged(s)
        }
        row.isModified = abs(value - defaultValue) > 0.001
        effectFields[key] = (field, row, defaultValue)
        return row
    }

    private func refreshTransform() {
        guard let clip else { return }
        let t = Time.max(clip.start, Time.min(playhead, clip.end))
        let (tr, op) = clip.animated(at: t)
        let src = clip.sourceTime(at: t)

        if let sc = scaleSlider, sc.isFinal { sc.doubleValue = tr.scale }
        scaleField?.value = tr.scale * 100
        scaleRow?.isModified = abs(tr.scale - 1) > 0.001

        if let pad = xyPad, pad.isFinal { pad.point = CGPoint(x: tr.x, y: tr.y) }
        xField?.value = tr.x * 100
        yField?.value = tr.y * 100
        xDot?.isModified = abs(tr.x - 0.5) > 0.001
        yDot?.isModified = abs(tr.y - 0.5) > 0.001

        if let dial = rotDial, dial.isFinal { dial.angle = tr.rotation }
        rotField?.value = tr.rotation
        rotRow?.isModified = abs(tr.rotation) > 0.05

        if let opS = opacitySlider, opS.isFinal { opS.doubleValue = op }
        opacityField?.value = op * 100
        opacityRow?.isModified = abs(op - 1) > 0.001

        var anyKeyframes = false
        for prop in KeyframeProperty.allCases {
            let ks = clip.keyframes[prop.rawValue] ?? []
            if !ks.isEmpty { anyKeyframes = true }
            let atHead = ks.contains { abs(($0.time - src).seconds) < 0.5 / 60 }
            keyframeButtons[prop]?.keyframeState = atHead ? .here : ks.isEmpty ? .off : .animatedElsewhere
        }
        clearAllButton?.isHidden = !anyKeyframes
    }

    // MARK: actions

    private var ids: JSONValue { .array(selection.map { .string($0.raw) }) }

    @objc private func addEffect(_ p: NSPopUpButton) {
        guard let id = p.selectedItem?.representedObject as? String else { return }
        Task { await owner?.runTool("effect.add", .object(["clips": ids, "effect": .string(id)])) }
    }

    private func set(_ fx: String, _ args: [String: JSONValue]) {
        guard let clip else { return }
        var a = args
        a["clip"] = .string(clip.id.raw)
        a["effect"] = .string(fx)
        Task { await owner?.runTool("effect.set", .object(a)) }
    }

    @objc private func toggleEffect(_ b: NSButton) {
        guard let id = b.identifier?.rawValue else { return }
        set(id, ["enabled": .bool(b.state == .on)])
    }

    @objc private func paramChanged(_ c: NSControl) {
        guard let key = c.identifier?.rawValue, let parts = key.split(separator: "|").map(String.init) as [String]?, parts.count == 2 else { return }
        let (fx, name) = (parts[0], parts[1])
        let value: Double
        switch c {
        case let s as NSSlider:
            let v = (s.doubleValue * 100).rounded() / 100
            if let (field, row, defVal) = effectFields[key] {
                field.value = v
                row.isModified = abs(v - defVal) > 0.001
            }
            guard TrackSlider.isFinal(s) else { return }
            value = v
        case let b as NSButton: value = b.state == .on ? 1 : 0
        case let p as NSPopUpButton: value = Double(p.indexOfSelectedItem)
        case let seg as SegmentedChoice: value = Double(seg.selectedIndex ?? 0)
        default: return
        }
        set(fx, name == "duration" ? ["duration": .number(value)] : ["params": .object([name: .number(value)])])
    }

    private func move(_ b: NSButton, by d: Int) {
        guard let clip, let id = b.identifier?.rawValue, let i = clip.effects.firstIndex(where: { $0.id.raw == id }) else { return }
        Task { await owner?.runTool("effect.reorder", .object(["clip": .string(clip.id.raw), "effect": .string(id), "index": .number(Double(i + d))])) }
    }

    @objc private func effectUp(_ b: NSButton) { move(b, by: -1) }
    @objc private func effectDown(_ b: NSButton) { move(b, by: 1) }

    @objc private func removeEffect(_ b: NSButton) {
        guard let clip, let id = b.identifier?.rawValue else { return }
        Task { await owner?.runTool("effect.remove", .object(["clip": .string(clip.id.raw), "effect": .string(id)])) }
    }

    private func keyframes(_ clip: Clip, _ prop: KeyframeProperty, setting value: Double?) -> JSONValue {
        let t = Time.max(clip.start, Time.min(playhead, clip.end))
        let src = clip.sourceTime(at: t)
        var ks = (clip.keyframes[prop.rawValue] ?? []).filter { abs(($0.time - src).seconds) >= 0.5 / 60 }
        if let value { ks.append(Keyframe(time: src, value: value, easing: easing)) }
        return .array(ks.sorted { $0.time < $1.time }.map {
            .object(["time": .number($0.time.seconds), "value": .number($0.value), "easing": .string($0.easing.rawValue)])
        })
    }

    @objc private func transformSliderChanged(_ s: NSSlider) {
        guard let prop = KeyframeProperty(rawValue: s.identifier?.rawValue ?? "") else { return }
        if prop == .scale { scaleField?.value = s.doubleValue * 100; scaleRow?.isModified = abs(s.doubleValue - 1) > 0.001 }
        if prop == .opacity { opacityField?.value = s.doubleValue * 100; opacityRow?.isModified = abs(s.doubleValue - 1) > 0.001 }
        applyTransformValue(prop, s.doubleValue, isFinal: TrackSlider.isFinal(s))
    }

    @objc private func rotDialChanged(_ d: RotaryDial) {
        rotField?.value = d.angle
        rotRow?.isModified = abs(d.angle) > 0.05
        applyTransformValue(.rotation, d.angle, isFinal: d.isFinal)
    }

    @objc private func xyPadChanged(_ pad: XYPad) {
        guard let clip else { return }
        let x = (Double(pad.point.x) * 1000).rounded() / 1000
        let y = (Double(pad.point.y) * 1000).rounded() / 1000
        xField?.value = x * 100
        yField?.value = y * 100
        xDot?.isModified = abs(x - 0.5) > 0.001
        yDot?.isModified = abs(y - 0.5) > 0.001
        guard pad.isFinal else {
            if clip.keyframes["x"] == nil && clip.keyframes["y"] == nil, var p = project {
                for id in ids.arrayValue?.compactMap(\.stringValue) ?? [clip.id.raw] {
                    guard let (t, c) = try? p.locate(clip: EntityID(id)) else { continue }
                    p.tracks[t].clips[c].transform.x = x
                    p.tracks[t].clips[c].transform.y = y
                }
                owner?.preview(p)
            }
            return
        }
        var commands: [JSONValue] = []
        var fixed: [String: JSONValue] = [:]
        for (prop, val) in [(KeyframeProperty.x, x), (.y, y)] {
            if clip.keyframes[prop.rawValue] != nil {
                commands.append(.object(["name": .string("clip.setKeyframes"), "args": .object([
                    "clip": .string(clip.id.raw), "property": .string(prop.rawValue),
                    "keyframes": keyframes(clip, prop, setting: val), "timeBase": .string("source"),
                ])]))
            } else {
                fixed[prop.rawValue] = .number(val)
            }
        }
        if !fixed.isEmpty {
            fixed["ids"] = ids
            commands.append(.object(["name": .string("clip.setTransform"), "args": .object(fixed)]))
        }
        Task {
            await owner?.runTool("batch.apply", .object(["commands": .array(commands)]))
            owner?.endPreview()
        }
    }

    private func applyTransformValue(_ prop: KeyframeProperty, _ raw: Double, isFinal final: Bool) {
        guard let clip else { return }
        let value = (raw * 1000).rounded() / 1000
        guard final else {
            if clip.keyframes[prop.rawValue] == nil, var p = project {
                for id in ids.arrayValue?.compactMap(\.stringValue) ?? [clip.id.raw] {
                    guard let (t, c) = try? p.locate(clip: EntityID(id)) else { continue }
                    switch prop {
                    case .x: p.tracks[t].clips[c].transform.x = value
                    case .y: p.tracks[t].clips[c].transform.y = value
                    case .scale: p.tracks[t].clips[c].transform.scale = value
                    case .rotation: p.tracks[t].clips[c].transform.rotation = value
                    case .opacity: p.tracks[t].clips[c].opacity = value
                    }
                }
                owner?.preview(p)
            }
            return
        }
        commitTransformValue(prop, value)
    }

    private func commitTransformValue(_ prop: KeyframeProperty, _ value: Double) {
        guard let clip else { return }
        if clip.keyframes[prop.rawValue] != nil {
            Task {
                await owner?.runTool("clip.setKeyframes", .object(["clip": .string(clip.id.raw), "property": .string(prop.rawValue),
                                                                   "keyframes": keyframes(clip, prop, setting: value), "timeBase": .string("source")]))
                owner?.endPreview()
            }
        } else {
            Task {
                await owner?.runTool("clip.setTransform", .object(["ids": ids, prop.rawValue: .number(value)]))
                owner?.endPreview()
            }
        }
    }

    private func resetTransform() {
        Task { await owner?.runTool("clip.setTransform", .object(["ids": ids, "x": .number(0.5), "y": .number(0.5), "scale": .number(1), "rotation": .number(0), "opacity": .number(1)])) }
    }

    private func currentValue(for prop: KeyframeProperty) -> Double {
        guard let clip else { return 0 }
        let t = Time.max(clip.start, Time.min(playhead, clip.end))
        let (tr, op) = clip.animated(at: t)
        return switch prop {
        case .x: tr.x
        case .y: tr.y
        case .scale: tr.scale
        case .rotation: tr.rotation
        case .opacity: op
        }
    }

    @objc private func toggleKeyframe(_ b: KeyframeButton) {
        guard let clip, let prop = KeyframeProperty(rawValue: b.identifier?.rawValue ?? "") else { return }
        let adding = b.keyframeState != .here
        Task {
            await owner?.runTool("clip.setKeyframes", .object(["clip": .string(clip.id.raw), "property": .string(prop.rawValue),
                                                               "keyframes": keyframes(clip, prop, setting: adding ? currentValue(for: prop) : nil),
                                                               "timeBase": .string("source")]))
        }
    }

    private func clearProperty(_ prop: KeyframeProperty) {
        guard let clip else { return }
        Task { await owner?.runTool("clip.removeKeyframes", .object(["clip": .string(clip.id.raw), "property": .string(prop.rawValue)])) }
    }

    @objc private func reloadEffects() {
        Task { await owner?.runTool("effect.reload", .object([:])); rebuild() }
    }

    private func easingChanged(index: Int) {
        guard Keyframe.Easing.allCases.indices.contains(index) else { return }
        let e = Keyframe.Easing.allCases[index]
        easing = e
        guard let clip else { return }
        let t = Time.max(clip.start, Time.min(playhead, clip.end))
        let src = clip.sourceTime(at: t)
        for prop in KeyframeProperty.allCases {
            var ks = clip.keyframes[prop.rawValue] ?? []
            guard let i = ks.firstIndex(where: { abs(($0.time - src).seconds) < 0.5 / 60 }), ks[i].easing != e else { continue }
            ks[i].easing = e
            let list: JSONValue = .array(ks.map { .object(["time": .number($0.time.seconds), "value": .number($0.value), "easing": .string($0.easing.rawValue)]) })
            Task { await owner?.runTool("clip.setKeyframes", .object(["clip": .string(clip.id.raw), "property": .string(prop.rawValue),
                                                                      "keyframes": list, "timeBase": .string("source")])) }
        }
    }

    @objc private func clearKeyframes() {
        guard let clip else { return }
        Task { await owner?.runTool("clip.removeKeyframes", .object(["clip": .string(clip.id.raw)])) }
    }

    // MARK: small views

    static func format(_ v: Double) -> String {
        abs(v) >= 10 ? String(Int(v.rounded())) : ControlPanel.number((v * 100).rounded() / 100)
    }

    private func cardWrap(_ inner: NSView, inset: CGFloat = 10) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = Theme.raised.withAlphaComponent(0.65).cgColor
        card.layer?.cornerRadius = 9
        card.layer?.cornerCurve = .continuous
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: inset),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset),
        ])
        return card
    }

    private func label(_ s: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? Theme.heading : Theme.body
        l.textColor = bold ? Theme.text : Theme.quiet
        return l
    }

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.textColor = Theme.quiet
        l.font = Theme.small
        return l
    }

    private func button(_ t: String, _ a: Selector) -> SoftButton {
        let b = SoftButton(title: t, target: self, action: a)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    private func iconButton(_ symbol: String, _ tip: String, _ a: Selector) -> SoftButton {
        let b = SoftButton(image: Theme.symbol(symbol, 11, .semibold, tip) ?? NSImage(), target: self, action: a)
        b.look = .bare
        b.side = 22
        b.toolTip = tip
        b.setAccessibilityLabel(tip)
        return b
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
