import AppKit
import EditorCore
import EditorKit
import MediaEngine
import UniformTypeIdentifiers

/// The part of the Clip panel for layers made by code: one row per value they
/// declare. Also what a clip moves with, and where a file came from.
extension ClipInspectorView {
    func buildLayer(_ asset: MediaAsset) {
        guard let layer = asset.layer, let p = project else { return }
        let state = NSStackView()
        state.spacing = 8
        if !layer.isNative { addFull(state) }
        stateLabel = state
        showState()
        for (own, now) in zip(layer.params, p.resolvedParams(asset)) {
            addFull(paramRow(own, now.value, asset, p))
        }
        if layer.params.isEmpty { addFull(note("Its code declares no controls. An agent can add some, or change the code.")) }
        if !layer.isNative {
            addFull(NSStackView(views: [action("code", "Edit code…") { [weak self] _ in self?.owner?.editCode(asset.id) }]))
        }
    }

    /// Writes the render state of the shown layer, without building the panel again.
    func showState() {
        guard let row = stateLabel, let a = asset else { return }
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        defer { row.isHidden = row.arrangedSubviews.isEmpty }
        func say(_ s: String, _ color: NSColor = Theme.quiet) {
            let l = note(s)
            l.textColor = color
            row.addArrangedSubview(l)
        }
        switch owner?.layerStates[a.id] {
        case .ready: break
        case .rendering(let f): say(f > 0 ? "Rendering \(Int(f * 100))%" : "Rendering…")
        case .failed(let why):
            say(String(why.prefix(600)), Theme.wrong)
            row.addArrangedSubview(action("retry", "Try again") { [weak self] _ in self?.run("layer.render", [:]) })
        case .notAllowed:
            say("Its code came with the project and has not run on this Mac.", Theme.you)
            row.addArrangedSubview(action("allow", "Look and allow…") { [weak self] _ in self?.owner?.askToAllow() })
        case nil: say("Not on the timeline")
        }
    }

    // MARK: one control per value

    /// A value's row. Titles and shapes have a default to go back to; what
    /// was the default of a layer's own code is not known.
    private func paramRow(_ own: LayerParam, _ now: ParamValue, _ asset: MediaAsset, _ p: Project) -> NSView {
        let key = "param." + own.name
        let first = Self.defaults(asset.layer)?.first { $0.name == own.name }?.value
        func set(_ v: ParamValue, _ final: Bool = true) {
            // Only titles and shapes are drawn fast enough to follow a drag.
            guard final || asset.layer?.isNative == true else { return }
            self.set("layer.setParams", ["id": .string(asset.id.raw), "values": .object([own.name: (try? JSONValue(encoding: v)) ?? .null])], final: final)
        }
        let long = own.label ?? own.name.prefix(1).uppercased() + own.name.dropFirst()
        let short = long == "Line width (0: no wrapping)" ? "Wrap width" : long
        if own.kind == .text, own.name != "font" || asset.layer?.isNative != true {
            let name = fixed(label(short), 104)
            name.toolTip = short == long ? own.name : long
            let row = NSStackView(views: [name, textField(key, now.string ?? "") { set(.text($0), $1) }])
            row.spacing = 6
            row.alignment = .firstBaseline
            return row
        }
        let (control, number) = paramControl(own, key, now, first, asset, p, set)
        let row = ParameterRow(label: short, labelWidth: 104, control: control, number: number) { if let first { set(first) } }
        row.labelField.toolTip = short == long ? own.name : long
        row.isModified = first.map { $0 != now } ?? false
        return row
    }

    private static func defaults(_ layer: CodeLayer?) -> [LayerParam]? {
        switch layer?.engine {
        case .text: return CodeLayer.textParams
        case .shape: return CodeLayer.shapeParams
        default: return nil
        }
    }

    private func textField(_ key: String, _ now: String, _ set: @escaping (String, Bool) -> Void) -> NSView {
        let f = field(key, now) { set($0, true) }
        f.onType = { set($0, false) }
        f.usesSingleLineMode = false
        f.cell?.wraps = true
        f.cell?.isScrollable = false
        f.lineBreakMode = .byWordWrapping
        f.maximumNumberOfLines = 8
        f.toolTip = "⌥↩ starts a new line"
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return f
    }

