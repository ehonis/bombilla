import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// The color panel: foldable look strip, Adjust / White / HSL / Style / Film /
/// Curves tabs with dirty indicators, domain color-ramp sliders, 8-dot HSL
/// picker, live-histogram curve editor, and collapsible Source settings.
@MainActor
final class InspectorView: NSView, HoldsControls {
    weak var owner: MainWindowController?

    let lookPopup = SoftPopUp(frame: .zero, pullsDown: false)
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
    private let rangeField = ScrubNumberField(value: 25, unit: "°", width: 46)
    private var rangeRow: ParameterRow!
    private let emptyNote = NSTextField(wrappingLabelWithString: "")
    private lazy var reset = button("Reset grade", #selector(resetLook))
    private lazy var save = button("Save…", #selector(saveProfile))
    private lazy var resetChannel = button("Reset channel", #selector(resetCurve))
    /// Who else changes with this clip, and the way out of it.
    let sharing = SharingMenu()
    /// The film without its grades for as long as it is held.
    let hold = HoldButton(image: Theme.symbol("square.split.2x1", 11, .medium, "See the original") ?? NSImage(), target: nil, action: nil)
    let waveform = WaveformView()
    private var pendingSample: (look: String, color: EntityID)?
    private let shareNote = NSTextField(wrappingLabelWithString: "")
    private let mixedNote = NSTextField(wrappingLabelWithString: "")
    private let content = NSStackView()
    private let gradingContainer = NSStackView()
    /// How the clip's file records color, for flat (log) footage.
    let inputPopup = SoftPopUp(frame: .zero, pullsDown: false)
    private var inputRow: NSView!
    private var sourceSection: FoldingSection!
    let curveEditor = CurveEditor()
    let curveChannel = SegmentedChoice(segments: [
        SegmentedChoice.Segment("All"),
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

        sharing.onSeparate = { [weak self] in self?.separate() }
        sharing.onReveal = { [weak self] in self?.revealSource() }
        hold.look = .bare
        hold.side = 22
        hold.setAccessibilityLabel("See the original")
        hold.onHold = { [weak self] in self?.owner?.look(without: $0) }
        let headerRight = NSStackView(views: [sharing, hold, galleryModeButton, enabled])
        headerRight.spacing = 6
        headerRight.alignment = .centerY

        looksSection = FoldingSection(key: "color.looks", title: "Looks", defaultOpen: true, showDivider: false, trailing: headerRight) { [weak self] in
            self?.resetLook()
        }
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
        let whiteCard = groupCard(nil, sliders: ["temperature", "tint"])
        whitePage.addArrangedSubview(whiteCard)
        whiteCard.widthAnchor.constraint(equalTo: whitePage.widthAnchor).isActive = true
        pages["White"] = whitePage

        // HSL: 8-dot palette picker + live gradient sliders
        let hslPage = makePage()
        hslPage.spacing = 8
        bandPicker.onSelect = { [weak self] _ in self?.refreshHSL() }
        bandPicker.onPickFromScreen = { [weak self] in self?.pickColor() }
        bandPicker.onRemovePicked = { [weak self] id in self?.removePicked(id: id) }
        let paletteWell = ControlPanel.card(bandPicker, inset: 8), hslRows = Self.cardStack()
        hslPage.addArrangedSubview(paletteWell)
        paletteWell.widthAnchor.constraint(equalTo: hslPage.widthAnchor).isActive = true
        for n in ["hue", "saturation", "luminance"] {
            let r = sliderRow(n, -100...100, hsl: true, store: &hslSliders)
            hslRows.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: hslRows.widthAnchor).isActive = true
        }
        rangeSlider.style = .unipolar
        rangeSlider.origin = 25
        rangeSlider.detents = [25]
        rangeSlider.coarseStep = 5
        rangeSlider.target = self
        rangeSlider.action = #selector(hslChanged(_:))
        rangeSlider.setAccessibilityLabel("Picked color reach")
        rangeField.follow(rangeSlider, unit: "°", step: 1, limits: 5...90)
        rangeSlider.identifier = .init("reach")
        rangeRow = ParameterRow(label: "Reach", labelWidth: 102, control: rangeSlider, number: rangeField) { [weak self] in
            guard let self else { return }
            self.rangeSlider.doubleValue = 25
            self.hslChanged(self.rangeSlider)
        }
        hslRows.addArrangedSubview(rangeRow)
        rangeRow.widthAnchor.constraint(equalTo: hslRows.widthAnchor).isActive = true
        let hslCard = ControlPanel.card(hslRows)
        hslPage.addArrangedSubview(hslCard)
        hslCard.widthAnchor.constraint(equalTo: hslPage.widthAnchor).isActive = true
        pages["HSL"] = hslPage

        // Style
        let stylePage = makePage()
        let styleCard = groupCard(nil, sliders: Look.sliders.filter { $0.tab == "Style" }.map(\.name))
        stylePage.addArrangedSubview(styleCard)
        styleCard.widthAnchor.constraint(equalTo: stylePage.widthAnchor).isActive = true
        pages["Style"] = stylePage

        // Film: Grain card + Glow card
        let filmPage = makePage()
        let grainCard = groupCard("Grain", sliders: ["grain", "grainSize", "grainColor"])
        let glowCard = groupCard("Glow", sliders: ["glow", "glowThreshold", "glowSize"])
        glowTint.onChange = { [weak self] hex, final in self?.tintChanged(hex, final: final) }
        glowTintRow = ParameterRow(label: "Color", name: "Glow color", labelWidth: 102, control: glowTint) { [weak self] in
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
        tabs.onResetSegment = { [weak self] i in self?.resetGrade(ResetLook.Tab.allCases[i]) }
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
        mixedNote.font = Theme.small
        mixedNote.textColor = Theme.quiet
        // Folded away is hidden, and stays so.
        let brightness = FoldingSection(key: "color.waveform", title: "Levels", defaultOpen: true, showDivider: false)
        brightness.addFull(waveform)
        waveform.onWant = { [weak self] in self?.owner?.runtime.player.redrawFrame() }
        waveform.standsAt = { [weak self] in self?.owner.flatMap { $0.runtime.player.isPlaying ? nil : $0.runtime.player.currentTime } }
        let gradingViews: [NSView] = [mixedNote, looksSection, brightness, tabs] + Self.tabLabels.compactMap { pages[$0] } + [sourceSection]
        for v in gradingViews {
            gradingContainer.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: gradingContainer.widthAnchor).isActive = true
        }
        gradingContainer.setCustomSpacing(14, after: brightness)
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

    /// Rows of sliders, 32 pt from one to the next in every tab.
    private static func cardStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    private func groupCard(_ heading: String?, sliders names: [String]) -> NSView {
        let stack = Self.cardStack()
        if let heading {
            let h = NSTextField(labelWithString: heading)
            h.font = Theme.font(11, .semibold)
            h.textColor = Theme.cardCaption
            stack.addArrangedSubview(h)
        }
        for name in names {
            guard let spec = Look.sliders.first(where: { $0.name == name }) else { continue }
            let r = sliderRow(spec.name, spec.range, store: &sliders)
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return ControlPanel.card(stack)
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
            self.showReset()
        }
        curvePresetPopup.addItem(withTitle: "Presets")
        for title in ["Linear", "S-curve", "Faded film"] { curvePresetPopup.addItem(withTitle: title) }
        curvePresetPopup.target = self
        curvePresetPopup.action = #selector(curvePresetChosen)

        let topBar = NSStackView(views: [curveChannel, curvePresetPopup, resetChannel])
        topBar.spacing = 6
        topBar.alignment = .centerY
        stack.addArrangedSubview(topBar)
        topBar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        curveEditor.toolTip = "Click to add a point and drag; double-click or press Delete to remove"
        curveEditor.changed = { [weak self] points, final in self?.curveChanged(points, final) }
        stack.addArrangedSubview(curveEditor)
        curveEditor.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // LUT card
        lutName.font = Theme.body
        lutName.textColor = Theme.quiet
        lutName.lineBreakMode = .byTruncatingMiddle
        lutRemove.look = .bare
        lutRemove.side = 22
        lutRemove.target = self
        lutRemove.action = #selector(removeLUT)
        lutRemove.toolTip = "Remove LUT"

        let lutTop = NSStackView(views: [lutName, NSView(), button("Import…", #selector(importLUT)), lutRemove])
        lutTop.spacing = 6
        lutTop.alignment = .centerY

        let lutStack = NSStackView(views: [lutTop])
        lutStack.orientation = .vertical
        lutStack.alignment = .leading
        lutStack.spacing = 6
        if let spec = Look.sliders.first(where: { $0.name == "lutAmount" }) {
            let r = sliderRow(spec.name, spec.range, unit: "%", store: &sliders)
            lutStack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: lutStack.widthAnchor).isActive = true
        }
        lutTop.widthAnchor.constraint(equalTo: lutStack.widthAnchor).isActive = true
        let lutCard = ControlPanel.card(lutStack)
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

        let field = ScrubNumberField(width: 46)
        field.follow(s, unit: unit, step: 1, limits: range)
        field.setAccessibilityLabel("\(Self.display(name)) value")

        let symbols = ["exposure": "plusminus.circle", "contrast": "circle.lefthalf.filled",
                       "highlights": "sun.max", "shadows": "moon.fill", "whites": "circle.fill", "blacks": "circle",
                       "saturation": "drop.fill", "vibrance": "drop.halffull", "clarity": "aqi.medium", "brightness": "sun.min"]
        let row = ParameterRow(label: Self.inCard[name] ?? Self.display(name), name: Self.display(name), labelWidth: 102, symbol: hsl ? nil : symbols[name], control: s, number: field) { [weak self] in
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
            // From none to one color: more color, not another one.
            return .gradient([NSColor(white: 0.42, alpha: 1), NSColor(srgbRed: 0.90, green: 0.36, blue: 0.32, alpha: 1)])
        case "vibrance":
            return .gradient([NSColor(white: 0.42, alpha: 1), NSColor(srgbRed: 0.44, green: 0.58, blue: 0.80, alpha: 1)])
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

    /// The short names under a card's own heading.
    private static let inCard = ["grain": "Amount", "grainSize": "Size", "grainColor": "Color", "glow": "Amount", "glowThreshold": "From", "glowSize": "Size"]

    /// The full name, for VoiceOver and where there is no heading.
    static func display(_ name: String) -> String {
        ["noiseReduction": "Denoise", "grainSize": "Grain size", "grainColor": "Grain color", "glowThreshold": "Glow from",
         "glowSize": "Glow size", "lutAmount": "LUT amount"][name] ?? name.prefix(1).uppercased() + name.dropFirst()
    }

    var shownLook: Look? { look }
    nonisolated static let tabLabels = ResetLook.Tab.allCases.map(\.rawValue)

    func showTab(_ label: String) {
        guard let i = Self.tabLabels.firstIndex(of: label) else { return }
        tabs.selectedIndex = i
        for (name, page) in pages { page.isHidden = name != label }
        if label == "Curves" { histogramSoon() }
    }

    // MARK: the histogram behind the curves

    private var playhead = Time.zero
    private var histogram: Task<Void, Never>?

    /// The playhead came to rest somewhere else.
    func playheadMoved(_ t: Time) {
        guard t != playhead else { return }
        playhead = t
        histogramSoon()
        lightSoon()
    }

    private var light: Task<Void, Never>?
    private func lightSoon() {
        light?.cancel()
        light = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, let owner, !owner.runtime.player.isPlaying, let p = project else { return }
            waveform.rest(at: playhead, frame: p.settings.frameRate.frameDuration.seconds)
        }
    }

    override func layout() {
        // All the words need the room of a panel that was made wider.
        sharing.isShort = bounds.width < 372
        super.layout()
    }

    /// Reads the frame at the playhead once it has stood still for a moment.
    private func histogramSoon() {
        histogram?.cancel()
        guard window != nil, pages["Curves"]?.isHidden == false else { return }
        histogram = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let f = self?.frameForLooks, let image = await LookGallery.picture(f, nil), !Task.isCancelled else { return }
            self?.curveEditor.setHistogram(from: image)
        }
    }

    // MARK: state

    func update(project p: Project?, selection: [EntityID]) {
        if selection != self.selection || p?.id != project?.id {
            pendingSample = nil
            // What was held was this clip's original.
            owner?.look(without: false)
            // These controls stay when the clip changes: a drag or a number
            // half typed was for the clip before.
            if PanelFocus.dropDrags(in: self) { InspectorEdits.cancelPreview(in: owner) }
            _ = PanelFocus.take(from: self)
        }
        project = p
        self.selection = selection
        if !presetsLoaded { refreshPresets() }
        refresh()
    }

    func cancelDrags() {
        guard PanelFocus.dropDrags(in: self) else { return }
        InspectorEdits.cancelPreview(in: owner)
        // Not at once: this also runs while AppKit takes the panel out of the window.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    }

    /// True when the active clip is a visual clip (not audio-only). It is the
    /// first of the selection, always (see `Project.activeFirst`).
    private var selectedHasVideo: Bool {
        guard let p = project, let first = selection.first, let (t, c) = try? p.locate(clip: first) else { return false }
        let clip = p.tracks[t].clips[c]
        guard p.tracks[t].kind != .audio, let a = try? p.asset(clip.asset) else { return false }
        return a.info.video != nil
    }

    /// The look of the active clip (its own, else its track's).
    private func currentLook() -> Look? { project.flatMap { look(in: $0, of: selection) } }

    private func look(in p: Project, of clips: [EntityID]) -> Look? { clips.first.flatMap { p.wornLook($0) } }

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
            owner?.look(without: false)
            gallery.show(on: nil, look: nil)
            return
        }

        // Someone took the grade away while the original was held: nothing to come back from.
        if look == nil { owner?.look(without: false) }
        mixedNote.stringValue = project.flatMap { mixedWords(in: $0) } ?? ""
        mixedNote.isHidden = mixedNote.stringValue.isEmpty
        let users = look.flatMap { l in project.map { Self.users(of: l.id, in: $0) } } ?? [], sharers = users.count
        lookPopup.removeAllItems()
        lookPopup.addItem(withTitle: "None")
        let looks = project?.looks ?? []
        for l in looks {
            // A copy keeps the name of its look. addItem would throw the first one out.
            let users = looks.contains { $0.id != l.id && $0.name == l.name } ? project.map { Self.users(of: l.id, in: $0).count } : nil
            lookPopup.menu?.addItem(withTitle: l.name + (users.map { " · \($0 == 1 ? "1 clip" : "\($0) clips")" } ?? ""), action: nil, keyEquivalent: "")
            lookPopup.lastItem?.representedObject = l.id.raw
        }
        lookPopup.menu?.addItem(withTitle: Self.newLook, action: nil, keyEquivalent: "")
        if let look, let i = (project?.looks.firstIndex { $0.id == look.id }) { lookPopup.selectItem(at: i + 1) }
        else { lookPopup.selectItem(at: 0) }
        // Without a look there is nothing to switch, to save or to compare.
        enabled.state = look?.enabled == true ? .on : .off
        enabled.isEnabled = look != nil
        enabled.toolTip = look == nil ? Self.noGrade : "Show the clip with or without its color"
        save.isEnabled = look != nil
        save.toolTip = look == nil ? Self.noGrade : "Keep this grade as a look for any film"
        hold.isEnabled = look != nil
        hold.toolTip = look == nil ? Self.noGrade : "Hold to see the original (\\)"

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
        sharing.show(sharers, here: users.filter(selection.contains).count, locked: project.flatMap { $0.lockedTrack(of: users.filter(selection.contains)) })
        shareNote.stringValue = sharers > 1 ? "\(sharers) clips share this look and change together." : ""
        shareNote.isHidden = shareNote.stringValue.isEmpty
        sourceSection.isDirty = input != nil || sharers > 1

        // HSL picker state
        var modifiedBands = Set<HSLBand>()
        for b in HSLBand.allCases where !(look?.band(b).isZero ?? true) { modifiedBands.insert(b) }
        bandPicker.modifiedBands = modifiedBands
        bandPicker.pickedColors = look?.picked ?? []
        if let sample = pendingSample, look?.id.raw == sample.look,
           bandPicker.pickedColors.contains(where: { $0.id == sample.color }) {
            bandPicker.selection = .picked(sample.color)
            pendingSample = nil
        }
        refreshHSL()

        updateTabDirtyDots()
        showReset()
        gallery.show(on: frameForLooks, look: look)
    }

    /// With different grades picked: whose is shown and changed. The others keep theirs.
    private func mixedWords(in p: Project) -> String? {
        guard p.needsWordsOnGrades(selection), let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return nil }
        let clip = p.tracks[t].clips[c], name = (try? p.asset(clip.asset)).map { ($0.name as NSString).deletingPathExtension } ?? "this clip"
        let whose = "“\(name)” at \(MainWindowController.format(clip.start))"
        return "These clips have different grades. " + (look == nil ? "\(whose) has none yet, and a change here gives one to it alone." : "You see and change the one of \(whose).")
    }

    static let newLook = "New empty look", noGrade = "No grade on this clip yet"

    /// The clips a look is on, their track's look included.
    static func users(of look: EntityID, in p: Project) -> [EntityID] {
        p.tracks.flatMap { t in t.clips.filter { ($0.look ?? t.look) == look }.map(\.id) }
    }

    private func showReset() {
        resetChannel.isEnabled = !(look?.curves[curveEditor.channel.rawValue] ?? []).isEmpty
    }

    private func updateTabDirtyDots() {
        for (i, tab) in ResetLook.Tab.allCases.enumerated() {
            tabs.setIndicatorDot(look?.resetting(tab) != look, at: i)
        }
        looksSection.isDirty = look?.resetting(nil) != look
        reset.isEnabled = looksSection.isDirty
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
            if rangeSlider.isFinal {
                rangeSlider.doubleValue = picked.range
                rangeField.value = picked.range
            }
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

    /// The clip's look, made first if it has none: for what is not one command (a LUT, a picked color).
    private struct Target {
        let look: String?
        let clips: [EntityID]
        let session: EditorSession?
    }

    private var targetLook: Target { Target(look: look?.id.raw, clips: selection, session: owner?.openSession) }

    private func ensureLook(_ target: Target) async -> String? {
        guard let owner, let session = target.session, session === owner.openSession else { return nil }
        if let id = target.look { return id }
        return await makeLook(target.clips, in: session)
    }

    /// Changes the look, as one undo step also when the clip has none yet.
    /// `make` gets the look as it is when the edit runs, and gives what to set
    /// in it, or nil when there is nothing to change.
    private func commit(_ make: @escaping @MainActor (Look) -> [String: JSONValue]?) {
        let clips = selection
        guard !clips.isEmpty else { return }
        InspectorEdits.commit(in: owner, refused: { [weak self] in self?.refresh() }) { [weak self] p in
            guard let self else { return nil }
            if let look = self.look(in: p, of: clips) {
                return make(look).map { ("look.update", $0.merging(["id": .string(look.id.raw)]) { $1 }) }
            }
            guard var args = make(Look(id: "look_new", name: "")) else { return nil }
            let id = JSONValue.string("look_" + IDGenerator.newSeed())
            args["id"] = id
            let steps: [(String, [String: JSONValue])] = [("look.create", ["id": id]), ("look.assign", ["look": id, "clips": Self.ids(p.takingNewGrade(clips))]),
                                                          ("look.update", args)]
            return ("batch.apply", ["commands": .array(steps.map { .object(["name": .string($0.0), "args": .object($0.1)]) })])
        }
    }

    private func preview(_ change: (inout Look) -> Void) {
        if let p = previewProject(change) { owner?.preview(p) }
    }

    /// A fine drag shows tenths. A number typed is kept as it is.
    private static func chosen(_ s: TrackSlider, _ f: ScrubNumberField?) -> Double {
        if f?.value == s.doubleValue { return s.doubleValue }
        return s.fineDrag ? (s.doubleValue * 10).rounded() / 10 : s.doubleValue.rounded()
    }

    private static func ids(_ clips: [EntityID]) -> JSONValue { .array(clips.map { .string($0.raw) }) }

    /// A new look on the clips, and its id, or nil when it was refused.
    private func makeLook(_ selection: [EntityID], in session: EditorSession) async -> String? {
        guard let owner, let p = project, !selection.isEmpty else { return nil }
        let id = "look_" + IDGenerator.newSeed()
        let made = await owner.callTool("batch.apply", in: session, .object(["commands": .array([
            .object(["name": .string("look.create"), "args": .object(["id": .string(id)])]),
            .object(["name": .string("look.assign"), "args": .object(["look": .string(id), "clips": Self.ids(p.takingNewGrade(selection))])]),
        ])]))
        return made == nil ? nil : id
    }

    private func previewProject(_ change: (inout Look) -> Void) -> Project? {
        guard var p = project, !selection.isEmpty else { return nil }
        if let look, let i = p.looks.firstIndex(where: { $0.id == look.id }) {
            change(&p.looks[i])
        } else {
            var l = Look(id: "look_preview", name: "preview")
            change(&l)
            p.looks.append(l)
            for id in p.takingNewGrade(selection) { if let (t, c) = try? p.locate(clip: id) { p.tracks[t].clips[c].look = l.id } }
        }
        return p
    }

    @objc private func sliderChanged(_ s: TrackSlider) {
        guard let name = s.identifier?.rawValue else { return }
        let value = Self.chosen(s, sliders[name]?.1)
        sliders[name]?.1.value = value
        sliders[name]?.2.isModified = abs(value - Look.start(name)) > 0.001
        guard s.isFinal else { return preview { $0[slider: name] = value } }
        commit { $0[slider: name] == value ? nil : [name: .number(value)] }
    }

    /// The file of the active clip, when it is footage.
    private var clipFile: MediaAsset? {
        guard let p = project, let first = selection.first, let (t, c) = try? p.locate(clip: first),
              let a = p.media.first(where: { $0.id == p.tracks[t].clips[c].asset }), a.info.video != nil, a.layer == nil, !a.isHyperFrames else { return nil }
        return a
    }

    @objc private func inputChosen() {
        guard let owner, let session = owner.openSession, let p = project else { return }
        let files = Set(selection.compactMap { id in (try? p.locate(clip: id)).map { p.tracks[$0.track].clips[$0.clip].asset } })
        let media = JSONValue.array(p.media.filter { files.contains($0.id) && $0.info.video != nil }.map { .string($0.id.raw) })
        // For the files of this project: another one can be open by the time a LUT is chosen.
        func set(_ input: [String: JSONValue]) async {
            if await owner.callTool("media.setInput", in: session, .object(input.merging(["media": media]) { $1 })) == nil { refresh() }
        }
        switch inputPopup.indexOfSelectedItem {
        case 0: owner.start { await set(["input": .string("normal")]) }
        case 1: owner.start { await set(["input": .string("dlogm")]) }
        case 2:
            owner.start { [self] in
                defer { refresh() }
                guard let path = await cameraCube() else { return }
                await set(["input": .string("lut"), "path": .string(path)])
            }
        default: break
        }
    }

    /// Asks for the camera's LUT. The self-test answers in the person's place.
    lazy var cameraCube: () async -> String? = { [unowned self] in await chooseCube("Choose the LUT made for the camera") }

    private func chooseCube(_ message: String) async -> String? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        return await Sheets.run(panel, on: window, about: owner) == .OK ? panel.url?.path : nil
    }

    @objc private func importLUT() {
        let target = targetLook
        guard !target.clips.isEmpty else { return }
        Task {
            guard let path = await chooseCube("Choose a .cube file for this look") else { return }
            await setLUT(path, target)
        }
    }

    func setLUT(_ path: String?) async { await setLUT(path, targetLook) }

    private func setLUT(_ path: String?, _ target: Target) async {
        guard let id = await ensureLook(target), owner?.openSession === target.session else { return }
        await owner?.runTool("look.setLUT", .object(["look": .string(id), "path": path.map { .string($0) } ?? .null]))
    }

    @objc private func removeLUT() {
        let target = targetLook
        Task { await setLUT(nil, target) }
    }

    @objc private func curvePresetChosen() {
        let idx = curvePresetPopup.indexOfSelectedItem
        guard idx > 0 else { return }
        let pts: [[Double]] = switch idx {
        case 1: [] // Linear (reset)
        case 2: [[0, 0], [0.25, 0.19], [0.75, 0.81], [1, 1]] // S-curve
        case 3: [[0, 0.08], [0.25, 0.24], [0.75, 0.78], [1, 0.94]] // Faded film
        default: []
        }
        setCurve(pts)
    }

    /// No points: the straight line, which is no curve at all.
    private func setCurve(_ points: [[Double]]) {
        let name = curveEditor.channel.rawValue
        commit { ($0.curves[name] ?? []) == points ? nil : ["curves": .object([name: .array(points.map { .array($0.map { .number($0) }) })])] }
    }

    @objc private func resetCurve() { setCurve([]) }

    private func curveChanged(_ points: [[Double]], _ final: Bool) {
        let name = curveEditor.channel.rawValue
        guard final else { return preview { $0.curves[name] = points } }
        setCurve(points == [[0, 0], [1, 1]] ? [] : points)
    }

    private func tintChanged(_ hex: String, final: Bool) {
        glowTintRow.isModified = hex.uppercased() != Look.neutral.glowTint.uppercased()
        guard final else { return preview { $0.glowTint = hex } }
        commit { $0.glowTint.uppercased() == hex.uppercased() ? nil : ["glowTint": .string(hex)] }
    }

    @objc private func hslChanged(_ s: TrackSlider) {
        let name = s.identifier?.rawValue ?? "", field = s === rangeSlider ? rangeField : hslSliders[name]?.1
        let value = Self.chosen(s, field)
        field?.value = value
        if s === rangeSlider { rangeRow.isModified = abs(value - 25) > 0.001 } else { hslSliders[name]?.2.isModified = abs(value) > 0.001 }

        func change(_ a: inout HSLAdjust) {
            switch name {
            case "hue": a.hue = value
            case "saturation": a.saturation = value
            default: a.luminance = value
            }
        }
        if let picked = pickedSelection(), let look {
            guard s.isFinal else {
                return preview { l in
                    guard let i = l.picked.firstIndex(where: { $0.id == picked.id }) else { return }
                    if name == "reach" { l.picked[i].range = value } else { change(&l.picked[i].adjust) }
                }
            }
            InspectorEdits.commit("look.updatePickedColor", ["look": .string(look.id.raw), "id": .string(picked.id.raw), name == "reach" ? "range" : name: .number(value)],
                                  in: owner) { [weak self] in self?.refresh() }
        } else if let band = selectedBand() {
            guard s.isFinal else { return preview { var a = $0.band(band); change(&a); $0.hsl[band.rawValue] = a } }
            commit { look in
                var a = look.band(band)
                change(&a)
                guard a != look.band(band) else { return nil }
                return ["hsl": .object([band.rawValue: .object(["hue": .number(a.hue), "saturation": .number(a.saturation), "luminance": .number(a.luminance)])])]
            }
        }
    }

    @objc private func lookChosen() {
        guard let owner, let session = owner.openSession, !selection.isEmpty else { return }
        let clips = selection, isNew = lookPopup.indexOfSelectedItem == lookPopup.numberOfItems - 1
        var args = ["clips": Self.ids(project?.withPicture(clips) ?? clips)]
        args["look"] = (lookPopup.selectedItem?.representedObject as? String).map { .string($0) }
        owner.start { [self] in
            let done = isNew ? await makeLook(clips, in: session) != nil : await owner.callTool("look.assign", in: session, .object(args)) != nil
            // Refused: the menu goes back to the look the clip still wears.
            if !done { refresh() }
        }
    }

    @objc private func enabledChanged() {
        guard let look else { return }
        let on = enabled.state == .on
        Task { await owner?.runTool("look.update", .object(["id": .string(look.id.raw), "enabled": .bool(on)])) }
    }

    @objc private func resetLook() { resetGrade(nil) }

    private func resetGrade(_ tab: ResetLook.Tab?) {
        guard let look else { return }
        var args: [String: JSONValue] = ["id": .string(look.id.raw)]
        if let tab { args["tab"] = .string(tab.rawValue) }
        InspectorEdits.commit("look.reset", args, in: owner)
    }

    /// The selected clips go on with a look of their own; the others keep this one.
    private func separate() {
        guard let owner, let look, let project else { return }
        let here = Self.users(of: look.id, in: project).filter(selection.contains)
        guard !here.isEmpty else { return }
        owner.start { _ = await InspectorEdits.commit("look.duplicate", ["look": .string(look.id.raw), "clips": Self.ids(here)], in: owner).value }
    }

    private func revealSource() {
        sourceSection.isOpen = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutSubtreeIfNeeded()
            self.sourceSection.scrollToVisible(self.sourceSection.bounds)
        }
    }

    @objc private func pickColor() {
        let target = targetLook
        NSColorSampler().show { [weak self] color in
            MainActor.assumeIsolated { self?.sample(color, target) }
        }
    }

    func sample(_ color: NSColor?) { sample(color, targetLook) }

    private func sample(_ color: NSColor?, _ target: Target) {
        guard let c = color?.usingColorSpace(.sRGB), let session = target.session, owner?.openSession === session else { return }
        guard selection == target.clips, !selection.isEmpty, look?.id.raw == target.look else {
            owner?.show("The selection changed. Pick the color again.")
            return
        }
        let hex = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
        let colorID = EntityID("color_" + IDGenerator.newSeed())
        // Select by id when the edit arrives. Another edit can arrive first.
        InspectorEdits.commit(in: owner, refused: { [weak self] in
            if self?.pendingSample?.color == colorID { self?.pendingSample = nil }
        }) { [weak self] p in
            guard let self, selection == target.clips else { return nil }
            let current = self.look(in: p, of: target.clips)
            guard current?.id.raw == target.look else { return nil }
            let id = target.look ?? "look_" + IDGenerator.newSeed()
            // A copy of the film has the same clips and looks, but never gets this color.
            if owner?.openSession === session { pendingSample = (id, colorID) }
            let args: [String: JSONValue] = ["look": .string(id), "id": .string(colorID.raw), "color": .string(hex)]
            if current != nil { return ("look.addPickedColor", args) }
            return ("batch.apply", ["commands": .array([
                .object(["name": .string("look.create"), "args": .object(["id": .string(id)])]),
                .object(["name": .string("look.assign"), "args": .object(["look": .string(id), "clips": Self.ids(p.takingNewGrade(target.clips))])]),
                .object(["name": .string("look.addPickedColor"), "args": .object(args)]),
            ])])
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
        for id in p.withPicture(selection) { if let (t, c) = try? p.locate(clip: id) { p.tracks[t].clips[c].look = shown.id } }
        owner.preview(p)
    }

    private func pick(_ name: String?) {
        guard let owner, !selection.isEmpty else { return }
        owner.endPreview()
        // A look picked by name is for every clip picked, like Paste Grade.
        let ids = Self.ids(project?.withPicture(selection) ?? selection)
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

    @objc func saveProfile() {
        guard let look else { owner?.show("Change the clip's color first, then save it as a look"); return }
        Task {
            guard let name = Sheets.name(await Sheets.askText("Name this look", value: look.name, on: window, about: owner)) else { return }
            await savePreset(name, replace: false, source: look)
        }
    }

    func savePreset(_ name: String, replace: Bool, source: Look? = nil) async {
        guard let look = source ?? look, let owner else { return }
        guard await owner.callTool("look.saveProfile", .object(["look": .string(look.id.raw), "name": .string(name), "replace": .bool(replace)])) != nil else { return }
        remember(name)
        refreshPresets(select: name)
        owner.show("Saved the look \(name)")
    }

    private func updateProfile(_ name: String) {
        guard let look else { owner?.show("Select a clip whose color you changed first"); return }
        Task {
            guard await Sheets.sure("Replace “\(name)” with the color of this clip?", "", "Replace", on: window, about: owner) else { return }
            await savePreset(name, replace: true, source: look)
        }
    }

    private func renameProfile(_ name: String) {
        Task {
            guard let owner, let new = Sheets.name(await Sheets.askText("Rename the look", value: name, on: window, about: owner)), new != name else { return }
            guard await owner.callTool("look.renameProfile", .object(["name": .string(name), "newName": .string(new)])) != nil else { return }
            remember(new)
            refreshPresets(select: new)
        }
    }

    private func deleteProfile(_ name: String) {
        Task {
            guard await Sheets.sure("Move the look “\(name)” to the Trash?", "Clips that use it keep their color.", "Move to Trash", on: window, about: owner) else { return }
            await deletePreset(name)
        }
    }

    func deletePreset(_ name: String) async {
        guard await owner?.callTool("look.deleteProfile", .object(["name": .string(name)])) != nil else { return }
        if UserDefaults.standard.string(forKey: Self.lastPresetKey) == name { remember(nil) }
        refreshPresets()
    }

    @objc func loadProfile() {
        guard let owner, let name = selectedPreset else { owner?.show("No saved looks yet"); return }
        guard !selection.isEmpty else { owner.show("Select a clip first"); return }
        let ids = Self.ids(project?.withPicture(selection) ?? selection)
        remember(name)
        Task { await owner.runTool("look.loadProfile", .object(["name": .string(name), "clips": ids])) }
    }
}
