import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// The color panel: foldable look strip, Adjust / White / HSL / Style / Film /
/// Curves tabs with dirty indicators, domain color-ramp sliders, 8-dot HSL
/// picker, live-histogram curve editor, and collapsible Source settings.
@MainActor
final class InspectorView: NSView {
    weak var owner: MainWindowController?

    private let lookPopup = SoftPopUp(frame: .zero, pullsDown: false)
    /// Saved looks as pictures of the frame; the last one used is remembered.
    let gallery = LookGallery()
    private var presetsLoaded = false
    static let lastPresetKey = "color.lastPreset"
    private let enabled = Toggle(checkboxWithTitle: "", target: nil, action: nil)
    private let galleryModeButton = SoftButton(image: Theme.symbol("square.grid.2x2", 11, .medium, "Show all looks") ?? NSImage(), target: nil, action: nil)
    private var looksSection: FoldingSection!
    /// The groups of sliders, one at a time.
    private let tabs = SegmentedChoice(labels: InspectorView.tabLabels, selected: 0, height: 26)
    private var pages: [String: NSView] = [:]
    private var sliders: [String: (TrackSlider, ScrubNumberField, ParameterRow)] = [:]
    private let bandPicker = ColorBandPicker()
    private var hslSliders: [String: (TrackSlider, ScrubNumberField, ParameterRow)] = [:]
    private let rangeSlider = TrackSlider(value: 25, minValue: 5, maxValue: 90, target: nil, action: nil)
    private let rangeField = ScrubNumberField(value: 25, range: 5...90, step: 1, unit: "°", width: 52)
    private var rangeRow: ParameterRow!
    private let emptyNote = NSTextField(wrappingLabelWithString: "")
    private let shareNote = NSTextField(wrappingLabelWithString: "")
    private let content = NSStackView()
    private let gradingContainer = NSStackView()
    /// How the clip's file records color, for flat (log) footage.
    let inputPopup = SoftPopUp(frame: .zero, pullsDown: false)
    private var inputRow: NSView!
    private var sourceSection: FoldingSection!
    let curveEditor = CurveEditor()
    let curveChannel = SegmentedChoice(segments: [
        SegmentedChoice.Segment("All", swatch: CurveEditor.color(.all)),
        SegmentedChoice.Segment("R", swatch: CurveEditor.color(.red)),
        SegmentedChoice.Segment("G", swatch: CurveEditor.color(.green)),
        SegmentedChoice.Segment("B", swatch: CurveEditor.color(.blue)),
    ], selected: 0, height: 24)
    private let curvePresetPopup = SoftPopUp(frame: .zero, pullsDown: true)
    private static let channels: [ToneCurve] = [.all, .red, .green, .blue]
    private let lutName = NSTextField(labelWithString: "")
    private let lutRemove = SoftButton(image: Theme.symbol("xmark", 10, .semibold, "Remove LUT") ?? NSImage(), target: nil, action: nil)
    let glowTint = ColorSwatchField(hex: "#FFFFFF", showsAlpha: false, defaultHex: "#FFFFFF")
    private var glowTintRow: ParameterRow!

    private var project: Project?
    private var selection: [EntityID] = []
    private var look: Look?

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: building

