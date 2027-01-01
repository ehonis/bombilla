import AppKit
import EditorCore
import EditorKit

/// Fit and crop in the Clip panel, and the buttons that put handles on the picture.
extension ClipInspectorView {
    func buildCrop(_ clip: Clip, isCodeLayer: Bool) {
        let sides: [(key: String, name: String, side: KeyPath<Transform, Double>, across: KeyPath<Transform, Double>)] = [
            ("cropLeft", "Left", \.cropLeft, \.cropRight), ("cropRight", "Right", \.cropRight, \.cropLeft),
            ("cropTop", "Top", \.cropTop, \.cropBottom), ("cropBottom", "Bottom", \.cropBottom, \.cropTop),
        ]
        let hasCrop = clips.contains { c in sides.contains { c.transform[keyPath: $0.side] > 0.0001 } }
        let uncropped: [String: JSONValue] = ["ids": ids, "cropLeft": .number(0), "cropRight": .number(0), "cropTop": .number(0), "cropBottom": .number(0)]
        let sec = FoldingSection(key: "clip.crop", title: "Fit and crop", defaultOpen: !isCodeLayer || hasCrop, showDivider: true) { [weak self] in
            self?.run("clip.setTransform", uncropped.merging(["fit": .string("fit")]) { $1 })
        }
        sec.isDirty = hasCrop || clips.contains { $0.transform.fit != .fit }

        let fit = SegmentedChoice(segments: [
            SegmentedChoice.Segment("Fit", symbol: "arrow.down.right.and.arrow.up.left", toolTip: "The whole picture inside the canvas"),
            SegmentedChoice.Segment("Fill", symbol: "arrow.up.left.and.arrow.down.right", toolTip: "Covers the canvas; what does not fit is cut off"),
        ], selected: mixed(\.transform.fit) ? nil : clip.transform.fit == .fit ? 0 : 1, height: 26)
        fit.setAccessibilityLabel("Fit or fill")
        register(fit, "fit") { [weak self] c in
            guard let self, let i = (c as? SegmentedChoice)?.selectedIndex else { return }
            self.run("clip.setTransform", ["ids": self.ids, "fit": .string(i == 0 ? "fit" : "fill")])
        }
        sec.addFull(fit)

        let reset = SoftButton(title: "Reset crop", target: nil, action: nil)
        reset.isHidden = !hasCrop
        register(reset, "crop.reset") { [weak self] _ in self?.run("clip.setTransform", uncropped) }
        sec.addFull(pictureButton("crop.onPicture", "Crop on picture", symbol: "crop", #selector(toggleCropOnPicture), beside: reset))
        showPictureModes()

        func field(_ s: (key: String, name: String, side: KeyPath<Transform, Double>, across: KeyPath<Transform, Double>)) -> NSView {
            // A drag stops before nothing is left; a number that goes further is refused.
            let across = clips.map { $0.transform[keyPath: s.across] }.max() ?? 0
            let f = ScrubNumberField(value: clip.transform[keyPath: s.side] * 100, range: 0...max(0, 98 - across * 100), limits: 0...99, step: 1, unit: "%", width: 58)
            f.shy = false
            f.defaultValue = 0
            f.isMixed = mixed { $0.transform[keyPath: s.side] }
            f.setAccessibilityLabel("Crop \(s.name.lowercased())")
            register(f, s.key) { [weak self] v, final in
                guard let self else { return }
                self.set("clip.setTransform", ["ids": self.ids, s.key: .number(ScrubNumberField.clean(v / 100))], final: final)
            }
            let name = label(s.name)
            name.font = Theme.small
            let pair = NSStackView(views: [fixed(name, 44), f])
            pair.spacing = 6
            pair.alignment = .centerY
            return pair
        }
        let rows = [NSStackView(views: [field(sides[0]), field(sides[1])]), NSStackView(views: [field(sides[2]), field(sides[3])])]
        let grid = NSStackView(views: rows)
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 6
        for r in rows {
            r.distribution = .fillEqually
            r.spacing = 12
            r.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        }
        sec.addFull(card(grid, inset: 8))
        addFull(sec)
    }

    @objc func toggleCropOnPicture() {
        owner?.playerView.overlay.toggleCropMode()
    }

    /// A button that turns handles on the picture on and off, with the reason
    /// under it while it cannot.
    func pictureButton(_ key: String, _ title: String, symbol: String, _ press: Selector, beside other: NSView? = nil) -> NSView {
        let b = SoftButton(title: title, target: self, action: press)
        b.image = Theme.symbol(symbol, 11, .medium)
        b.imagePosition = .imageLeading
        b.identifier = .init(key)
        controls[key] = b
        let why = note("")
        pictureNotes[key] = why
        let row = NSStackView(views: [b] + (other.map { [$0] } ?? []) + [NSView()])
        row.spacing = 6
        let stack = NSStackView(views: [row, why])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        return stack
    }

    /// Whether handles are on the picture, or why they cannot be, without building the panel again.
    func showPictureModes() {
        guard let overlay = owner?.playerView.overlay else { return }
        for (key, mode, on) in [("crop.onPicture", PictureOverlay.Mode.crop, overlay.isCropping), ("mask.onPicture", .mask, overlay.isEditingMask)] {
            guard let b = controls[key] as? SoftButton else { continue }
            let why = overlay.problem(mode)
            b.isEnabled = why == nil
            b.look = on ? .main : .plain
            b.toolTip = why ?? (on ? "Take the handles off the picture" : "Drag on the picture itself")
            b.setAccessibilityValue(on ? "On" : "Off")
            b.setAccessibilityHelp(why)
            pictureNotes[key]?.stringValue = why ?? ""
            pictureNotes[key]?.isHidden = why == nil
        }
    }
}