    private func paramControl(_ own: LayerParam, _ key: String, _ now: ParamValue, _ first: ParamValue?, _ asset: MediaAsset, _ p: Project,
                              _ set: @escaping (ParamValue, Bool) -> Void) -> (NSView, ScrubNumberField?) {
        /// At the left of the row, with the rest of it empty.
        func small(_ views: NSView...) -> (NSView, ScrubNumberField?) {
            let row = NSStackView(views: views + [NSView()])
            row.spacing = 6
            row.alignment = .centerY
            return (row, nil)
        }
        let native = asset.layer?.isNative == true

        switch own.kind {
        case .text:
            return (fontMenu(key, now.string ?? "Helvetica Neue") { set(.text($0), true) }, nil)

        case .number:
            let v = now.double ?? 0
            if let low = own.min, let high = own.max, high > low, high - low <= 400 {
                let step = high - low >= 20 && v == v.rounded() ? 1.0 : high - low > 2 ? 0.05 : 0.01
                let s = TrackSlider(value: v, minValue: low, maxValue: high, target: nil, action: nil)
                s.style = low < 0 && high > 0 ? .neutral : .unipolar
                s.hasDefault = first != nil
                s.origin = first?.double
                s.fineStep = step
                s.coarseStep = step * 10
                s.setAccessibilityLabel(own.label ?? own.name)
                let f = ScrubNumberField(width: 56)
                f.follow(s, step: step, limits: low...high)
                register(s, key) { [weak f] c in
                    let n = step == 1 && c.doubleValue != v ? (c.doubleValue * 10).rounded() / 10 : (c.doubleValue * 1000).rounded() / 1000
                    f?.value = n
                    set(.number(n), TrackSlider.isFinal(c))
                }
                return (s, f)
            }
            // No track for a value that may be anything: the number itself is dragged.
            let low = own.min ?? -.infinity, high = max(low, own.max ?? .infinity)
            let f = ScrubNumberField(value: v, range: low...high, limits: low...high, step: v == v.rounded() ? 1 : 0.01, unit: native ? " px" : "", width: 82)
            f.shy = false
            f.defaultValue = first?.double
            f.setAccessibilityLabel(own.label ?? own.name)
            if own.name == "width", first == .number(0) { f.formatValue = { $0 == 0 ? "Off" : ControlDraw.format($0, decimals: 1) + " px" } }
            register(f, key) { set(.number($0), $1) }
            return small(f)

        case .color:
            let swatch = ColorSwatchField(hex: now.string ?? "#FFFFFF", showsAlpha: true, defaultHex: first?.string)
            swatch.onChange = { set(.text($0), $1) }
            swatch.hexField.identifier = .init(key + ".field")
            controls[key + ".field"] = swatch.hexField
            return small(swatch)

        case .toggle:
            let b = Toggle(checkboxWithTitle: "", target: nil, action: nil)
            b.state = now.bool == true ? .on : .off
            b.setAccessibilityLabel(own.label ?? own.name)
            register(b, key) { set(.flag(($0 as? NSButton)?.state == .on), true) }
            return small(b)

        case .choice:
            return (choice(own, key, now, native: native) { set(.text($0), true) }, nil)

        case .file:
            let files = asset.layer?.files.keys.sorted() ?? []
            return (popup(key, ["None"] + files + ["Choose a file…"], now.string?.isEmpty == false ? now.string : "None") { [weak self] pick in
                if pick == "Choose a file…" { self?.chooseFile(for: own.name, of: asset) } else { set(.text(pick == "None" ? "" : pick), true) }
            }, nil)

        case .time:
            let low = own.min ?? 0, high = max(low, own.max ?? .infinity)
            let f = ScrubNumberField(value: now.double ?? 0, range: low...high, limits: low...high, step: 0.05, unit: " s", width: 64)
            f.shy = false
            f.setAccessibilityLabel(own.label ?? own.name)
            register(f, key) { set(.number(($0 * 1000).rounded() / 1000), $1) }
            guard !p.markers.isEmpty else { return small(f) }
            return small(f, markerPopup(key + ".marker", own.marker, p) { [weak self] m in
                self?.run("layer.linkParam", ["id": .string(asset.id.raw), "param": .string(own.name), "marker": m.map { .string($0.raw) } ?? .null])
            })
        }
    }

    private func fontMenu(_ key: String, _ now: String, _ set: @escaping (String) -> Void) -> NSView {
        let pop = SoftPopUp(frame: .zero, pullsDown: false)
        for family in NSFontManager.shared.availableFontFamilies.sorted() {
            let item = NSMenuItem(title: family, action: nil, keyEquivalent: "")
            if let f = NSFont(name: family, size: 12) { item.attributedTitle = NSAttributedString(string: family, attributes: [.font: f]) }
            pop.menu?.addItem(item)
        }
        if pop.item(withTitle: now) == nil { pop.addItem(withTitle: now) }
        pop.selectItem(withTitle: now)
        // As wide as its longest name by itself; that one may be cut.
        pop.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        register(pop, key) { set(($0 as? NSPopUpButton)?.titleOfSelectedItem ?? now) }
        return pop
    }