    private func build() {
        wantsLayer = true
        layer?.backgroundColor = Theme.pane.cgColor

        lookPopup.target = self
        lookPopup.action = #selector(lookChosen)
        enabled.target = self
        enabled.action = #selector(enabledChanged)
        enabled.toolTip = "Show the clip with or without its color"
        enabled.setAccessibilityLabel("Enable color look")

        gallery.onPick = { [weak self] in self?.pick($0) }
        gallery.onHover = { [weak self] in self?.tryOn($0) }
        gallery.onRename = { [weak self] in self?.renameProfile($0) }
        gallery.onReplace = { [weak self] in self?.updateProfile($0) }
        gallery.onDelete = { [weak self] in self?.deleteProfile($0) }
        gallery.onOriginalFrame = { [weak self] img in self?.curveEditor.setHistogram(from: img) }

        galleryModeButton.look = .bare
        galleryModeButton.side = 22
        galleryModeButton.target = self
        galleryModeButton.action = #selector(toggleGalleryMode)
        galleryModeButton.toolTip = "Switch between strip and grid"

        let headerRight = NSStackView(views: [galleryModeButton, enabled])
        headerRight.spacing = 6
        headerRight.alignment = .centerY

        looksSection = FoldingSection(key: "color.looks", title: "Looks", defaultOpen: true, showDivider: false, trailing: headerRight) { [weak self] in
            self?.resetLook()
        }
        let save = button("Save…", #selector(saveProfile)), reset = button("Reset", #selector(resetLook))
        let keep = NSStackView(views: [save, reset])
        keep.spacing = 6
        looksSection.add(gallery)
        looksSection.add(keep)
        looksSection.body.spacing = 6
        gallery.widthAnchor.constraint(equalTo: looksSection.body.widthAnchor).isActive = true

        inputPopup.toolTip = "How the camera recorded color. It holds for every clip of that file and comes before the look"
        inputPopup.target = self
        inputPopup.action = #selector(inputChosen)

        func makePage() -> NSStackView {
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            return stack
        }

        // Adjust: split visually into Tone and Color sub-groups
        let adjustPage = makePage()
        let toneCard = groupCard("Tone", sliders: ["exposure", "contrast", "highlights", "shadows", "whites", "blacks"])
        let colorCard = groupCard("Color & detail", sliders: ["saturation", "vibrance", "clarity", "brightness"])
        adjustPage.addArrangedSubview(toneCard)
        adjustPage.addArrangedSubview(colorCard)
        adjustPage.setCustomSpacing(10, after: toneCard)
        toneCard.widthAnchor.constraint(equalTo: adjustPage.widthAnchor).isActive = true
        colorCard.widthAnchor.constraint(equalTo: adjustPage.widthAnchor).isActive = true
        pages["Adjust"] = adjustPage

        // White balance: prominent color-ramp tracks
        let whitePage = makePage()
        whitePage.spacing = 10
        for name in ["temperature", "tint"] {
            let r = sliderRow(name, -100...100, store: &sliders)
            whitePage.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: whitePage.widthAnchor).isActive = true
        }
        pages["White"] = whitePage

        // HSL: 8-dot palette picker + live gradient sliders
        let hslPage = makePage()
        hslPage.spacing = 8
        bandPicker.onSelect = { [weak self] _ in self?.refreshHSL() }
        bandPicker.onPickFromScreen = { [weak self] in self?.pickColor() }
        bandPicker.onRemovePicked = { [weak self] id in self?.removePicked(id: id) }
        let paletteWell = cardWrap(bandPicker, inset: 8)
        hslPage.addArrangedSubview(paletteWell)
        paletteWell.widthAnchor.constraint(equalTo: hslPage.widthAnchor).isActive = true
        for n in ["hue", "saturation", "luminance"] {
            let r = sliderRow(n, -100...100, hsl: true, store: &hslSliders)
            hslPage.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: hslPage.widthAnchor).isActive = true
        }
        rangeSlider.style = .unipolar
        rangeSlider.origin = 25
        rangeSlider.detents = [25]
        rangeSlider.coarseStep = 5
        rangeSlider.target = self
        rangeSlider.action = #selector(hslChanged(_:))
        rangeSlider.setAccessibilityLabel("Picked color reach")
        rangeField.follow(rangeSlider, unit: "°", step: 1, width: 52)
        rangeRow = ParameterRow(label: "Reach", control: rangeSlider, number: rangeField) { [weak self] in
            guard let self else { return }
            self.rangeSlider.doubleValue = 25
            self.hslChanged(self.rangeSlider)
        }
        hslPage.addArrangedSubview(rangeRow)
        rangeRow.widthAnchor.constraint(equalTo: hslPage.widthAnchor).isActive = true
        pages["HSL"] = hslPage

