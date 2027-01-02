import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The Clip panel: context-scoped collapsible sections for speed, sound,
/// face covers, fit & crop (with on-picture crop button), slip & replace,
/// mask, person cut-out, credit and track sound. Hides what does not apply
/// to the selected clip kind.
@MainActor
final class ClipInspectorView: ControlPanel {
    var selection: [EntityID] = []
    let resultLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        resultLabel.font = Theme.small
        resultLabel.textColor = Theme.quiet
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Another tab came to the front: its controls are about the real picture.
        if window == nil { owner?.playerView.overlay.exitSpecialMode() }
        owner?.playerView.overlay.onModeChange = { [weak self] in self?.showPictureModes() }
        showPictureModes()
    }

    func update(project p: Project?, selection: [EntityID]) {
        project = p
        self.selection = selection
        refresh()
    }

    /// The file whose source and license are being written down.
    var writingCredit: EntityID?
    /// Says whether the layer's render is ready.
    weak var stateLabel: NSStackView?
    /// Why the handles on the picture cannot be used now, by their button.
    var pictureNotes: [String: NSTextField] = [:]

    var clip: Clip? {
        guard let p = project, let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return nil }
        return p.tracks[t].clips[c]
    }

    /// All the clips selected.
    var clips: [Clip] {
        guard let p = project else { return [] }
        return selection.compactMap { id in (try? p.locate(clip: id)).map { p.tracks[$0.0].clips[$0.1] } }
    }

    /// Whether the clips selected differ in something: its control shows a dash.
    func mixed<V: Equatable>(_ value: (Clip) -> V) -> Bool {
        let all = clips.map(value)
        return all.contains { $0 != all[0] }
    }

    private var track: Track? {
        guard let p = project, let id = selection.first, let (t, _) = try? p.locate(clip: id) else { return nil }
        return p.tracks[t]
    }

    var asset: MediaAsset? {
        guard let clip else { return nil }
        return try? project?.asset(clip.asset)
    }

    // MARK: building

    override var subjects: [EntityID] { selection }

    override func build() {
        stateLabel = nil
        pictureNotes = [:]
        guard project != nil else {
            addFull(note("Open or create a project."))
            return
        }
        if let clip, let asset {
            if asset.isHyperFrames {
                buildHeader(clip, asset, kind: "HyperFrames")
                buildHyperFrames(asset)
            } else {
                buildClip(clip, asset)
            }
            if asset.info.video != nil { buildMask(clip) }
            buildAnchor(clip)
            if asset.layer == nil, !asset.isHyperFrames { buildCredit(asset) }
        } else {
            addFull(note("Select a clip to change its speed, sound and crop, or to cover a face in it."))
        }
        buildTrackSound()
        if !resultLabel.stringValue.isEmpty { addFull(resultLabel) }
    }

    private func buildHeader(_ clip: Clip, _ asset: MediaAsset, kind: String) {
        let count = selection.count
        let heading = title(count > 1 ? "\(count) clips" : asset.name)
        let pill = NSTextField(labelWithString: kind)
        pill.font = Theme.font(10, .semibold)
        pill.textColor = Theme.quiet
        let pillWrap = NSView()
        pillWrap.wantsLayer = true
        pillWrap.layer?.backgroundColor = Theme.raised.cgColor
        pillWrap.layer?.cornerRadius = 5
        pill.translatesAutoresizingMaskIntoConstraints = false
        pillWrap.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: pillWrap.leadingAnchor, constant: 6),
            pill.trailingAnchor.constraint(equalTo: pillWrap.trailingAnchor, constant: -6),
            pill.topAnchor.constraint(equalTo: pillWrap.topAnchor, constant: 2),
            pill.bottomAnchor.constraint(equalTo: pillWrap.bottomAnchor, constant: -2),
        ])
        let row = NSStackView(views: [heading, NSView(), pillWrap])
        row.alignment = .centerY
        row.spacing = 8
        addFull(row)
    }

    private func clipKindName(_ asset: MediaAsset) -> String {
        if let layer = asset.layer {
            switch layer.engine {
            case .text: return "Title"
            case .shape: return "Shape"
            case .html, .script: return "Layer"
            }
        }
        if asset.info.video == nil { return "Sound" }
        if asset.isImage { return "Image" }
        return "Footage"
    }

    private func buildClip(_ clip: Clip, _ asset: MediaAsset) {
        let count = selection.count
        let isNativeLayer = asset.layer?.isNative == true
        let isCodeLayer = asset.layer != nil && !isNativeLayer
        let isFootage = asset.info.video != nil && asset.layer == nil && !asset.isHyperFrames

        buildHeader(clip, asset, kind: clipKindName(asset))

        // Layer controls (text, shape, html/script) come first
        if count == 1, asset.layer != nil { buildLayer(asset) }

        // Speed: shown for footage, audio, and timed code layers; hidden on still images & native text/shape layers
        if !asset.isImage, !isNativeLayer {
            let speedSec = FoldingSection(key: "clip.speed", title: "Speed", defaultOpen: !isCodeLayer, showDivider: asset.layer != nil) { [weak self] in
                self?.run("clip.setSpeed", ["ids": self?.ids ?? .array([]), "speed": .number(1)])
            }
            let isMixed = mixed(\.speed)
            speedSec.isDirty = abs(clip.speed - 1) > 0.005 || isMixed
            let speedCtl = SteppedSpeedControl()
            speedCtl.speed = clip.speed
            speedCtl.sourceDuration = clip.sourceDuration.seconds
            if isMixed { speedCtl.showMixed() }
            // The length changes with the speed, so nothing shows on the picture until it is set.
            speedCtl.onChange = { [weak self] v, final in
                guard let self, final else { return }
                self.run("clip.setSpeed", ["ids": self.ids, "speed": .number(v)])
            }
            controls["speed"] = speedCtl.slider
            speedSec.addFull(speedCtl)
            addFull(speedSec)
        }

        // Face covers (footage only, single selection)
        if isFootage, count == 1 { buildCovers(clip, asset) }

        // Sound (clips with audio)
        if asset.info.audio != nil {
            let soundSec = FoldingSection(key: "clip.sound", title: "Sound", defaultOpen: true, showDivider: true) { [weak self] in
                guard let self else { return }
                self.run("clip.setAudio", ["ids": self.ids, "gainDB": .number(0), "fadeIn": .number(0), "fadeOut": .number(0), "muted": .bool(false)])
            }
            let someMuted = clips.contains(where: \.muted)
            let volume = volumeRow(clip.gainDB)
            let fadeIn = fadeRow("fadeIn", "Fade in", clip.fadeIn.seconds, mixed: mixed(\.fadeIn))
            let fadeOut = fadeRow("fadeOut", "Fade out", clip.fadeOut.seconds, mixed: mixed(\.fadeOut))
            for row in [volume, fadeIn, fadeOut] {
                row.isEnabled = !clip.muted || mixed(\.muted)
                soundSec.addFull(row)
            }
            soundSec.isDirty = someMuted || [volume, fadeIn, fadeOut].contains(where: \.isModified)
            let mute = Toggle(checkboxWithTitle: count > 1 ? "Mute these clips" : "Mute this clip", target: nil, action: nil)
            mute.state = clip.muted ? .on : .off
            register(mute, "muted") { [weak self] c in
                guard let self else { return }
                self.run("clip.setAudio", ["ids": self.ids, "muted": .bool((c as? NSButton)?.state == .on)])
            }
            soundSec.add(mute)
            addFull(soundSec)
        }

        // Fit and crop (video clips, never native text/shape layers)
        if asset.info.video != nil, !isNativeLayer { buildCrop(clip, isCodeLayer: isCodeLayer) }

        // Any single clip can show other media, a still or a title too.
        let replace = count == 1 ? replaceMenu(asset) : nil

        // Slip and replace: only what runs has other parts to slip to.
        if count == 1, !asset.isImage, !isNativeLayer {
            let slipSec = FoldingSection(key: "clip.slip", title: replace == nil ? "Slip" : "Slip and replace", defaultOpen: false, showDivider: true)
            let offsetLabel = NSTextField(labelWithString: String(format: "%.2fs", clip.sourceStart.seconds))
            offsetLabel.font = Theme.digits(11, .medium)
            offsetLabel.textColor = Theme.quiet
            offsetLabel.alignment = .center
            let rate = asset.info.video?.frameRate ?? 0
            let frame = rate > 0 ? 1 / rate : (project?.settings.frameRate ?? .fps30).frameDuration.seconds
            let jog = NSStackView(views: [
                slipButton(-1.0, "−1s"), slipButton(-frame, "−1f"),
                offsetLabel,
                slipButton(frame, "+1f"), slipButton(1.0, "+1s"),
            ])
            jog.spacing = 4
            jog.alignment = .centerY
            slipSec.add(jog)
            if let replace { slipSec.add(replace) }
            addFull(slipSec)
        } else if let replace {
            let row = NSStackView(views: [replace, NSView()])
            addFull(row)
        }

        // Person matte (footage only)
        if isFootage, !asset.isImage {
            let matteSec = FoldingSection(key: "clip.matte", title: "Person cut-out", defaultOpen: asset.matte != nil, showDivider: true)
            matteSec.isDirty = asset.matte != nil
            let seg = SegmentedChoice(segments: [
                SegmentedChoice.Segment("Off"),
                SegmentedChoice.Segment("On Mac", toolTip: "Detect person on this Mac"),
                SegmentedChoice.Segment("Masks", toolTip: "Use imported masks"),
            ], selected: asset.matte == .vision ? 1 : asset.matte == .imported ? 2 : 0, height: 24)
            seg.setAccessibilityLabel("Person cut-out mode")
            register(seg, "matte") { [weak self] c in
                guard let self, let asset = self.asset, let s = c as? SegmentedChoice, let idx = s.selectedIndex else { return }
                self.run("media.setMatte", ["id": .string(asset.id.raw), "source": .string(["none", "vision", "imported"][idx])])
            }
            matteSec.addFull(seg)
            if asset.matte != nil {
                matteSec.add(NSStackView(views: [button("Make", #selector(matteGenerate)), button("Status", #selector(matteStatus))]))
            }
            addFull(matteSec)
        }
    }

    private func replaceMenu(_ asset: MediaAsset) -> NSView? {
        let others = (project?.media ?? []).filter { $0.id != asset.id && !$0.isHyperFrames && ($0.info.video != nil) == (asset.info.video != nil) }
        guard !others.isEmpty else { return nil }
        let pop = SoftPopUp(frame: .zero, pullsDown: true)
        pop.addItem(withTitle: "Replace media…")
        for m in others {
            pop.menu?.addItem(NSMenuItem(title: m.name, action: nil, keyEquivalent: ""))
            pop.lastItem?.representedObject = m.id.raw
        }
        pop.controlSize = .small
        pop.target = self
        pop.action = #selector(replaceMedia(_:))
        controls["replace"] = pop
        return pop
    }

    private func slipButton(_ by: Double, _ title: String) -> SoftButton {
        let b = button(title, #selector(slip(_:)))
        b.identifier = .init(String(by))
        return b
    }

    private func buildHyperFrames(_ asset: MediaAsset) {
        addFull(note("A HyperFrames page. Your agent changes it through its files; here you can render what is out of date and check it."))
        addFull(NSStackView(views: [button("Render", #selector(hfRender)), button("Status", #selector(hfStatus)),
                                    button("Check", #selector(hfCheck))]))
    }

    private func buildTrackSound() {
        let name = track?.name ?? "main track"
        let openByDefault = clip == nil || asset?.info.video == nil
        let sec = FoldingSection(key: "clip.trackSound", title: track?.kind == .audio ? "Sound on \(name)" : "Main track sound",
                                 defaultOpen: openByDefault, showDivider: true)
        sec.add(buttonRows([button("Find pauses", #selector(findSilence)), button("Remove pauses", #selector(applySilence)), button("Close gaps", #selector(closeGaps)),
                            button("Even loudness", #selector(normalize)), button("Measure", #selector(loudness)), button("Soften cuts", #selector(joinFades))]))
        addFull(sec)
    }

    // MARK: actions

    var ids: JSONValue { .array(selection.map { .string($0.raw) }) }
    private var trackArg: [String: JSONValue] {
        guard let t = track, t.kind == .audio else { return [:] }
        return ["track": .string(t.id.raw)]
    }

    @objc private func slip(_ b: NSButton) {
        guard let clip, let by = Double(b.identifier?.rawValue ?? "") else { return }
        run("clip.slip", ["id": .string(clip.id.raw), "by": .number(by)])
    }

    @objc private func replaceMedia(_ p: NSPopUpButton) {
        guard let clip, let id = p.selectedItem?.representedObject as? String else { return }
        run("clip.replaceMedia", ["id": .string(clip.id.raw), "asset": .string(id)])
    }

    @objc private func matteGenerate() {
        guard let asset else { return }
        report("matte.generate", ["id": .string(asset.id.raw)]) { r in "Making the matte (job \(r["jobId"]?.stringValue ?? "")); the timeline picks it up chunk by chunk." }
    }

    @objc private func matteStatus() {
        guard let asset else { return }
        report("matte.status", ["id": .string(asset.id.raw)]) { r in
            let files = r["mattes"]?.arrayValue ?? []
            return files.map { f in
                if let problem = f["problem"]?.stringValue { return "Matte: \(problem)" }
                let chunks = f["chunks"]?.arrayValue ?? []
                let made = chunks.filter { $0["state"]?.stringValue == "current" }.count
                return "Matte: \(made) of \(chunks.count) chunks made" + (f["stability"]?["iouMedian"]?.doubleValue.map { String(format: ", frame-to-frame overlap %.3f", $0) } ?? "")
            }.joined(separator: "\n")
        }
    }

    @objc private func hfRender() {
        guard let asset else { return }
        report("hf.render", ["id": .string(asset.id.raw)]) { r in "Rendering (job \(r["jobId"]?.stringValue ?? "")); each slice shows when done." }
    }

    @objc private func hfStatus() {
        guard let asset else { return }
        report("hf.status", ["id": .string(asset.id.raw)]) { r in
            let slices = r["slices"]?.arrayValue ?? []
            var by: [String: Int] = [:]
            for s in slices { by[s["state"]?.stringValue ?? "?", default: 0] += 1 }
            return "Slices: " + by.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        }
    }

    @objc private func hfCheck() {
        guard let asset else { return }
        report("hf.check", ["id": .string(asset.id.raw)]) { r in
            let out = (r["output"]?.stringValue ?? "").split(separator: "\n").suffix(6).joined(separator: "\n")
            return (r["ok"]?.boolValue == true ? "Check passed" : "Check found problems") + (out.isEmpty ? "" : "\n" + out)
        }
    }

    @objc private func findSilence() {
        report("audio.findSilence", trackArg) { r in
            "\(Int(r["count"]?.doubleValue ?? 0)) pauses, \(String(format: "%.1f", r["removedSeconds"]?.doubleValue ?? 0)) s would go. Remove pauses cuts them in one undo step."
        }
    }

    @objc private func applySilence() {
        report("audio.applySilenceCuts", trackArg) { r in
            "Removed \(Int(r["count"]?.doubleValue ?? 0)) pauses (\(String(format: "%.1f", r["removedSeconds"]?.doubleValue ?? 0)) s)." + ((NSApp.delegate as? AppDelegate)?.glyphs(tool: "history.undo", args: .object(["whole": .bool(true)])).map { " Undo with \($0)." } ?? "")
        }
    }

    @objc private func normalize() {
        report("audio.normalize", trackArg) { r in
            String(format: "Gain %+.1f dB set: %.1f LUFS, peak %.1f dBFS", r["gainDB"]?.doubleValue ?? 0,
                   r["expectedLUFS"]?.doubleValue ?? .nan, r["expectedPeakDBFS"]?.doubleValue ?? .nan)
        }
    }

    @objc private func loudness() {
        report("audio.loudness", [:]) { r in
            String(format: "Timeline: %.1f LUFS integrated, peak %.1f dBFS", r["integratedLUFS"]?.doubleValue ?? .nan,
                   r["samplePeakDBFS"]?.doubleValue ?? .nan)
        }
    }

    @objc private func closeGaps() {
        var a = trackArg
        if a.isEmpty, let t = track { a["track"] = .string(t.id.raw) }
        run("timeline.closeGaps", a)
    }

    @objc private func joinFades() {
        var a = trackArg
        if a.isEmpty, let t = track, t.kind != .overlay { a["track"] = .string(t.id.raw) }
        a["duration"] = .number(0.05)
        run("timeline.setJoinFades", a)
    }

    func report(_ tool: String, _ args: [String: JSONValue], _ text: @escaping @MainActor (JSONValue) -> String) {
        resultLabel.stringValue = "\(tool)…"
        if resultLabel.superview == nil { addFull(resultLabel) }
        Task {
            guard let r = await owner?.callTool(tool, .object(args)) else { resultLabel.stringValue = ""; return }
            resultLabel.stringValue = text(r)
        }
    }

    // MARK: small views

    /// The fader the volume slider uses now (its right end reaches a gain set above the usual top).
    private(set) var fader = VolumeFader.standard

    static func formatDB(_ g: Double) -> String {
        g <= VolumeFader.standard.floor ? "-60 dB" : String(format: "%+.1f dB", g).replacingOccurrences(of: "+0.0", with: "0.0")
    }

    /// Volume on an audio taper.
    private func volumeRow(_ gain: Double) -> ParameterRow {
        let fader = VolumeFader.standard.covering(clips.map(\.gainDB).max() ?? gain)
        self.fader = fader
        let s = TrackSlider(value: fader.position(of: gain), minValue: 0, maxValue: 1, target: nil, action: nil)
        s.style = .taper(fader)
        s.origin = fader.position(of: 0)
        s.fineStep = 0.02
        s.coarseStep = 0.08
        s.setAccessibilityLabel("Volume")
        s.valueFormatter = { Self.formatDB(fader.gain(at: $0)) }

        let field = ScrubNumberField(width: 58)
        field.follow(s, step: 0.5, format: Self.formatDB, limits: -60...24,
                     toSlider: { fader.position(of: $0) }, fromSlider: { fader.gain(at: $0) })
        field.value = gain
        field.setAccessibilityLabel("Volume value")

        let row = ParameterRow(label: "Volume", control: s, number: field) { [weak self] in
            guard let self else { return }
            self.run("clip.setAudio", ["ids": self.ids, "gainDB": .number(0)])
        }
        register(s, "gainDB") { [weak self, weak field, weak row] c in
            guard let self else { return }
            // The number set it if both stand at the same place. Past an end of
            // the track, or between two steps of it, only the number has the value.
            let typed = field.flatMap { fader.position(of: $0.value) == c.doubleValue ? $0.value : nil }
            let g = typed ?? fader.gain(at: c.doubleValue)
            field?.value = g
            row?.isModified = abs(g) > 0.05
            if TrackSlider.isFinal(c) { self.run("clip.setAudio", ["ids": self.ids, "gainDB": .number(g)]) }
        }
        let isMixed = mixed(\.gainDB)
        row.isModified = abs(gain) > 0.05 || isMixed
        (s.isMixed, field.isMixed) = (isMixed, isMixed)
        return row
    }

    /// A fade's length. Longer than 5 s can be typed.
    private func fadeRow(_ key: String, _ text: String, _ value: Double, mixed isMixed: Bool) -> ParameterRow {
        let s = TrackSlider(value: value, minValue: 0, maxValue: 5, target: nil, action: nil)
        s.style = .unipolar
        s.origin = 0
        s.fineStep = 0.05
        s.coarseStep = 0.25
        s.setAccessibilityLabel(text)
        s.valueFormatter = { ControlDraw.format($0) + " s" }
        let field = ScrubNumberField(width: 54)
        field.follow(s, unit: " s", step: 0.05, limits: 0...3600)
        field.setAccessibilityLabel("\(text) value")
        let row = ParameterRow(label: text, control: s, number: field) { [weak self] in
            guard let self else { return }
            self.run("clip.setAudio", ["ids": self.ids, key: .number(0)])
        }
        register(s, key) { [weak self, weak field, weak row] c in
            guard let self else { return }
            let v = (c.doubleValue * 100).rounded() / 100
            field?.value = v
            row?.isModified = v > 0.001
            if TrackSlider.isFinal(c) { self.run("clip.setAudio", ["ids": self.ids, key: .number(v)]) }
        }
        row.isModified = value > 0.001 || isMixed
        (s.isMixed, field.isMixed) = (isMixed, isMixed)
        return row
    }

    func button(_ t: String, _ a: Selector) -> SoftButton {
        let b = SoftButton(title: t, target: self, action: a)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }
}