    private func choice(_ own: LayerParam, _ key: String, _ now: ParamValue, native: Bool, _ set: @escaping (String) -> Void) -> NSView {
        let choices = own.choices ?? []
        let symbols: [String: String] = !native ? [:] : own.name == "align"
            ? ["left": "text.alignleft", "center": "text.aligncenter", "right": "text.alignright"]
            : own.name == "shape" ? ["rectangle": "rectangle", "ellipse": "oval", "line": "line.diagonal", "arrow": "arrow.right", "triangle": "triangle"] : [:]
        guard !symbols.isEmpty || choices.count <= 3 else { return popup(key, choices, now.string, set) }
        let seg = SegmentedChoice(segments: choices.map { c in
            symbols[c].map { SegmentedChoice.Segment(symbol: $0, accessibilityLabel: c.capitalized) } ?? SegmentedChoice.Segment(c.capitalized)
        }, selected: choices.firstIndex(of: now.string ?? ""), height: 24)
        seg.setAccessibilityLabel(own.label ?? own.name)
        register(seg, key) { c in
            if let i = (c as? SegmentedChoice)?.selectedIndex, choices.indices.contains(i) { set(choices[i]) }
        }
        return seg
    }

    private func chooseFile(for param: String, of asset: MediaAsset) {
        let panel = NSOpenPanel()
        panel.message = "The file is copied into the project."
        Task {
            guard await Sheets.run(panel, on: self.window, about: owner) == .OK, let url = panel.url else { return rebuild() }
            guard let editor = owner?.runtime.editor else { return }
            do {
                var c = LayerEdit.Change()
                let path = "files/" + url.lastPathComponent.trimmingCharacters(in: .init(charactersIn: "."))
                c.files[path] = .some(try Data(contentsOf: url))
                c.values[param] = .text(path)
                try await LayerEdit.write(c, to: asset.id, editor: editor)
            } catch { owner?.sayFailure("layer.write", error) }
        }
    }

    // MARK: anchor, credit

    /// The marker the clips go along with; nil while the film has none.
    func anchorRow(_ clip: Clip, name width: CGFloat = 104) -> NSView? {
        guard let p = project, !p.markers.isEmpty else { return nil }
        let row = NSStackView(views: [fixed(label("Moves with"), width), markerPopup("anchor", clip.anchor, p) { [weak self] m in
            guard let self else { return }
            self.run("clip.setAnchor", ["ids": self.ids, "marker": m.map { .string($0.raw) } ?? .null])
        }])
        row.spacing = 6
        row.alignment = .centerY
        return row
    }

    /// Where someone else's file came from. Collapsed unless audio or populated.
    func buildCredit(_ asset: MediaAsset) {
        let c = asset.credit ?? Credit()
        let hasAny = !(c.title ?? "").isEmpty || !(c.author ?? "").isEmpty || !(c.source ?? "").isEmpty || !(c.license ?? "").isEmpty || !(c.note ?? "").isEmpty
        let sec = FoldingSection(key: "clip.credit", title: "Source and license", defaultOpen: hasAny || asset.info.video == nil, showDivider: true)
        sec.isDirty = hasAny
        for (key, text, value) in [("title", "Title", c.title), ("author", "By", c.author), ("source", "From", c.source), ("license", "License", c.license), ("note", "Note", c.note)] {
            let f = field("credit." + key, value ?? "") { [weak self] s in
                if s != (value ?? "") { self?.run("media.setCredit", ["id": .string(asset.id.raw), key: .string(s)]) }
            }
            f.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [fixed(label(text), 66), f])
            row.spacing = 8
            row.alignment = .centerY
            sec.add(row)
            row.widthAnchor.constraint(equalTo: sec.body.widthAnchor).isActive = true
        }
        addFull(sec)
    }

    // MARK: small views

    private func markerPopup(_ key: String, _ marker: EntityID?, _ p: Project, _ set: @escaping (EntityID?) -> Void) -> NSPopUpButton {
        let b = SoftPopUp(frame: .zero, pullsDown: false)
        b.menu?.addItem(NSMenuItem(title: "No marker", action: nil, keyEquivalent: ""))
        for m in p.markers { b.menu?.addItem(NSMenuItem(title: "⚑ " + (m.name.isEmpty ? MainWindowController.format(m.time) : m.name), action: nil, keyEquivalent: "")) }
        b.selectItem(at: marker.flatMap { id in p.markers.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0)
        register(b, key) {
            let i = ($0 as? NSPopUpButton)?.indexOfSelectedItem ?? 0
            set(i > 0 && i <= p.markers.count ? p.markers[i - 1].id : nil)
        }
        return b
    }
}

extension NSColor {
    convenience init(_ c: RGBA) { self.init(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }

    /// #RRGGBB, or #RRGGBBAA when it is see-through.
    var hex: String? {
        guard let c = usingColorSpace(.sRGB) else { return nil }
        var v = [c.redComponent, c.greenComponent, c.blueComponent]
        if c.alphaComponent < 0.999 { v.append(c.alphaComponent) }
        return "#" + v.map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }
}
