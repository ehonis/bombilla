import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// The color panel: the Adjust, White Balance, HSL and Style tabs of the
/// owner's Edits panel, acting on the selected clips. Every change is a tool
/// call, the same an agent makes, so hand and agent edits are identical.
@MainActor
final class InspectorView: NSView {
    weak var owner: MainWindowController?

    private let lookPopup = SoftPopUp(frame: .zero, pullsDown: false)
    /// Saved looks as pictures of the frame; the last one used is remembered.
    let gallery = LookGallery()
    private var presetsLoaded = false
    static let lastPresetKey = "color.lastPreset"
    private let enabled = Toggle(checkboxWithTitle: "", target: nil, action: nil)
    /// The groups of sliders, one at a time.
    private let tabs = SoftTabs(labels: InspectorView.tabLabels, trackingMode: .selectOne, target: nil, action: nil)
    private var pages: [String: NSView] = [:]
    private var sliders: [String: (NSSlider, NSTextField)] = [:]
    private let bandPopup = SoftPopUp(frame: .zero, pullsDown: false)
    private var hslSliders: [String: (NSSlider, NSTextField)] = [:]
    private let rangeSlider = CommitSlider(value: 25, minValue: 5, maxValue: 90, target: nil, action: nil)
    private let rangeLabel = ValueField(string: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let content = NSStackView()
    /// How the clip's file records color, for flat (log) footage.
    let inputPopup = SoftPopUp(frame: .zero, pullsDown: false)
    let curveEditor = CurveEditor()
    let curveChannel = SoftTabs(labels: ["All", "Red", "Green", "Blue"], trackingMode: .selectOne, target: nil, action: nil)
    private static let channels: [ToneCurve] = [.all, .red, .green, .blue]
    private let lutName = NSTextField(labelWithString: "")
    private let lutRemove = SoftButton(title: "Remove", target: nil, action: nil)
    let glowTint = NSColorWell(style: .minimal)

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
        let title = NSTextField(labelWithString: "Looks")
        title.font = Theme.heading
        title.textColor = Theme.text
        lookPopup.target = self
        lookPopup.action = #selector(lookChosen)
        enabled.target = self
        enabled.action = #selector(enabledChanged)
        enabled.toolTip = "Show the clip with or without its color"
        gallery.onPick = { [weak self] in self?.pick($0) }
        gallery.onHover = { [weak self] in self?.tryOn($0) }
        gallery.onRename = { [weak self] in self?.renameProfile($0) }
        gallery.onReplace = { [weak self] in self?.updateProfile($0) }
        gallery.onDelete = { [weak self] in self?.deleteProfile($0) }
        let header = NSStackView(views: [title, NSView(), enabled])
        let save = button("Save as a look…", #selector(saveProfile)), reset = button("Reset", #selector(resetLook))
        inputPopup.toolTip = "How the camera recorded color. It holds for every clip of that file and comes before the look"
        inputPopup.target = self
        inputPopup.action = #selector(inputChosen)

        func page(_ views: [NSView]) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            return stack
        }
        for (tab, name) in [("Adjust", "Adjust"), ("White Balance", "White"), ("Style", "Style"), ("Film", "Film"), ("Curves", "Curves")] {
            let stack = page([])
            if tab == "Curves" { buildCurves(stack) }
            for s in Look.sliders where s.tab == tab {
                stack.addArrangedSubview(sliderRow(s.name, s.range, store: &sliders))
                if Look.start(s.name) != 0 { (sliders[s.name]!.0 as? CommitSlider)?.origin = Look.start(s.name) }
            }
            if tab == "Film" {
                glowTint.widthAnchor.constraint(equalToConstant: 34).isActive = true
                glowTint.target = self
                glowTint.action = #selector(tintChanged)
                stack.addArrangedSubview(row("Glow color", glowTint))
            }
            pages[name] = stack
        }
        // One color at a time: a band or a picked one, then its hue, saturation and luminance.
        bandPopup.target = self
        bandPopup.action = #selector(bandChosen)
        let hsl = page([row("Color", bandPopup)])
        for n in ["hue", "saturation", "luminance"] { hsl.addArrangedSubview(sliderRow(n, -100...100, hsl: true, store: &hslSliders)) }
        rangeSlider.target = self
        rangeSlider.action = #selector(hslChanged(_:))
        rangeSlider.widthAnchor.constraint(equalToConstant: Theme.rowSlider).isActive = true
        rangeLabel.follow(rangeSlider)
        hsl.addArrangedSubview(row("Reach", rangeSlider, rangeLabel))
        hsl.addArrangedSubview(NSStackView(views: [button("Pick from the picture…", #selector(pickColor)), button("Remove", #selector(removePicked))]))
        pages["HSL"] = hsl
        tabs.target = self
        tabs.action = #selector(tabChosen)

        hint.textColor = Theme.quiet
        hint.font = Theme.small
        hint.preferredMaxLayoutWidth = Theme.row
        let keep = NSStackView(views: [save, reset])
        let parts: [NSView] = [header, gallery, keep, tabs] + Self.tabLabels.compactMap { pages[$0] } + [row("Shared look", lookPopup), row("Camera", inputPopup), hint]
        parts.forEach(content.addArrangedSubview)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.setCustomSpacing(22, after: keep)
        content.setCustomSpacing(16, after: tabs)
        for p in pages.values { content.setCustomSpacing(18, after: p) }
        content.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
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
            header.widthAnchor.constraint(equalToConstant: Theme.row), tabs.widthAnchor.constraint(equalToConstant: Theme.row),
        ])
        showTab("Adjust")
        refresh()
    }

    private func row(_ name: String, _ views: NSView...) -> NSStackView {
        let l = NSTextField(labelWithString: name)
        l.font = Theme.body
        l.textColor = Theme.quiet
        l.widthAnchor.constraint(equalToConstant: Theme.rowName).isActive = true
        let r = NSStackView(views: [l] + views)
        r.spacing = 8
        return r
    }

    @objc private func tabChosen() { showTab(Self.tabLabels[max(0, tabs.selectedSegment)]) }

    private func buildCurves(_ stack: NSStackView) {
        curveChannel.selectedSegment = 0
        curveChannel.target = self
        curveChannel.action = #selector(channelChosen)
        curveEditor.toolTip = "Click the curve to add a point and drag it; double-click a point, or drag it out, to remove it"
        curveEditor.changed = { [weak self] points, final in self?.curveChanged(points, final) }
        stack.addArrangedSubview(NSStackView(views: [curveChannel, button("Reset", #selector(resetCurve))]))
        stack.addArrangedSubview(curveEditor)
        lutName.font = Theme.body
        lutName.textColor = Theme.quiet
        lutName.lineBreakMode = .byTruncatingMiddle
        lutName.widthAnchor.constraint(equalToConstant: 130).isActive = true
        lutRemove.target = self
        lutRemove.action = #selector(removeLUT)
        stack.addArrangedSubview(NSStackView(views: [lutName, button("Import LUT…", #selector(importLUT)), lutRemove]))
    }

    private func button(_ t: String, _ a: Selector) -> NSButton {
        let b = SoftButton(title: t, target: self, action: a)
        return b
    }

    private func sliderRow(_ name: String, _ range: ClosedRange<Double>, hsl: Bool = false,
                           store: inout [String: (NSSlider, NSTextField)]) -> NSView {
        let s = CommitSlider(value: 0, minValue: range.lowerBound, maxValue: range.upperBound, target: self,
                         action: hsl ? #selector(hslChanged(_:)) : #selector(sliderChanged(_:)))
        s.identifier = NSUserInterfaceItemIdentifier(name)
        s.isContinuous = true
        s.widthAnchor.constraint(equalToConstant: Theme.rowSlider).isActive = true
        let v = ValueField(string: "0")
        v.follow(s)
        store[name] = (s, v)
        return row(Self.display(name), s, v)
    }

    static func display(_ name: String) -> String {
        ["noiseReduction": "Noise reduction", "grainSize": "Grain size", "grainColor": "Grain color", "glowThreshold": "Glow from",
         "glowSize": "Glow size", "lutAmount": "LUT amount"][name] ?? name.prefix(1).uppercased() + name.dropFirst()
    }

    var shownLook: Look? { look }
    nonisolated static let tabLabels = ["Adjust", "White", "HSL", "Style", "Film", "Curves"]
    func showTab(_ label: String) {
        guard let i = Self.tabLabels.firstIndex(of: label) else { return }
        tabs.selectedSegment = i
        for (name, page) in pages { page.isHidden = name != label }
    }

    // MARK: state

    func update(project p: Project?, selection: [EntityID]) {
        project = p
        self.selection = selection
        if !presetsLoaded { refreshPresets() }
        refresh()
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
        let sharers = project?.tracks.reduce(0) { n, t in n + t.clips.filter { look != nil && ($0.look ?? t.look) == look?.id }.count } ?? 0
        let hasClip = !selection.isEmpty && project != nil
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
        for (name, (s, v)) in sliders where CommitSlider.isFinal(s) {
            // A slider being dragged keeps its knob; the project catches up on release.
            let value = look?[slider: name] ?? Look.start(name)
            s.doubleValue = value
            v.stringValue = "\(Int(value.rounded()))"
        }
        if !curveEditor.isDragging { curveEditor.curves = look?.curves ?? [:] }
        lutName.stringValue = look?.lut?.name ?? "No LUT"
        lutName.toolTip = look?.lut?.name
        lutRemove.isEnabled = look?.lut != nil
        let tint = Look.rgb(look?.glowTint ?? "") ?? (1, 1, 1)
        if !glowTint.isActive { glowTint.color = NSColor(srgbRed: tint.0, green: tint.1, blue: tint.2, alpha: 1) }
        let input = clipFile?.input
        inputPopup.removeAllItems()
        inputPopup.addItems(withTitles: ["Standard color", "DJI D-Log M", "Log, with a LUT…"])
        if input?.kind == .lut { inputPopup.addItem(withTitle: "LUT: \(input?.lut?.name ?? "")") }
        inputPopup.selectItem(at: input == nil ? 0 : input?.kind == .dlogm ? 1 : 3)
        inputPopup.isEnabled = clipFile != nil
        let chosen = bandPopup.titleOfSelectedItem
        bandPopup.removeAllItems()
        for b in HSLBand.allCases { bandPopup.addItem(withTitle: b.rawValue.capitalized) }
        for c in look?.picked ?? [] {
            bandPopup.addItem(withTitle: "Picked \(c.color)")
            bandPopup.lastItem?.representedObject = c.id.raw
        }
        if let chosen, bandPopup.item(withTitle: chosen) != nil { bandPopup.selectItem(withTitle: chosen) }
        refreshHSL()
        for c in [lookPopup, enabled, bandPopup] as [NSControl] { c.isEnabled = hasClip }
        sliders.values.forEach { $0.0.isEnabled = hasClip }
        hslSliders.values.forEach { $0.0.isEnabled = hasClip }
        hint.stringValue = hasClip
            ? (sharers > 1 ? "\(sharers) clips share this look and change together." : "")
            : "Select a clip to set its color and light."
        hint.isHidden = hint.stringValue.isEmpty
        gallery.show(on: hasClip ? frameForLooks : nil, chosen: look?.name)
    }

    private func refreshHSL() {
        let picked = pickedSelection()
        let adj: HSLAdjust = picked?.adjust ?? look?.band(selectedBand() ?? .red) ?? HSLAdjust()
        for (name, value) in [("hue", adj.hue), ("saturation", adj.saturation), ("luminance", adj.luminance)]
            where CommitSlider.isFinal(hslSliders[name]?.0) {
            hslSliders[name]?.0.doubleValue = value
            hslSliders[name]?.1.stringValue = "\(Int(value.rounded()))"
        }
        rangeSlider.isEnabled = picked != nil
        rangeSlider.doubleValue = picked?.range ?? 25
        rangeLabel.stringValue = picked.map { "\(Int($0.range))°" } ?? ""
    }

    private func selectedBand() -> HSLBand? {
        HSLBand(rawValue: (bandPopup.titleOfSelectedItem ?? "").lowercased())
    }

    private func pickedSelection() -> PickedColor? {
        guard let id = bandPopup.selectedItem?.representedObject as? String else { return nil }
        return look?.picked.first { $0.id.raw == id }
    }

    // MARK: actions

    /// The look being made for a drag that started on a clip without one.
    private var creatingLook: Task<String?, Never>?

    /// At the start of a drag on a clip without a look, makes the look at
    /// once, so the rest of the drag only changes its values (drawn live).
    private func startLookOnce() {
        guard look == nil, creatingLook == nil, !selection.isEmpty else { return }
        creatingLook = Task { await self.makeLook() }
    }

    /// Makes sure the selected clips have a look and returns its id.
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

    /// The project with the look of the selected clips changed by `change`,
    /// for the live preview of a slider being dragged.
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
        sliders[name]?.1.stringValue = "\(Int(s.doubleValue.rounded()))"
        let value = s.doubleValue.rounded()
        // While dragging, a live picture; the change is applied when the
        // slider is let go, so a drag is one undo step.
        let current = look?[slider: name] ?? Look.start(name)
        guard CommitSlider.isFinal(s) else {
            // A press that has not moved the value yet changes nothing.
            if look == nil, value == current { return }
            startLookOnce()
            // Until the new look exists the picture waits (a few ms); then
            // every value goes straight to the player.
            if look != nil, let p = previewProject({ $0[slider: name] = value }) { owner?.preview(p) }
            return
        }
        // Let go where it started: no new look, no undo step.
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

    @objc private func channelChosen() { curveEditor.channel = Self.channels[max(0, curveChannel.selectedSegment)] }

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

    /// The color panel sends every shade passed over: shown live, kept once it rests.
    @objc private func tintChanged() {
        guard let hex = glowTint.color.hex else { return }
        startLookOnce()
        if look != nil, let p = previewProject({ $0.glowTint = hex }) { owner?.preview(p) }
        tintRest?.cancel()
        tintRest = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let id = await ensureLook() else { return }
            await owner?.runTool("look.update", .object(["id": .string(id), "glowTint": .string(hex)]))
            owner?.endPreview()
        }
    }
    private var tintRest: Task<Void, Never>?

    @objc private func hslChanged(_ s: NSSlider) {
        if let name = s.identifier?.rawValue { hslSliders[name]?.1.stringValue = "\(Int(s.doubleValue.rounded()))" }
        if s === rangeSlider { rangeLabel.stringValue = "\(Int(s.doubleValue))°" }
        let h = hslSliders["hue"]!.0.doubleValue.rounded(), sa = hslSliders["saturation"]!.0.doubleValue.rounded()
        let l = hslSliders["luminance"]!.0.doubleValue.rounded(), range = rangeSlider.doubleValue.rounded()
        let picked = pickedSelection(), band = selectedBand()
        guard CommitSlider.isFinal(s) else {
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

    @objc private func bandChosen() { refreshHSL() }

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
        // The system color sampler: click anywhere on screen, for example on
        // skin in the player.
        NSColorSampler().show { [weak self] color in
            guard let self, let c = color?.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            Task { @MainActor in
                guard let id = await self.ensureLook() else { return }
                await self.owner?.runTool("look.addPickedColor", .object(["look": .string(id), "color": .string(hex)]))
            }
        }
    }

    @objc private func removePicked() {
        guard let look, let p = pickedSelection() else { return }
        Task { await owner?.runTool("look.removePickedColor", .object(["look": .string(look.id.raw), "id": .string(p.id.raw)])) }
    }

    // MARK: presets

    /// Reads the saved looks into the gallery, keeping the last one used marked.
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

    /// What the gallery's pictures are made from: the clip by itself, at the playhead.
    private var frameForLooks: LookGallery.Frame? {
        guard let owner, let p = project, let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return nil }
        let clip = p.tracks[t].clips[c]
        guard let a = try? p.asset(clip.asset), a.info.video != nil, p.tracks[t].kind != .audio else { return nil }
        let head = owner.timeline.playhead, at = head >= clip.start && head < clip.end ? head - clip.start : Time(ticks: clip.duration.ticks / 2)
        return LookGallery.Frame(project: p, clip: clip, track: t, at: at, media: owner.runtime.media)
    }

    /// Shows a look on the picture while the mouse is on its tile.
    private func tryOn(_ name: String?) {
        guard let owner, !owner.runtime.player.isPlaying else { return }
        guard let name, let l = gallery.look(name), l.lut == nil, var p = project, !selection.isEmpty else { owner.endPreview(); return }
        var shown = l
        shown.id = "look_tried"
        p.looks.append(shown)
        for id in selection { if let (t, c) = try? p.locate(clip: id) { p.tracks[t].clips[c].look = shown.id } }
        owner.preview(p)
    }

    /// A click on a tile: the clips take that look, or go back to none.
    private func pick(_ name: String?) {
        guard let owner, !selection.isEmpty else { return }
        owner.endPreview()
        let ids = JSONValue.array(selection.map { .string($0.raw) })
        guard let name else { Task { await owner.runTool("look.assign", .object(["clips": ids])) }; return }
        // A look already in the project just as it was saved is used again.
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

    /// Saves the current look as a new preset.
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

    /// Overwrites a saved look with the current look.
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

    /// Applies the selected preset to the selected clips (or the clip under the playhead).
    @objc func loadProfile() {
        guard let owner, let name = selectedPreset else { owner?.show("no saved looks yet"); return }
        guard !selection.isEmpty else { owner.show("select a clip first"); return }
        let ids = JSONValue.array(selection.map { .string($0.raw) })
        remember(name)
        Task { await owner.runTool("look.loadProfile", .object(["name": .string(name), "clips": ids])) }
    }
}
