import AppKit
import EditorCore
import EditorKit
import MediaEngine
import UniformTypeIdentifiers

/// The part of the Clip panel for layers made by code, plus mask, anchor, and
/// source credit. Uses the unified control kit: styled font popup, icon
/// segmented pickers for align/shape, scrubby fields for wide pixel numbers
/// (no mutating sliders), and `ColorSwatchField` for every color.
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

    private func paramRow(_ own: LayerParam, _ now: ParamValue, _ asset: MediaAsset, _ p: Project) -> NSView {
        let key = "param." + own.name, native = asset.layer?.isNative == true
        func look(_ v: ParamValue) { if native { preview(asset.id, own.name, v) } }
        func set(_ v: ParamValue) {
            guard v != now || own.marker != nil else { owner?.endPreview(); return }
            commit("layer.setParams", ["id": .string(asset.id.raw), "values": .object([own.name: (try? JSONValue(encoding: v)) ?? .null])])
        }
        let rawLabel = own.label ?? own.name.prefix(1).uppercased() + own.name.dropFirst()
        // Shorten verbose default label so it never truncates at 340 pt.
        let displayLabel = rawLabel == "Line width (0: no wrapping)" ? "Wrap width" : rawLabel
        let name = fixed(label(displayLabel), 90)
        name.toolTip = rawLabel == displayLabel ? own.name : rawLabel
        var views: [NSView] = [name]

        switch own.kind {
        case .text where native && own.name == "font":
            let families = NSFontManager.shared.availableFontFamilies.sorted()
            let current = now.string ?? "Helvetica Neue"
            let pop = SoftPopUp(frame: .zero, pullsDown: false)
            for fam in families {
                let item = NSMenuItem(title: fam, action: nil, keyEquivalent: "")
                if let f = NSFont(name: fam, size: 12) {
                    item.attributedTitle = NSAttributedString(string: fam, attributes: [.font: f])
                }
                pop.menu?.addItem(item)
            }
            if pop.item(withTitle: current) == nil { pop.addItem(withTitle: current) }
            pop.selectItem(withTitle: current)
            pop.setContentHuggingPriority(.defaultLow, for: .horizontal)
            register(pop, key) { set(.text(($0 as? NSPopUpButton)?.titleOfSelectedItem ?? current)) }
            views.append(pop)

        case .text:
            let f = field(key, now.string ?? "") { set(.text($0)) }
            f.onType = { look(.text($0)) }
            f.usesSingleLineMode = false
            f.cell?.wraps = true
            f.cell?.isScrollable = false
            f.lineBreakMode = .byWordWrapping
            f.maximumNumberOfLines = 8
            f.toolTip = "⌥↩ starts a new line"
            f.setContentHuggingPriority(.defaultLow, for: .horizontal)
            views.append(f)

        case .number:
            let v = now.double ?? 0
            if let low = own.min, let high = own.max, high > low, high - low <= 400 {
                let whole = high - low >= 20 && v == v.rounded()
                let step = whole ? 1.0 : 0.05
                let s = TrackSlider(value: v, minValue: low, maxValue: high, target: nil, action: nil)
                s.style = low < 0 && high > 0 ? .neutral : .unipolar
                s.fineStep = step
                s.coarseStep = step * 10
                let f = ScrubNumberField(value: v, range: low...high, step: step, width: 56)
                f.follow(s, step: step, width: 56)
                register(s, key) { [weak f] c in
                    let n = whole ? c.doubleValue.rounded() : (c.doubleValue * 1000).rounded() / 1000
                    f?.value = n
                    if TrackSlider.isFinal(c) { set(.number(n)) } else { look(.number(n)) }
                }
                s.setContentHuggingPriority(.defaultLow, for: .horizontal)
                views += [s, f]
            } else {
                // Wide or unbounded pixel range: ScrubNumberField without a jumping slider ceiling.
                let lo = own.min ?? -100_000, hi = own.max ?? 100_000
                let step = (hi - lo) >= 20 ? 1.0 : 0.1
                let f = ScrubNumberField(value: v, range: lo...hi, step: step, unit: native ? " px" : "", width: 82)
                f.shy = false
                if own.name == "width" && rawLabel.contains("no wrapping") { f.placeholderString = "Off" }
                f.onValueChange = { n, final in
                    let clean = step >= 1 ? n.rounded() : (n * 1000).rounded() / 1000
                    if final { set(.number(clean)) } else { look(.number(clean)) }
                }
                // Register so self-test `slide("param.size", 150)` can drive it cleanly via doubleValue + sendAction.
                register(f, key) { c in
                    let clean = step >= 1 ? c.doubleValue.rounded() : (c.doubleValue * 1000).rounded() / 1000
                    set(.number(clean))
                }
                views.append(f)
                views.append(NSView())
            }

        case .color:
            let swatch = ColorSwatchField(hex: now.string ?? "#FFFFFF", showsAlpha: true)
            swatch.onChange = { hex, final in
                if final { set(.text(hex)) } else { look(.text(hex)) }
            }
            // Register hexField under `param.<name>.field` so LayerSelfTest and typing preservation keep working.
            swatch.hexField.identifier = .init(key + ".field")
            controls[key + ".field"] = swatch.hexField
            views.append(swatch)
            views.append(NSView())

        case .toggle:
            let b = Toggle(checkboxWithTitle: "", target: nil, action: nil)
            b.state = now.bool == true ? .on : .off
            register(b, key) { set(.flag(($0 as? NSButton)?.state == .on)) }
            views.append(b)
            views.append(NSView())

        case .choice:
            let choices = own.choices ?? []
            if native && own.name == "align", choices == ["left", "center", "right"] {
                let seg = SegmentedChoice(segments: [
                    SegmentedChoice.Segment(symbol: "text.alignleft", accessibilityLabel: "Align left"),
                    SegmentedChoice.Segment(symbol: "text.aligncenter", accessibilityLabel: "Align center"),
                    SegmentedChoice.Segment(symbol: "text.alignright", accessibilityLabel: "Align right"),
                ], selected: choices.firstIndex(of: now.string ?? "center") ?? 1, height: 24)
                register(seg, key) { c in
                    if let idx = (c as? SegmentedChoice)?.selectedIndex, choices.indices.contains(idx) { set(.text(choices[idx])) }
                }
                views.append(seg)
            } else if native && own.name == "shape", choices == ["rectangle", "ellipse", "line", "arrow", "triangle"] {
                let syms = ["rectangle", "oval", "line.diagonal", "arrow.right", "triangle"]
                let seg = SegmentedChoice(segments: zip(syms, choices).map {
                    SegmentedChoice.Segment(symbol: $0, accessibilityLabel: $1.capitalized)
                }, selected: choices.firstIndex(of: now.string ?? "rectangle") ?? 0, height: 24)
                register(seg, key) { c in
                    if let idx = (c as? SegmentedChoice)?.selectedIndex, choices.indices.contains(idx) { set(.text(choices[idx])) }
                }
                views.append(seg)
            } else if choices.count <= 3 {
                let seg = SegmentedChoice(labels: choices.map(\.capitalized), selected: choices.firstIndex(of: now.string ?? ""), height: 24)
                register(seg, key) { c in
                    if let idx = (c as? SegmentedChoice)?.selectedIndex, choices.indices.contains(idx) { set(.text(choices[idx])) }
                }
                views.append(seg)
            } else {
                let pop = popup(key, choices, now.string) { set(.text($0)) }
                pop.setContentHuggingPriority(.defaultLow, for: .horizontal)
                views.append(pop)
            }

        case .file:
            let files = asset.layer?.files.keys.sorted() ?? []
            views.append(popup(key, ["None"] + files + ["Choose a file…"], now.string?.isEmpty == false ? now.string : "None") { [weak self] pick in
                if pick == "Choose a file…" { self?.chooseFile(for: own.name, of: asset) } else { set(.text(pick == "None" ? "" : pick)) }
            })

        case .time:
            let f = ScrubNumberField(value: ((now.double ?? 0) * 1000).rounded() / 1000, range: 0...3600, step: 0.05, unit: " s", width: 64)
            f.shy = false
            f.onValueChange = { n, final in if final { set(.number((n * 1000).rounded() / 1000)) } }
            register(f, key) { set(.number(($0.doubleValue * 1000).rounded() / 1000)) }
            views.append(f)
            if !p.markers.isEmpty {
                views.append(markerPopup(key + ".marker", own.marker, p) { [weak self] m in
                    self?.run("layer.linkParam", ["id": .string(asset.id.raw), "param": .string(own.name), "marker": m.map { .string($0.raw) } ?? .null])
                })
            }
            views.append(NSView())
        }

        let row = NSStackView(views: views)
        row.spacing = 8
        row.alignment = own.kind == .text && !(native && own.name == "font") ? .firstBaseline : .centerY
        return row
    }

    private func chooseFile(for param: String, of asset: MediaAsset) {
        let panel = NSOpenPanel()
        panel.message = "The file is copied into the project."
        guard panel.runModal() == .OK, let url = panel.url else { return rebuild() }
        Task {
            guard let editor = owner?.runtime.editor else { return }
            do {
                var c = LayerEdit.Change()
                let path = "files/" + url.lastPathComponent.trimmingCharacters(in: .init(charactersIn: "."))
                c.files[path] = .some(try Data(contentsOf: url))
                c.values[param] = .text(path)
                try await LayerEdit.write(c, to: asset.id, editor: editor)
            } catch { owner?.show("\(error)") }
        }
    }

    /// The picture with one value changed, before it is set.
    private func preview(_ id: EntityID, _ name: String, _ v: ParamValue) {
        guard var p = project, let i = p.media.firstIndex(where: { $0.id == id }), var l = p.media[i].layer,
              let k = l.params.firstIndex(where: { $0.name == name }), let ok = try? l.params[k].checked(v, files: l.files) else { return }
        l.params[k].value = ok
        p.media[i].layer = l
        owner?.preview(p)
    }

    // MARK: mask, anchor, credit

    func buildMask(_ clip: Clip) {
        let m = clip.mask
        let sec = FoldingSection(key: "clip.mask", title: "Mask", defaultOpen: m != nil, showDivider: true) { [weak self] in
            guard let self else { return }
            self.run("clip.setMask", ["ids": self.ids, "remove": .bool(true)])
        }
        sec.isDirty = m != nil

        let shapeSeg = SegmentedChoice(segments: [
            SegmentedChoice.Segment("Off"),
            SegmentedChoice.Segment("Rect", symbol: "rectangle.dashed"),
            SegmentedChoice.Segment("Ellipse", symbol: "oval.dashed"),
        ], selected: m == nil ? 0 : m?.shape == .ellipse ? 2 : 1, height: 24)
        shapeSeg.setAccessibilityLabel("Mask shape")
        register(shapeSeg, "mask") { [weak self] c in
            guard let self, let idx = (c as? SegmentedChoice)?.selectedIndex else { return }
            if idx == 0 {
                self.owner?.playerView.overlay.exitSpecialMode()
                self.run("clip.setMask", ["ids": self.ids, "remove": .bool(true)])
                return
            }
            let shape = idx == 2 ? "ellipse" : "rectangle"
            var a: [String: JSONValue] = ["ids": self.ids, "shape": .string(shape)]
            if m == nil { (a["width"], a["height"]) = (.number(0.8), .number(0.5)) }
            self.run("clip.setMask", a)
        }
        sec.add(shapeSeg)
        shapeSeg.widthAnchor.constraint(equalTo: sec.body.widthAnchor).isActive = true

        guard let m else { addFull(sec); return }

        // On-picture mask button
        let editMask = SoftButton(title: "Edit mask on picture", target: self, action: #selector(toggleMaskOnPicture))
        editMask.image = Theme.symbol("hand.point.up.left", 11, .medium)
        editMask.imagePosition = .imageLeading
        editMask.look = owner?.playerView.overlay.isEditingMask == true ? .main : .plain
        controls["mask.onPicture"] = editMask
        sec.add(editMask)

        // Spatial center XYPad + stacked X/Y & W/H numeric fields
        let pad = XYPad()
        pad.xRange = 0...1
        pad.yRange = 0...1
        pad.defaultPoint = CGPoint(x: 0.5, y: 0.5)
        pad.point = CGPoint(x: m.x, y: m.y)
        if let s = project?.settings, s.height > 0 { pad.aspectRatio = CGFloat(s.width) / CGFloat(s.height) }

        func previewMask(_ mutate: (inout SetClipMask) -> Void) {
            guard var p = project else { return }
            var set = SetClipMask(ids: selection)
            mutate(&set)
            if (try? set.apply(to: &p)) != nil { owner?.preview(p) }
        }

        let xField = ScrubNumberField(value: m.x, range: 0...1, step: 0.01, width: 54)
        xField.shy = false
        xField.defaultValue = 0.5
        xField.formatValue = { "\(Int(($0 * 100).rounded()))%" }
        xField.parser = { ValueField.number($0).map { $0 > 1.5 ? $0 / 100 : $0 } }
        let yField = ScrubNumberField(value: m.y, range: 0...1, step: 0.01, width: 54)
        yField.shy = false
        yField.defaultValue = 0.5
        yField.formatValue = { "\(Int(($0 * 100).rounded()))%" }
        yField.parser = { ValueField.number($0).map { $0 > 1.5 ? $0 / 100 : $0 } }

        let wField = ScrubNumberField(value: m.width, range: 0.01...1.5, step: 0.01, width: 54)
        wField.shy = false
        wField.defaultValue = 0.8
        wField.formatValue = { "\(Int(($0 * 100).rounded()))%" }
        wField.parser = { ValueField.number($0).map { $0 > 1.5 ? $0 / 100 : $0 } }
        let hField = ScrubNumberField(value: m.height, range: 0.01...1.5, step: 0.01, width: 54)
        hField.shy = false
        hField.defaultValue = 0.5
        hField.formatValue = { "\(Int(($0 * 100).rounded()))%" }
        hField.parser = { ValueField.number($0).map { $0 > 1.5 ? $0 / 100 : $0 } }

        register(pad, "mask.xy") { [weak self, weak xField, weak yField] c in
            guard let self, let p = c as? XYPad else { return }
            let nx = (Double(p.point.x) * 1000).rounded() / 1000
            let ny = (Double(p.point.y) * 1000).rounded() / 1000
            xField?.value = nx
            yField?.value = ny
            if p.isFinal { self.commit("clip.setMask", ["ids": self.ids, "x": .number(nx), "y": .number(ny)]) }
            else { previewMask { $0.x = nx; $0.y = ny } }
        }
        xField.onValueChange = { [weak self, weak pad] n, final in
            let v = (n * 1000).rounded() / 1000
            pad?.point.x = CGFloat(v)
            if final { self?.commit("clip.setMask", ["ids": self?.ids ?? .array([]), "x": .number(v)]) }
            else { previewMask { $0.x = v } }
        }
        yField.onValueChange = { [weak self, weak pad] n, final in
            let v = (n * 1000).rounded() / 1000
            pad?.point.y = CGFloat(v)
            if final { self?.commit("clip.setMask", ["ids": self?.ids ?? .array([]), "y": .number(v)]) }
            else { previewMask { $0.y = v } }
        }
        wField.onValueChange = { [weak self] n, final in
            let v = (n * 1000).rounded() / 1000
            if final { self?.commit("clip.setMask", ["ids": self?.ids ?? .array([]), "width": .number(v)]) }
            else { previewMask { $0.width = v } }
        }
        hField.onValueChange = { [weak self] n, final in
            let v = (n * 1000).rounded() / 1000
            if final { self?.commit("clip.setMask", ["ids": self?.ids ?? .array([]), "height": .number(v)]) }
            else { previewMask { $0.height = v } }
        }
        register(xField, "mask.x") { [weak self] c in
            guard let self else { return }
            self.commit("clip.setMask", ["ids": self.ids, "x": .number((c.doubleValue * 1000).rounded() / 1000)])
        }
        register(yField, "mask.y") { [weak self] c in
            guard let self else { return }
            self.commit("clip.setMask", ["ids": self.ids, "y": .number((c.doubleValue * 1000).rounded() / 1000)])
        }
        register(wField, "mask.width") { [weak self] c in
            guard let self else { return }
            self.commit("clip.setMask", ["ids": self.ids, "width": .number((c.doubleValue * 1000).rounded() / 1000)])
        }
        register(hField, "mask.height") { [weak self] c in
            guard let self else { return }
            self.commit("clip.setMask", ["ids": self.ids, "height": .number((c.doubleValue * 1000).rounded() / 1000)])
        }

        func miniPair(_ t1: String, _ f1: NSView, _ t2: String, _ f2: NSView) -> NSStackView {
            let l1 = label(t1); l1.font = Theme.small; l1.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let l2 = label(t2); l2.font = Theme.small; l2.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let r = NSStackView(views: [l1, f1, l2, f2])
            r.spacing = 6
            r.alignment = .centerY
            return r
        }
        let nums = NSStackView(views: [miniPair("X", xField, "Y", yField), miniPair("W", wField, "H", hField)])
        nums.orientation = .vertical
        nums.alignment = .leading
        nums.spacing = 8
        let spatial = NSStackView(views: [pad, nums])
        spatial.spacing = 12
        spatial.alignment = .centerY
        let spatialCard = card(spatial, inset: 8)
        sec.add(spatialCard)
        spatialCard.widthAnchor.constraint(equalTo: sec.body.widthAnchor).isActive = true

        // Corners (rectangle only) & Soft edge
        let sliderSpecs: [(String, String, Double, ClosedRange<Double>)] = [
            ("radius", "Corners", m.radius, 0...0.5),
            ("feather", "Soft edge", m.feather, 0...0.3),
        ]
        for (key, text, value, range) in sliderSpecs where key != "radius" || m.shape == .rectangle {
            let s = TrackSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
            s.style = .unipolar
            s.origin = 0
            s.fineStep = 0.01
            s.coarseStep = 0.05
            let f = ScrubNumberField(value: value, range: range, step: 0.01, width: 52)
            f.follow(s, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" },
                     toSlider: { $0 > 1.5 ? $0 / 100 : $0 }, fromSlider: { $0 }, width: 52)
            register(s, "mask." + key) { [weak self, weak f] c in
                guard let self else { return }
                let n = (c.doubleValue * 1000).rounded() / 1000
                f?.value = n
                if TrackSlider.isFinal(c) { return self.commit("clip.setMask", ["ids": self.ids, key: .number(n)]) }
                previewMask { if key == "radius" { $0.radius = n } else { $0.feather = n } }
            }
            let row = ParameterRow(label: text, labelWidth: 82, control: s, number: f) { [weak self] in
                self?.commit("clip.setMask", ["ids": self?.ids ?? .array([]), key: .number(0)])
            }
            row.isModified = value > 0.001
            sec.add(row)
            row.widthAnchor.constraint(equalTo: sec.body.widthAnchor).isActive = true
        }

        let b = Toggle(checkboxWithTitle: "Hide the inside instead", target: nil, action: nil)
        b.state = m.invert ? .on : .off
        register(b, "mask.invert") { [weak self] c in
            guard let self else { return }
            self.run("clip.setMask", ["ids": self.ids, "invert": .bool((c as? NSButton)?.state == .on)])
        }
        sec.add(b)
        addFull(sec)
    }

    @objc private func toggleMaskOnPicture() {
        owner?.playerView.overlay.toggleMaskMode()
        rebuild()
    }

    func buildAnchor(_ clip: Clip) {
        guard let p = project, !p.markers.isEmpty else { return }
        let row = NSStackView(views: [fixed(label("Moves with"), 90), markerPopup("anchor", clip.anchor, p) { [weak self] m in
            guard let self else { return }
            self.run("clip.setAnchor", ["ids": self.ids, "marker": m.map { .string($0.raw) } ?? .null])
        }])
        row.spacing = 8
        row.alignment = .centerY
        addFull(row)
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

    private func commit(_ tool: String, _ args: [String: JSONValue]) {
        Task {
            await owner?.runTool(tool, .object(args))
            owner?.endPreview()
        }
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