        // Style
        let stylePage = makePage()
        for s in Look.sliders where s.tab == "Style" {
            let r = sliderRow(s.name, s.range, store: &sliders)
            stylePage.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stylePage.widthAnchor).isActive = true
        }
        pages["Style"] = stylePage

        // Film: Grain card + Glow card
        let filmPage = makePage()
        let grainCard = groupCard("Grain", sliders: ["grain", "grainSize", "grainColor"])
        let glowCard = groupCard("Glow", sliders: ["glow", "glowThreshold", "glowSize"])
        glowTint.onChange = { [weak self] hex, final in self?.tintChanged(hex, final: final) }
        glowTintRow = ParameterRow(label: "Glow color", labelWidth: 102, control: glowTint) { [weak self] in
            self?.tintChanged(Look.neutral.glowTint, final: true)
        }
        if let stack = glowCard.subviews.first as? NSStackView {
            stack.addArrangedSubview(glowTintRow)
            glowTintRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        filmPage.addArrangedSubview(grainCard)
        filmPage.addArrangedSubview(glowCard)
        filmPage.setCustomSpacing(10, after: grainCard)
        grainCard.widthAnchor.constraint(equalTo: filmPage.widthAnchor).isActive = true
        glowCard.widthAnchor.constraint(equalTo: filmPage.widthAnchor).isActive = true
        pages["Film"] = filmPage

        // Curves + LUT
        let curvesPage = makePage()
        curvesPage.spacing = 10
        buildCurves(curvesPage)
        pages["Curves"] = curvesPage

        tabs.onSelect = { [weak self] idx in
            guard let self, Self.tabLabels.indices.contains(idx) else { return }
            self.showTab(Self.tabLabels[idx])
        }
        tabs.setAccessibilityLabel("Color category")

        // Collapsible Source section (Shared look + Camera input)
        sourceSection = FoldingSection(key: "color.source", title: "Source", defaultOpen: false, showDivider: true)
        let sharedRow = labelRow("Shared look", lookPopup)
        inputRow = labelRow("Camera", inputPopup)
        shareNote.textColor = Theme.quiet
        shareNote.font = Theme.small
        sourceSection.add(sharedRow)
        sourceSection.add(inputRow)
        sourceSection.add(shareNote)
        sharedRow.widthAnchor.constraint(equalTo: sourceSection.body.widthAnchor).isActive = true
        inputRow.widthAnchor.constraint(equalTo: sourceSection.body.widthAnchor).isActive = true

        // Assemble grading container
        gradingContainer.orientation = .vertical
        gradingContainer.alignment = .leading
        gradingContainer.spacing = 10
        let gradingViews: [NSView] = [looksSection, tabs] + Self.tabLabels.compactMap { pages[$0] } + [sourceSection]
        for v in gradingViews {
            gradingContainer.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: gradingContainer.widthAnchor).isActive = true
        }
        gradingContainer.setCustomSpacing(14, after: looksSection)
        gradingContainer.setCustomSpacing(12, after: tabs)

        emptyNote.textColor = Theme.quiet
        emptyNote.font = Theme.body
        emptyNote.isHidden = true

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 16, right: 14)
        content.addArrangedSubview(emptyNote)
        content.addArrangedSubview(gradingContainer)

        let doc = TopDownView(), scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = doc
        doc.addSubview(content)
        addSubview(scroll)
        for v in [doc, content, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: doc.leadingAnchor), content.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            content.topAnchor.constraint(equalTo: doc.topAnchor), content.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            gradingContainer.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -28),
            emptyNote.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -28),
        ])
        showTab("Adjust")
        refresh()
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

    private func groupCard(_ heading: String, sliders names: [String]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        let h = NSTextField(labelWithString: heading)
        h.font = Theme.font(11, .semibold)
        h.textColor = Theme.faint
        stack.addArrangedSubview(h)
        for name in names {
            guard let spec = Look.sliders.first(where: { $0.name == name }) else { continue }
            let r = sliderRow(spec.name, spec.range, store: &sliders)
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return cardWrap(stack, inset: 10)
    }

    private func labelRow(_ name: String, _ control: NSView) -> NSStackView {
        let l = NSTextField(labelWithString: name)
        l.font = Theme.body
        l.textColor = Theme.quiet
        l.widthAnchor.constraint(equalToConstant: 86).isActive = true
        let r = NSStackView(views: [l, control])
        r.spacing = 8
        r.alignment = .centerY
        return r
    }

    private func buildCurves(_ stack: NSStackView) {
        curveChannel.onSelect = { [weak self] idx in
            guard let self, Self.channels.indices.contains(idx) else { return }
            self.curveEditor.channel = Self.channels[idx]
        }
        curvePresetPopup.addItem(withTitle: "Presets")
        for title in ["Linear", "S-curve", "Faded film"] { curvePresetPopup.addItem(withTitle: title) }
        curvePresetPopup.target = self
        curvePresetPopup.action = #selector(curvePresetChosen)

        let topBar = NSStackView(views: [curveChannel, curvePresetPopup, button("Reset", #selector(resetCurve))])
        topBar.spacing = 6
        topBar.alignment = .centerY
        stack.addArrangedSubview(topBar)
        topBar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        curveEditor.toolTip = "Click to add a point and drag; double-click or press Delete to remove"
        curveEditor.changed = { [weak self] points, final in self?.curveChanged(points, final) }
        stack.addArrangedSubview(curveEditor)
        curveEditor.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // LUT card
        let lutIcon = NSImageView(image: Theme.symbol("cube", 12, .medium) ?? NSImage())
        lutIcon.contentTintColor = Theme.quiet
        lutName.font = Theme.body
        lutName.textColor = Theme.quiet
        lutName.lineBreakMode = .byTruncatingMiddle
        lutRemove.look = .bare
        lutRemove.side = 22
        lutRemove.target = self
        lutRemove.action = #selector(removeLUT)
        lutRemove.toolTip = "Remove LUT"

        let lutTop = NSStackView(views: [lutIcon, lutName, NSView(), button("Import…", #selector(importLUT)), lutRemove])
        lutTop.spacing = 6
        lutTop.alignment = .centerY

        let lutStack = NSStackView(views: [lutTop])
        lutStack.orientation = .vertical
        lutStack.alignment = .leading
        lutStack.spacing = 8
        if let spec = Look.sliders.first(where: { $0.name == "lutAmount" }) {
            let r = sliderRow(spec.name, spec.range, unit: "%", store: &sliders)
            lutStack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: lutStack.widthAnchor).isActive = true
        }
        lutTop.widthAnchor.constraint(equalTo: lutStack.widthAnchor).isActive = true
        let lutCard = cardWrap(lutStack, inset: 10)
        stack.addArrangedSubview(lutCard)
        lutCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func button(_ t: String, _ a: Selector) -> SoftButton {
        SoftButton(title: t, target: self, action: a)
    }

    private func sliderRow(_ name: String, _ range: ClosedRange<Double>, hsl: Bool = false, unit: String = "",
                           store: inout [String: (TrackSlider, ScrubNumberField, ParameterRow)]) -> ParameterRow {
        let start = hsl ? 0 : Look.start(name)
        let s = TrackSlider(value: start, minValue: range.lowerBound, maxValue: range.upperBound, target: self,
                            action: hsl ? #selector(hslChanged(_:)) : #selector(sliderChanged(_:)))
        s.identifier = NSUserInterfaceItemIdentifier(name)
        s.isContinuous = true
        s.origin = start
        s.fineStep = 1
        s.coarseStep = name == "glowThreshold" ? 5 : 10
        s.style = Self.trackStyle(for: name)
        s.setAccessibilityLabel(Self.display(name))

        let field = ScrubNumberField(value: start, range: range, step: 1, unit: unit, width: 46)
        field.follow(s, unit: unit, step: 1, width: 46)
        field.setAccessibilityLabel("\(Self.display(name)) value")

        let row = ParameterRow(label: Self.display(name), symbol: Self.symbol(for: name), labelWidth: 102, control: s, number: field) { [weak self] in
            guard let self else { return }
            s.doubleValue = start
            field.value = start
            if hsl { self.hslChanged(s) } else { self.sliderChanged(s) }
        }
        store[name] = (s, field, row)
        return row
    }

    private static func trackStyle(for name: String) -> TrackSlider.TrackStyle {
        switch name {
        case "temperature":
            return .gradient([NSColor(srgbRed: 0.29, green: 0.55, blue: 1.0, alpha: 1),
                              NSColor(white: 0.52, alpha: 1),
                              NSColor(srgbRed: 1.0, green: 0.70, blue: 0.28, alpha: 1)])
        case "tint":
            return .gradient([NSColor(srgbRed: 0.30, green: 0.85, blue: 0.39, alpha: 1),
                              NSColor(white: 0.52, alpha: 1),
                              NSColor(srgbRed: 0.88, green: 0.34, blue: 0.76, alpha: 1)])
        case "exposure":
            return .gradient([NSColor(white: 0.18, alpha: 1), NSColor(white: 0.44, alpha: 1), NSColor(white: 0.86, alpha: 1)])
        case "saturation":
            return .gradient([NSColor(white: 0.42, alpha: 1),
                              NSColor(srgbRed: 0.92, green: 0.42, blue: 0.46, alpha: 1),
                              NSColor(srgbRed: 0.96, green: 0.74, blue: 0.28, alpha: 1),
                              NSColor(srgbRed: 0.32, green: 0.78, blue: 0.52, alpha: 1),
                              NSColor(srgbRed: 0.34, green: 0.62, blue: 0.96, alpha: 1)])
        case "vibrance":
            return .gradient([NSColor(white: 0.42, alpha: 1),
                              NSColor(srgbRed: 0.42, green: 0.66, blue: 0.96, alpha: 1),
                              NSColor(srgbRed: 0.98, green: 0.67, blue: 0.34, alpha: 1)])
        case "fade":
            return .gradient([NSColor(white: 0.12, alpha: 1), NSColor(white: 0.54, alpha: 1)])
        case "grainColor":
            return .gradient([NSColor(white: 0.45, alpha: 1),
                              NSColor(srgbRed: 0.85, green: 0.45, blue: 0.55, alpha: 1),
                              NSColor(srgbRed: 0.45, green: 0.72, blue: 0.92, alpha: 1)])
        case "glowThreshold":
            return .gradient([NSColor(white: 0.20, alpha: 1), NSColor(white: 0.88, alpha: 1)])
        case "sharpen", "noiseReduction", "vignette", "grain", "grainSize", "glow":
            return .unipolar
        case "glowSize", "lutAmount":
            return .neutral
        default:
            return .neutral
        }
    }

    /// Icons only where the symbol is recognized faster than the word.
    private static func symbol(for name: String) -> String? {
        switch name {
        case "exposure": "plusminus.circle"
        case "contrast": "circle.righthalf.filled"
        case "highlights": "sun.max"
        case "shadows": "moon"
        case "saturation": "drop.halffull"
        case "temperature": "thermometer.medium"
        case "tint": "eyedropper.halffull"
        case "grain": "film"
        case "glow": "rays"
        default: nil
        }
    }

    static func display(_ name: String) -> String {
        ["noiseReduction": "Noise", "grainSize": "Grain size", "grainColor": "Grain color", "glowThreshold": "Glow from",
         "glowSize": "Glow size", "lutAmount": "LUT amount"][name] ?? name.prefix(1).uppercased() + name.dropFirst()
    }

    var shownLook: Look? { look }
    nonisolated static let tabLabels = ["Adjust", "White", "HSL", "Style", "Film", "Curves"]

    func showTab(_ label: String) {
        guard let i = Self.tabLabels.firstIndex(of: label) else { return }
        tabs.selectedIndex = i
        for (name, page) in pages { page.isHidden = name != label }
    }

    // MARK: state

    func update(project p: Project?, selection: [EntityID]) {
        project = p
        self.selection = selection
        if !presetsLoaded { refreshPresets() }
        refresh()
    }

    /// True when the first selected clip is a visual clip (not audio-only).
    private var selectedHasVideo: Bool {
        guard let p = project, let first = selection.first, let (t, c) = try? p.locate(clip: first) else { return false }
        let clip = p.tracks[t].clips[c]
        guard p.tracks[t].kind != .audio, let a = try? p.asset(clip.asset) else { return false }
        return a.info.video != nil
    }

    /// The look of the first selected clip (its own, else its track's).
    private func currentLook() -> Look? {
        guard let p = project, let first = selection.first, let (t, c) = try? p.locate(clip: first) else { return nil }
        let clip = p.tracks[t].clips[c]
        guard let id = clip.look ?? p.tracks[t].look else { return nil }
        return p.looks.first { $0.id == id }
    }

    private func refresh() {
        look = currentLook()
        let hasProject = project != nil
        let hasClip = !selection.isEmpty && hasProject
        let canColor = hasClip && selectedHasVideo

        gradingContainer.isHidden = !canColor
        emptyNote.isHidden = canColor
        if !canColor {
            emptyNote.stringValue = !hasProject
                ? "Open or create a project to adjust color."
                : !hasClip
                    ? "Select a video clip to adjust its color and light."
                    : "Audio clips don't have color settings."
            gallery.show(on: nil, chosen: nil)
            return
        }

        let sharers = project?.tracks.reduce(0) { n, t in n + t.clips.filter { look != nil && ($0.look ?? t.look) == look?.id }.count } ?? 0
        lookPopup.removeAllItems()
        lookPopup.addItem(withTitle: "None")
        for l in project?.looks ?? [] {
            lookPopup.addItem(withTitle: l.name)
            lookPopup.lastItem?.representedObject = l.id.raw
        }
        lookPopup.addItem(withTitle: "New look")
        if let look, let i = (project?.looks.firstIndex { $0.id == look.id }) { lookPopup.selectItem(at: i + 1) }
        else { lookPopup.selectItem(at: 0) }
        enabled.state = (look?.enabled ?? true) ? .on : .off

        for (name, (s, field, row)) in sliders where TrackSlider.isFinal(s) {
            let value = look?[slider: name] ?? Look.start(name)
            s.doubleValue = value
            field.value = value
            row.isModified = abs(value - Look.start(name)) > 0.001
        }
        // Dim Film sub-controls when Grain or Glow is 0
        let grainOn = (look?.grain ?? 0) > 0
        sliders["grainSize"]?.2.isEnabled = grainOn
        sliders["grainColor"]?.2.isEnabled = grainOn
        let glowOn = (look?.glow ?? 0) > 0
        sliders["glowThreshold"]?.2.isEnabled = glowOn
        sliders["glowSize"]?.2.isEnabled = glowOn
        glowTintRow.isEnabled = glowOn

        let hasLUT = look?.lut != nil
        lutName.stringValue = look?.lut?.name ?? "No LUT loaded"
        lutName.toolTip = look?.lut?.name
        lutRemove.isHidden = !hasLUT
        sliders["lutAmount"]?.2.isEnabled = hasLUT

        if !curveEditor.isDragging { curveEditor.curves = look?.curves ?? [:] }
        for (i, ch) in Self.channels.enumerated() {
            let pts = look?.curves[ch.rawValue]
            curveChannel.setIndicatorDot(pts != nil && pts != [[0, 0], [1, 1]], at: i)
        }

        let tintHex = look?.glowTint ?? Look.neutral.glowTint
        if glowTint.isFinal { glowTint.hex = tintHex }
        glowTintRow.isModified = tintHex.uppercased() != Look.neutral.glowTint.uppercased()

        let input = clipFile?.input
        inputPopup.removeAllItems()
        inputPopup.addItems(withTitles: ["Standard color", "DJI D-Log M", "Log, with a LUT…"])
        if input?.kind == .lut { inputPopup.addItem(withTitle: "LUT: \(input?.lut?.name ?? "")") }
        inputPopup.selectItem(at: input == nil ? 0 : input?.kind == .dlogm ? 1 : 3)
        inputRow.isHidden = clipFile == nil
        shareNote.stringValue = sharers > 1 ? "\(sharers) clips share this look and change together." : ""
        shareNote.isHidden = shareNote.stringValue.isEmpty
        sourceSection.isDirty = input != nil || sharers > 1

        // HSL picker state
        var modifiedBands = Set<HSLBand>()
        for b in HSLBand.allCases where !(look?.band(b).isZero ?? true) { modifiedBands.insert(b) }
        bandPicker.modifiedBands = modifiedBands
        bandPicker.pickedColors = look?.picked ?? []
        refreshHSL()

        updateTabDirtyDots()
        gallery.show(on: frameForLooks, chosen: look?.name)
    }

    private func updateTabDirtyDots() {
        func tabDirty(_ tab: String) -> Bool {
            guard let look else { return false }
            switch tab {
            case "Adjust":
                return Look.sliders.filter { $0.tab == "Adjust" }.contains { abs(look[slider: $0.name] - Look.start($0.name)) > 0.001 }
            case "White":
                return abs(look.temperature) > 0.001 || abs(look.tint) > 0.001
            case "HSL":
                return HSLBand.allCases.contains { !look.band($0).isZero } || !look.picked.isEmpty
            case "Style":
                return Look.sliders.filter { $0.tab == "Style" }.contains { abs(look[slider: $0.name] - Look.start($0.name)) > 0.001 }
            case "Film":
                return Look.sliders.filter { $0.tab == "Film" }.contains { abs(look[slider: $0.name] - Look.start($0.name)) > 0.001 }
                    || look.glowTint.uppercased() != Look.neutral.glowTint.uppercased()
            case "Curves":
                return !look.curves.isEmpty || look.lut != nil
            default:
                return false
            }
        }
        var anyDirty = false
        for (i, label) in Self.tabLabels.enumerated() {
            let dirty = tabDirty(label)
            tabs.setIndicatorDot(dirty, at: i)
            if dirty { anyDirty = true }
        }
        looksSection.isDirty = anyDirty || look != nil
    }

    private func refreshHSL() {
        let picked = pickedSelection()
        let band = selectedBand()
        let adj: HSLAdjust = picked?.adjust ?? look?.band(band ?? .red) ?? HSLAdjust()

        // Update live HSL gradient tracks to reflect selected band/picked hue
        let hueDeg: Double
        if let picked, let rgb = picked.rgb {
            hueDeg = ControlDraw.hueDegrees(of: NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        } else {
            hueDeg = (band ?? .red).hue
        }
        hslSliders["hue"]?.0.style = .gradient(ControlDraw.hslHueRamp(hueDeg))
        hslSliders["saturation"]?.0.style = .gradient(ControlDraw.hslSaturationRamp(hueDeg))
        hslSliders["luminance"]?.0.style = .gradient(ControlDraw.hslLuminanceRamp(hueDeg))

        for (name, value) in [("hue", adj.hue), ("saturation", adj.saturation), ("luminance", adj.luminance)]
            where TrackSlider.isFinal(hslSliders[name]?.0) {
            hslSliders[name]?.0.doubleValue = value
            hslSliders[name]?.1.value = value
            hslSliders[name]?.2.isModified = abs(value) > 0.001
        }
        // Hide Reach completely unless a picked color is active.
        rangeRow.isHidden = picked == nil
        if let picked {
            rangeSlider.doubleValue = picked.range
            rangeField.value = picked.range
            rangeRow.isModified = abs(picked.range - 25) > 0.001
        }
    }

    private func selectedBand() -> HSLBand? {
        if case .band(let b) = bandPicker.selection { return b }
        return nil
    }

    private func pickedSelection() -> PickedColor? {
        guard case .picked(let id) = bandPicker.selection else { return nil }
        return look?.picked.first { $0.id == id }
    }

    // MARK: actions

    @objc private func toggleGalleryMode() {
        gallery.layoutMode = gallery.layoutMode == .strip ? .grid : .strip
        let isGrid = gallery.layoutMode == .grid
        galleryModeButton.image = Theme.symbol(isGrid ? "rectangle.grid.1x2" : "square.grid.2x2", 11, .medium, isGrid ? "Compact strip" : "Expand grid")
        galleryModeButton.toolTip = isGrid ? "Show compact strip" : "Expand look grid"
    }

    /// The look being made for a drag that started on a clip without one.
    private var creatingLook: Task<String?, Never>?

    private func startLookOnce() {
        guard look == nil, creatingLook == nil, !selection.isEmpty else { return }
        creatingLook = Task { await self.makeLook() }
    }

    private func ensureLook() async -> String? {
        if let look { return look.id.raw }
        if let c = creatingLook {
            let id = await c.value
            creatingLook = nil
            return id
        }
        return await makeLook()
    }

    private func makeLook() async -> String? {
        guard let owner, !selection.isEmpty else { return nil }
        let id = "look_" + IDGenerator.newSeed()
        await owner.runTool("batch.apply", .object(["commands": .array([
            .object(["name": .string("look.create"), "args": .object(["id": .string(id)])]),
            .object(["name": .string("look.assign"), "args": .object(["look": .string(id), "clips": .array(selection.map { .string($0.raw) })])]),
        ])]))
        return id
    }

    private func previewProject(_ change: (inout Look) -> Void) -> Project? {
        guard var p = project, !selection.isEmpty else { return nil }
        if let look, let i = p.looks.firstIndex(where: { $0.id == look.id }) {
            change(&p.looks[i])
        } else {
            var l = Look(id: "look_preview", name: "preview")
            change(&l)
            p.looks.append(l)
            for id in selection { if let (t, c) = try? p.locate(clip: id) { p.tracks[t].clips[c].look = l.id } }
        }
        return p
    }

    @objc private func sliderChanged(_ s: NSSlider) {
        guard let name = s.identifier?.rawValue else { return }
        let value = s.doubleValue.rounded()
        sliders[name]?.1.value = value
        sliders[name]?.2.isModified = abs(value - Look.start(name)) > 0.001
        let current = look?[slider: name] ?? Look.start(name)
        guard TrackSlider.isFinal(s) else {
            if look == nil, value == current { return }
            startLookOnce()
            if look != nil, let p = previewProject({ $0[slider: name] = value }) { owner?.preview(p) }
            return
        }
        if value == current, creatingLook == nil { owner?.endPreview(); return }
        Task {
            guard let id = await ensureLook() else { return }
            await owner?.runTool("look.update", .object(["id": .string(id), name: .number(value)]))
            owner?.endPreview()
        }
    }

    /// The file of the first selected clip, when it is footage.
    private var clipFile: MediaAsset? {
        guard let p = project, let first = selection.first, let (t, c) = try? p.locate(clip: first),
              let a = p.media.first(where: { $0.id == p.tracks[t].clips[c].asset }), a.info.video != nil, a.layer == nil, !a.isHyperFrames else { return nil }
        return a
    }

    @objc private func inputChosen() {
        guard let p = project else { return }
        let files = Set(selection.compactMap { id in (try? p.locate(clip: id)).map { p.tracks[$0.track].clips[$0.clip].asset } })
        let media = JSONValue.array(p.media.filter { files.contains($0.id) && $0.info.video != nil }.map { .string($0.id.raw) })
        switch inputPopup.indexOfSelectedItem {
        case 0: Task { await owner?.runTool("media.setInput", .object(["media": media, "input": .string("normal")])) }
        case 1: Task { await owner?.runTool("media.setInput", .object(["media": media, "input": .string("dlogm")])) }
        case 2:
            guard let path = Self.chooseCube("Choose the LUT made for the camera") else { refresh(); return }
            Task { await owner?.runTool("media.setInput", .object(["media": media, "input": .string("lut"), "path": .string(path)])); refresh() }
        default: break
        }
    }

    private static func chooseCube(_ message: String) -> String? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    @objc private func importLUT() {
        guard !selection.isEmpty, let path = Self.chooseCube("Choose a .cube file for this look") else { return }
        Task { await setLUT(path) }
    }

    func setLUT(_ path: String?) async {
        guard let id = await ensureLook() else { return }
        await owner?.runTool("look.setLUT", .object(["look": .string(id), "path": path.map { .string($0) } ?? .null]))
    }

    @objc private func removeLUT() { Task { await setLUT(nil) } }

    @objc private func curvePresetChosen() {
        let idx = curvePresetPopup.indexOfSelectedItem
        guard idx > 0 else { return }
        let pts: [[Double]] = switch idx {
        case 1: [] // Linear (reset)
        case 2: [[0, 0], [0.25, 0.19], [0.75, 0.81], [1, 1]] // S-curve
        case 3: [[0, 0.08], [0.25, 0.24], [0.75, 0.78], [1, 0.94]] // Faded film
        default: []
        }
        let ch = curveEditor.channel.rawValue
        Task {
            guard let id = await ensureLook() else { return }
            let val: JSONValue = .array(pts.map { .array($0.map { .number($0) }) })
            await owner?.runTool("look.update", .object(["id": .string(id), "curves": .object([ch: val])]))
        }
    }

    @objc private func resetCurve() {
        guard let look, look.curves[curveEditor.channel.rawValue] != nil else { return }
        Task { await owner?.runTool("look.update", .object(["id": .string(look.id.raw), "curves": .object([curveEditor.channel.rawValue: .array([])])])) }
    }

    private func curveChanged(_ points: [[Double]], _ final: Bool) {
        let name = curveEditor.channel.rawValue
        guard final else {
            startLookOnce()
            if look != nil, let p = previewProject({ $0.curves[name] = points }) { owner?.preview(p) }
            return
        }
        Task {
            defer { owner?.endPreview() }
            guard let id = await ensureLook(), look?.curves[name] ?? [[0, 0], [1, 1]] != points else { return }
            await owner?.runTool("look.update", .object(["id": .string(id), "curves": .object([name: .array(points.map { .array($0.map { .number($0) }) })])]))
        }
    }

    private func tintChanged(_ hex: String, final: Bool) {
        glowTintRow.isModified = hex.uppercased() != Look.neutral.glowTint.uppercased()
        if !final {
            startLookOnce()
            if look != nil, let p = previewProject({ $0.glowTint = hex }) { owner?.preview(p) }
            return
        }
        Task {
            guard let id = await ensureLook() else { return }
            await owner?.runTool("look.update", .object(["id": .string(id), "glowTint": .string(hex)]))
            owner?.endPreview()
        }
    }

    @objc private func hslChanged(_ s: NSSlider) {
        if let name = s.identifier?.rawValue {
            let v = s.doubleValue.rounded()
            hslSliders[name]?.1.value = v
            hslSliders[name]?.2.isModified = abs(v) > 0.001
        }
        if s === rangeSlider {
            let r = s.doubleValue.rounded()
            rangeField.value = r
            rangeRow.isModified = abs(r - 25) > 0.001
        }
        let h = hslSliders["hue"]!.0.doubleValue.rounded(), sa = hslSliders["saturation"]!.0.doubleValue.rounded()
        let l = hslSliders["luminance"]!.0.doubleValue.rounded(), range = rangeSlider.doubleValue.rounded()
        let picked = pickedSelection(), band = selectedBand()
        guard TrackSlider.isFinal(s) else {
            startLookOnce()
            if look != nil, picked == nil, let band, let p = previewProject({ $0.hsl[band.rawValue] = HSLAdjust(hue: h, saturation: sa, luminance: l) }) {
                owner?.preview(p)
            }
            return
        }
        Task {
            defer { owner?.endPreview() }
            guard let id = await ensureLook() else { return }
            if let picked {
                await owner?.runTool("look.updatePickedColor", .object(["look": .string(id), "id": .string(picked.id.raw),
                    "hue": .number(h), "saturation": .number(sa), "luminance": .number(l), "range": .number(range)]))
            } else if let band {
                await owner?.runTool("look.update", .object(["id": .string(id), "hsl": .object([band.rawValue: .object([
                    "hue": .number(h), "saturation": .number(sa), "luminance": .number(l)])])]))
            }
        }
    }

    @objc private func lookChosen() {
        guard let owner, !selection.isEmpty else { return }
        let ids = JSONValue.array(selection.map { .string($0.raw) })
        if lookPopup.indexOfSelectedItem == 0 {
            Task { await owner.runTool("look.assign", .object(["clips": ids])) }
        } else if lookPopup.titleOfSelectedItem == "New look" {
            look = nil
            Task { _ = await ensureLook() }
        } else if let id = lookPopup.selectedItem?.representedObject as? String {
            Task { await owner.runTool("look.assign", .object(["look": .string(id), "clips": ids])) }
        }
    }

    @objc private func enabledChanged() {
        guard let look else { return }
        let on = enabled.state == .on
        Task { await owner?.runTool("look.update", .object(["id": .string(look.id.raw), "enabled": .bool(on)])) }
    }

    @objc private func resetLook() {
        guard let look else { return }
        var args: [String: JSONValue] = ["id": .string(look.id.raw)]
        for s in Look.sliders { args[s.name] = .number(Look.start(s.name)) }
        args["glowTint"] = .string(Look.neutral.glowTint)
        args["curves"] = .object(Dictionary(uniqueKeysWithValues: ToneCurve.allCases.map { ($0.rawValue, JSONValue.array([])) }))
        args["hsl"] = .object(Dictionary(uniqueKeysWithValues: HSLBand.allCases.map {
            ($0.rawValue, JSONValue.object(["hue": .number(0), "saturation": .number(0), "luminance": .number(0)]))
        }))
        Task {
            if look.lut != nil { await setLUT(nil) }
            await owner?.runTool("look.update", .object(args))
        }
    }

    @objc private func pickColor() {
        NSColorSampler().show { [weak self] color in
            guard let self, let c = color?.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            Task { @MainActor in
                guard let id = await self.ensureLook() else { return }
                await self.owner?.runTool("look.addPickedColor", .object(["look": .string(id), "color": .string(hex)]))
            }
        }
    }

    private func removePicked(id: EntityID) {
        guard let look else { return }
        Task { await owner?.runTool("look.removePickedColor", .object(["look": .string(look.id.raw), "id": .string(id.raw)])) }
    }

    // MARK: presets

    func refreshPresets(select wanted: String? = nil) {
        guard let owner else { return }
        presetsLoaded = true
        Task {
            let list = await owner.callTool("look.listProfiles", .object([:]))
            func names(_ k: String) -> [String] { list?[k]?.arrayValue?.compactMap(\.stringValue) ?? [] }
            let editor = owner.runtime.editor
            gallery.set(own: names("profiles"), builtIn: names("builtIn")) { try? ToolCatalog.profile(editor, $0) }
            let keep = wanted ?? UserDefaults.standard.string(forKey: Self.lastPresetKey)
            if let keep, gallery.names.contains(keep) { gallery.selected = keep }
        }
    }

    var selectedPreset: String? { gallery.selected }

    private var frameForLooks: LookGallery.Frame? {
        guard let owner, let p = project, let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return nil }
        let clip = p.tracks[t].clips[c]
        guard let a = try? p.asset(clip.asset), a.info.video != nil, p.tracks[t].kind != .audio else { return nil }
        let head = owner.timeline.playhead, at = head >= clip.start && head < clip.end ? head - clip.start : Time(ticks: clip.duration.ticks / 2)
        return LookGallery.Frame(project: p, clip: clip, track: t, at: at, media: owner.runtime.media)
    }

    private func tryOn(_ name: String?) {
        guard let owner, !owner.runtime.player.isPlaying else { return }
        guard let name, let l = gallery.look(name), l.lut == nil, var p = project, !selection.isEmpty else { owner.endPreview(); return }
        var shown = l
        shown.id = "look_tried"
        p.looks.append(shown)
        for id in selection { if let (t, c) = try? p.locate(clip: id) { p.tracks[t].clips[c].look = shown.id } }
        owner.preview(p)
    }

    private func pick(_ name: String?) {
        guard let owner, !selection.isEmpty else { return }
        owner.endPreview()
        let ids = JSONValue.array(selection.map { .string($0.raw) })
        guard let name else { Task { await owner.runTool("look.assign", .object(["clips": ids])) }; return }
        if let saved = gallery.look(name), saved.lut == nil, let same = project?.looks.first(where: { l in
            var l = l
            l.id = saved.id
            return l == saved
        }) {
            remember(name)
            gallery.selected = name
            Task { await owner.runTool("look.assign", .object(["look": .string(same.id.raw), "clips": ids])) }
            return
        }
        gallery.selected = name
        loadProfile()
    }

    private func remember(_ name: String?) {
        UserDefaults.standard.set(name, forKey: Self.lastPresetKey)
    }

    private func ask(_ title: String, _ value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let v = field.stringValue.trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? nil : v
    }

    @objc func saveProfile() {
        guard let look else { owner?.show("Change the clip's color first, then save it as a look"); return }
        guard let name = ask("Name this look", look.name) else { return }
        Task { await savePreset(name, replace: false) }
    }

    func savePreset(_ name: String, replace: Bool) async {
        guard let look, let owner else { return }
        guard await owner.callTool("look.saveProfile", .object(["look": .string(look.id.raw), "name": .string(name), "replace": .bool(replace)])) != nil else { return }
        remember(name)
        refreshPresets(select: name)
        owner.show("Saved the look \(name)")
    }

    private func updateProfile(_ name: String) {
        guard look != nil else { owner?.show("Select a clip whose color you changed first"); return }
        let a = NSAlert()
        a.messageText = "Replace \"\(name)\" with the color of this clip?"
        a.addButton(withTitle: "Replace")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Task { await savePreset(name, replace: true) }
    }

    private func renameProfile(_ name: String) {
        guard let owner, let new = ask("Rename the look", name), new != name else { return }
        Task {
            guard await owner.callTool("look.renameProfile", .object(["name": .string(name), "newName": .string(new)])) != nil else { return }
            remember(new)
            refreshPresets(select: new)
        }
    }

    private func deleteProfile(_ name: String) {
        let a = NSAlert()
        a.messageText = "Move the look \"\(name)\" to the Trash?"
        a.informativeText = "Clips that use it keep their color."
        a.addButton(withTitle: "Move to Trash")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Task { await deletePreset(name) }
    }

    func deletePreset(_ name: String) async {
        guard await owner?.callTool("look.deleteProfile", .object(["name": .string(name)])) != nil else { return }
        if UserDefaults.standard.string(forKey: Self.lastPresetKey) == name { remember(nil) }
        refreshPresets()
    }

    @objc func loadProfile() {
        guard let owner, let name = selectedPreset else { owner?.show("no saved looks yet"); return }
        guard !selection.isEmpty else { owner.show("select a clip first"); return }
        let ids = JSONValue.array(selection.map { .string($0.raw) })
        remember(name)
        Task { await owner.runTool("look.loadProfile", .object(["name": .string(name), "clips": ids])) }
    }
}
