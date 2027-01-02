import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The Effects panel: a card per effect of the clip with its values, and under
/// them where the clip is on the canvas and how that is animated
/// (TransformPanel.swift). Position, scale, rotation and opacity act on every
/// clip selected; the effects shown are the first one's.
@MainActor
final class EffectsInspectorView: ControlPanel {
    var selection: [EntityID] = []
    var playhead = Time.zero
    /// New keys follow the row. Between keys or with mixed easings, use the last choice.
    var preferredEasing: Keyframe.Easing = .ease
    var easing: Keyframe.Easing { easing(for: navigation) }
    func easing(for keys: KeyframeNavigation) -> Keyframe.Easing { keys.commonEasing ?? preferredEasing }

    /// The transform's controls, which follow the playhead without being built again.
    var place: PlaceControls?

    override init(frame: NSRect) {
        super.init(frame: frame)
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var subjects: [EntityID] { selection }

    func update(project p: Project?, selection: [EntityID]) {
        project = p
        self.selection = selection
        refresh()
    }

    func playheadMoved(_ t: Time) {
        guard t != playhead else { return }
        playhead = t
        refreshTransform()
    }

    /// All the clips selected.
    var clips: [Clip] {
        guard let p = project else { return [] }
        return selection.compactMap { id in (try? p.locate(clip: id)).map { p.tracks[$0.0].clips[$0.1] } }
    }

    var clip: Clip? { clips.first }
    var ids: JSONValue { .array(selection.map { .string($0.raw) }) }

    static func format(_ v: Double) -> String {
        abs(v) >= 10 ? String(Int(v.rounded())) : ControlPanel.number((v * 100).rounded() / 100)
    }

    private var clipIsAudioOnly: Bool {
        guard let p = project, let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return false }
        if p.tracks[t].kind == .audio { return true }
        return (try? p.asset(p.tracks[t].clips[c].asset).info.video) == nil
    }

    static let lookForNew = "Look for new effects"

    // MARK: building

    override func build() {
        place = nil
        guard let clip else {
            addFull(note("Select a clip to add effects or animate its position, scale, rotation and opacity."))
            return
        }
        guard !clipIsAudioOnly else {
            addFull(note("Effects and transforms are for pictures. This sound's volume and fades are in the Clip panel."))
            return
        }

        let add = SoftPopUp(frame: .zero, pullsDown: true)
        add.addItem(withTitle: "Add effect")
        // By kind, under its name: a plain list of twenty says nothing.
        for (kind, name) in [(EffectKind.filter, "For the whole clip"), (.in, "At the start"), (.out, "At the end")] {
            let all = EffectCatalog.shared.all.filter { $0.manifest.kind == kind }
            guard !all.isEmpty else { continue }
            add.menu?.addItem(.sectionHeader(title: name))
            for e in all {
                add.menu?.addItem(NSMenuItem(title: e.manifest.name, action: nil, keyEquivalent: ""))
                add.lastItem?.representedObject = e.manifest.id
                add.lastItem?.toolTip = e.manifest.summary
            }
        }
        add.menu?.addItem(.separator())
        add.menu?.addItem(NSMenuItem(title: Self.lookForNew, action: nil, keyEquivalent: ""))
        register(add, "effect.add") { [weak self] c in
            guard let self, let item = (c as? NSPopUpButton)?.selectedItem else { return }
            if item.title == Self.lookForNew {
                Task { await self.owner?.runTool("effect.reload", .object([:])); self.rebuild() }
            } else if let id = item.representedObject as? String {
                self.run("effect.add", ["clips": self.ids, "effect": .string(id)])
            }
        }
        let head = NSStackView(views: [title("Effects", Theme.section), NSView(), add])
        head.alignment = .centerY
        head.spacing = 6
        addFull(head)

        if selection.count > 1 { addFull(note("The effects of the first clip selected. A new one goes on all \(selection.count).")) }
        if clip.effects.isEmpty { addFull(note("No effects on this clip yet.")) }
        for (i, fx) in clip.effects.enumerated() { addFull(effectCard(fx, clip.id, index: i, count: clip.effects.count)) }
        let bad = EffectCatalog.shared.currentProblems
        if !bad.isEmpty {
            let why = bad.prefix(3).map { "\(($0.folder as NSString).lastPathComponent): \($0.message)" }.joined(separator: "\n")
            addFull(note("\(bad.count) effect\(bad.count == 1 ? "" : "s") could not be read:\n\(why)"))
        }
        buildTransform()
    }

    func icon(_ key: String, _ symbol: String, _ tip: String, _ press: @escaping () -> Void) -> SoftButton {
        let b = SoftButton(image: Theme.symbol(symbol, 11, .semibold, tip) ?? NSImage(), target: nil, action: nil)
        b.look = .bare
        b.side = 22
        b.toolTip = tip
        b.setAccessibilityLabel(tip)
        register(b, key) { _ in press() }
        return b
    }

