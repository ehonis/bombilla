import AppKit
import EditorCore
import EditorKit

/// The mask in the Clip panel: its shape, a button to drag it on the picture,
/// and its place, size, corners and soft edge. Every number is a percentage;
/// the project keeps fractions.
extension ClipInspectorView {
    func buildMask(_ clip: Clip) {
        let m = clip.mask, shapes = clips.map { $0.mask?.shape }
        let sec = FoldingSection(key: "clip.mask", title: "Mask", defaultOpen: m != nil, showDivider: true) { [weak self] in
            guard let self else { return }
            self.run("clip.setMask", ["ids": self.ids, "remove": .bool(true)])
        }
        sec.isDirty = shapes.contains { $0 != nil }

        let same = !shapes.contains { $0 != shapes[0] }
        let shape = SegmentedChoice(segments: [
            SegmentedChoice.Segment("Off"),
            SegmentedChoice.Segment("Rect", symbol: "rectangle.dashed"),
            SegmentedChoice.Segment("Ellipse", symbol: "oval.dashed"),
        ], selected: !same ? nil : m == nil ? 0 : m?.shape == .ellipse ? 2 : 1, height: 24)
        shape.setAccessibilityLabel("Mask shape")
        register(shape, "mask") { [weak self] c in
            guard let self, let i = (c as? SegmentedChoice)?.selectedIndex else { return }
            if i == 0 { return self.run("clip.setMask", ["ids": self.ids, "remove": .bool(true)]) }
            var a: [String: JSONValue] = ["ids": self.ids, "shape": .string(i == 2 ? "ellipse" : "rectangle")]
            if m == nil { (a["width"], a["height"]) = (.number(0.8), .number(0.5)) }
            self.run("clip.setMask", a)
        }
        sec.addFull(shape)

        // With a mask on only some of the clips, a number would put one on the others too.
        guard let m, !shapes.contains(where: { $0 == nil }) else { addFull(sec); return }

        let onPicture = pictureButton("mask.onPicture", "Edit mask on picture", symbol: "hand.point.up.left", #selector(toggleMaskOnPicture))
        sec.addFull(onPicture)
        showPictureModes()

        func masks<V: Equatable>(_ v: (Mask) -> V) -> Bool { mixed { $0.mask.map(v) } }
        func set(_ values: [String: Double], _ final: Bool) {
            var a: [String: JSONValue] = ["ids": ids]
            for (k, v) in values { a[k] = .number(ScrubNumberField.clean(v)) }
            self.set("clip.setMask", a, final: final)
        }
        func percent(_ key: String, _ name: String, _ v: Double, _ start: Double, _ reach: ClosedRange<Double>, _ limits: ClosedRange<Double>, mixed: Bool) -> ScrubNumberField {
            let f = ScrubNumberField(value: v * 100, range: reach, limits: limits, step: 1, unit: "%", width: 54)
            f.shy = false
            f.defaultValue = start * 100
            f.isMixed = mixed
            f.setAccessibilityLabel(name)
            return f
        }

        let pad = XYPad()
        pad.xRange = 0...1
        pad.yRange = 0...1
        pad.point = CGPoint(x: m.x, y: m.y)
        pad.isMixed = masks { [$0.x, $0.y] }
        pad.setAccessibilityLabel("Mask position")
        if let s = project?.settings, s.height > 0 { pad.aspectRatio = CGFloat(s.width) / CGFloat(s.height) }

        let x = percent("x", "Mask X", m.x, 0.5, 0...100, -400...500, mixed: masks { $0.x })
        let y = percent("y", "Mask Y", m.y, 0.5, 0...100, -400...500, mixed: masks { $0.y })
        let w = percent("width", "Mask width", m.width, 1, 1...150, 0.1...800, mixed: masks { $0.width })
        let h = percent("height", "Mask height", m.height, 1, 1...150, 0.1...800, mixed: masks { $0.height })
        register(pad, "mask.xy") { [weak x, weak y] c in
            guard let pad = c as? XYPad else { return }
            x?.value = Double(pad.point.x) * 100
            y?.value = Double(pad.point.y) * 100
            set((pad.moves.x ? ["x": Double(pad.point.x)] : [:]).merging(pad.moves.y ? ["y": Double(pad.point.y)] : [:]) { $1 }, pad.isFinal)
        }
        register(x, "mask.x") { [weak pad] v, final in pad?.point.x = v / 100; set(["x": v / 100], final) }
        register(y, "mask.y") { [weak pad] v, final in pad?.point.y = v / 100; set(["y": v / 100], final) }
        register(w, "mask.width") { v, final in set(["width": v / 100], final) }
        register(h, "mask.height") { v, final in set(["height": v / 100], final) }

        func pair(_ a: String, _ f: NSView, _ b: String, _ g: NSView) -> NSStackView {
            func letter(_ s: String) -> NSView { let l = label(s); l.font = Theme.small; return fixed(l, 16) }
            let r = NSStackView(views: [letter(a), f, letter(b), g])
            r.setCustomSpacing(10, after: f)
            r.spacing = 6
            r.alignment = .centerY
            return r
        }
        let numbers = NSStackView(views: [pair("X", x, "Y", y), pair("W", w, "H", h)])
        numbers.orientation = .vertical
        numbers.alignment = .leading
        numbers.spacing = 8
        let spatial = NSStackView(views: [pad, numbers])
        spatial.spacing = 12
        spatial.alignment = .centerY
        sec.addFull(card(spatial, inset: 8))

        for (key, text, value, reach, most) in [("radius", "Corners", m.radius, 0.5, 50.0), ("feather", "Soft edge", m.feather, 0.3, 100.0)]
        where key != "radius" || !shapes.contains(.ellipse) {
            let s = TrackSlider(value: value, minValue: 0, maxValue: reach, target: nil, action: nil)
            s.style = .unipolar
            s.origin = 0
            s.fineStep = 0.01
            s.coarseStep = 0.05
            s.valueFormatter = { "\(ControlDraw.format($0 * 100, decimals: 1))%" }
            s.setAccessibilityLabel(text)
            let f = ScrubNumberField(width: 52)
            f.follow(s, unit: "%", step: 1, limits: 0...most, toSlider: { $0 / 100 }, fromSlider: { $0 * 100 })
            f.setAccessibilityLabel("\(text) value")
            register(s, "mask." + key) { [weak f] c in
                f?.value = ScrubNumberField.clean(c.doubleValue * 100)
                set([key: (c.doubleValue * 10_000).rounded() / 10_000], TrackSlider.isFinal(c))
            }
            let isMixed = masks { key == "radius" ? $0.radius : $0.feather }
            (s.isMixed, f.isMixed) = (isMixed, isMixed)
            let row = ParameterRow(label: text, control: s, number: f) { set([key: 0], true) }
            row.isModified = value > 0.0001 || isMixed
            sec.addFull(row)
        }

        let invert = Toggle(checkboxWithTitle: "Hide the inside instead", target: nil, action: nil)
        invert.state = m.invert ? .on : .off
        register(invert, "mask.invert") { [weak self] c in
            guard let self else { return }
            self.run("clip.setMask", ["ids": self.ids, "invert": .bool((c as? NSButton)?.state == .on)])
        }
        sec.add(invert)
        addFull(sec)
    }

    @objc func toggleMaskOnPicture() {
        owner?.playerView.overlay.toggleMaskMode()
    }
}