    private func effectCard(_ fx: EffectInstance, _ clip: EntityID, index: Int, count: Int) -> NSView {
        let m = EffectCatalog.shared.entry(fx.effect)?.manifest, name = m?.name ?? fx.effect
        let this: [String: JSONValue] = ["clip": .string(clip.raw), "effect": .string(fx.id.raw)]
        func change(_ args: [String: JSONValue], _ final: Bool = true) {
            set("effect.set", this.merging(args) { $1 }, final: final)
        }

        let on = Toggle(checkboxWithTitle: "", target: nil, action: nil)
        on.state = fx.enabled ? .on : .off
        on.toolTip = fx.enabled ? "Turn the effect off" : "Turn the effect on"
        register(on, fx.id.raw) { change(["enabled": .bool(($0 as? NSButton)?.state == .on)]) }
        on.setAccessibilityLabel("\(name) on")
        let kind = note(fx.kind.rawValue)
        kind.textColor = Theme.faint
        let up = icon(fx.id.raw + ".up", "chevron.up", "Move effect up") { [weak self] in self?.run("effect.reorder", this.merging(["index": .number(Double(index - 1))]) { $1 }) }
        let down = icon(fx.id.raw + ".down", "chevron.down", "Move effect down") { [weak self] in self?.run("effect.reorder", this.merging(["index": .number(Double(index + 1))]) { $1 }) }
        up.isEnabled = index > 0
        down.isEnabled = index < count - 1
        let remove = icon(fx.id.raw + ".remove", "xmark", "Remove effect") { [weak self] in self?.run("effect.remove", this) }
        let heading = title(name, Theme.section)
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let head = NSStackView(views: [on, heading, kind, NSView(), up, down, remove])
        head.alignment = .centerY
        head.spacing = 4

        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        func full(_ v: NSView) {
            box.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        }
        full(head)
        guard let m else {
            full(note("\(fx.effect) is not on this Mac, so the clip is shown without it."))
            return card(box)
        }
        if fx.kind != .filter, let d = m.duration {
            let row = valueRow("\(fx.id.raw)|duration", "Duration", fx.duration?.seconds ?? d.default, first: d.default,
                               (d.min ?? 0.04)...(d.max ?? 10), unit: " s") { change(["duration": .number($0)], $1) }
            row.isEnabled = fx.enabled
            full(row)
        }
        for p in m.parameters {
            let value = fx.params[p.name] ?? p.defaultValue, key = "\(fx.id.raw)|\(p.name)", text = p.label ?? p.name
            func put(_ v: Double, _ final: Bool = true) { change(["params": .object([p.name: .number(v)])], final) }
            switch p.type {
            case .number:
                let unit = p.unit.map { ["%", "°", "×"].contains($0) ? $0 : " \($0)" } ?? ""
                let row = valueRow(key, text, value, first: p.defaultValue, (p.min ?? 0)...max(p.min ?? 0, p.max ?? 100), unit: unit, put)
                row.isEnabled = fx.enabled
                full(row)
            case .boolean:
                let c = Toggle(checkboxWithTitle: text, target: nil, action: nil)
                c.state = value == 1 ? .on : .off
                c.toolTip = p.summary
                register(c, key) { put(($0 as? NSButton)?.state == .on ? 1 : 0) }
                c.isEnabled = fx.enabled
                box.addArrangedSubview(c)
            case .choice:
                let choices = p.choices ?? [], control: NSControl
                if choices.count <= 3 {
                    let seg = SegmentedChoice(labels: choices, selected: Int(value), height: 24)
                    seg.setAccessibilityLabel(text)
                    register(seg, key) { put(Double(($0 as? SegmentedChoice)?.selectedIndex ?? 0)) }
                    control = seg
                } else {
                    let pop = popup(key, choices, nil) { _ in }
                    pop.selectItem(at: Int(value))
                    register(pop, key) { put(Double(($0 as? NSPopUpButton)?.indexOfSelectedItem ?? 0)) }
                    control = pop
                }
                let row = ParameterRow(label: text, control: control) { put(p.defaultValue) }
                row.isModified = value != p.defaultValue
                row.isEnabled = fx.enabled
                full(row)
            }
        }
        return card(box)
    }

    /// A value of an effect: its track, its number and a reset.
    private func valueRow(_ key: String, _ text: String, _ value: Double, first: Double, _ range: ClosedRange<Double>, unit: String,
                          _ put: @escaping (Double, Bool) -> Void) -> ParameterRow {
        let step = range.upperBound - range.lowerBound <= 10 ? 0.05 : 1.0
        let s = TrackSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        s.style = range.lowerBound < 0 && range.upperBound > 0 ? .neutral : .unipolar
        s.origin = first
        s.fineStep = step
        s.coarseStep = step * 10
        s.setAccessibilityLabel(text)
        s.valueFormatter = { ControlDraw.format($0) + unit }
        let field = ScrubNumberField(width: 54)
        field.follow(s, unit: unit, step: step, limits: range)
        field.setAccessibilityLabel("\(text) value")
        let row = ParameterRow(label: text, control: s, number: field) { put(first, true) }
        register(s, key) { [weak field, weak row] c in
            let v = (c.doubleValue * 100).rounded() / 100
            field?.value = v
            row?.isModified = abs(v - first) > 0.001
            put(v, TrackSlider.isFinal(c))
        }
        row.isModified = abs(value - first) > 0.001
        return row
    }
}
