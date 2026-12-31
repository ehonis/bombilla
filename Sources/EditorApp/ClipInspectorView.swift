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

    /// Slider rows: identifier → (ScrubNumberField, ParameterRow).
    private var numericRows: [String: (ScrubNumberField, ParameterRow)] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        resultLabel.font = Theme.small
        resultLabel.textColor = Theme.quiet
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        owner?.playerView.overlay.onModeChange = { [weak self] in self?.refresh() }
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

    var clip: Clip? {
        guard let p = project, let id = selection.first, let (t, c) = try? p.locate(clip: id) else { return nil }
        return p.tracks[t].clips[c]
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

    override var subject: EntityID? { selection.first }

    override func build() {
        numericRows = [:]
        stateLabel = nil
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
            speedSec.isDirty = abs(clip.speed - 1) > 0.005
            let speedCtl = SteppedSpeedControl()
            speedCtl.speed = clip.speed
            speedCtl.sourceDuration = clip.sourceDuration.seconds
            speedCtl.onChange = { [weak self] v, final in
                guard let self, final else { return }
                self.run("clip.setSpeed", ["ids": self.ids, "speed": .number(max(0.1, v))])
            }
            controls["speed"] = speedCtl.slider
            speedSec.add(speedCtl)
            speedCtl.widthAnchor.constraint(equalTo: speedSec.body.widthAnchor).isActive = true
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
            soundSec.isDirty = abs(clip.gainDB) > 0.05 || clip.fadeIn.seconds > 0.001 || clip.fadeOut.seconds > 0.001 || clip.muted

            let volRow = volumeRow(clip.gainDB, muted: clip.muted)
            let fadeInRow = sliderRow("fadeIn", "Fade in", clip.fadeIn.seconds, 0...5, unit: " s", style: .unipolar, step: 0.05, defaultValue: 0)
            let fadeOutRow = sliderRow("fadeOut", "Fade out", clip.fadeOut.seconds, 0...5, unit: " s", style: .unipolar, step: 0.05, defaultValue: 0)
            fadeInRow.isEnabled = !clip.muted
            fadeOutRow.isEnabled = !clip.muted

            let mute = Toggle(checkboxWithTitle: "Mute this clip", target: self, action: #selector(muteChanged(_:)))
            mute.state = clip.muted ? .on : .off
            controls["muted"] = mute

            for v in [volRow, fadeInRow, fadeOutRow] as [NSView] {
                soundSec.add(v)
                v.widthAnchor.constraint(equalTo: soundSec.body.widthAnchor).isActive = true
            }
            soundSec.add(mute)
            addFull(soundSec)
        }

        // Fit and crop (video clips, never native text/shape layers)
        if asset.info.video != nil, !isNativeLayer {
            let tr = clip.transform
            let hasCrop = tr.cropLeft > 0.001 || tr.cropRight > 0.001 || tr.cropTop > 0.001 || tr.cropBottom > 0.001
            let fitSec = FoldingSection(key: "clip.crop", title: "Fit and crop", defaultOpen: !isCodeLayer || hasCrop, showDivider: true) { [weak self] in
                guard let self else { return }
                self.run("clip.setTransform", ["ids": self.ids, "fit": .string("fit"), "cropLeft": .number(0), "cropRight": .number(0), "cropTop": .number(0), "cropBottom": .number(0)])
            }
            fitSec.isDirty = tr.fit != .fit || hasCrop

            let fitSeg = SegmentedChoice(segments: [
                SegmentedChoice.Segment("Fit", symbol: "arrow.down.right.and.arrow.up.left", toolTip: "Fit the whole picture inside the canvas"),
                SegmentedChoice.Segment("Fill", symbol: "arrow.up.left.and.arrow.down.right", toolTip: "Fill the canvas, cropping edges if needed"),
            ], selected: tr.fit == .fit ? 0 : 1, height: 26)
            fitSeg.setAccessibilityLabel("Fit mode")
            register(fitSeg, "fit") { [weak self] c in
                guard let self, let seg = c as? SegmentedChoice, let idx = seg.selectedIndex else { return }
                self.run("clip.setTransform", ["ids": self.ids, "fit": .string(idx == 0 ? "fit" : "fill")])
            }
            fitSec.add(fitSeg)
            fitSeg.widthAnchor.constraint(equalTo: fitSec.body.widthAnchor).isActive = true

            // On-picture crop toggle + reset button
            let cropOnPic = SoftButton(title: "Crop on picture", target: self, action: #selector(toggleCropOnPicture))
            cropOnPic.image = Theme.symbol("crop", 11, .medium)
            cropOnPic.imagePosition = .imageLeading
            cropOnPic.look = isCropModeActive ? .main : .plain
            cropOnPic.toolTip = "Drag crop edges directly on the video preview"
            controls["crop.onPicture"] = cropOnPic

            let resetCrop = SoftButton(title: "Reset crop", target: self, action: #selector(resetCropPressed))
            resetCrop.isHidden = !hasCrop
            let cropActionRow = NSStackView(views: [cropOnPic, resetCrop, NSView()])
            cropActionRow.spacing = 6
            fitSec.add(cropActionRow)
            cropActionRow.widthAnchor.constraint(equalTo: fitSec.body.widthAnchor).isActive = true

            // Compact 2×2 scrubby % grid for exact crop values
            func cropField(_ key: String, _ title: String, _ value: Double) -> NSView {
                let l = label(title)
                l.font = Theme.small
                l.widthAnchor.constraint(equalToConstant: 44).isActive = true
                let f = ScrubNumberField(value: (value * 100).rounded(), range: 0...90, step: 1, unit: "%", width: 58)
                f.shy = false
                f.defaultValue = 0
                f.setAccessibilityLabel("Crop \(title.lowercased())")
                f.identifier = .init(key)
                f.onValueChange = { [weak self] pct, final in
                    guard let self else { return }
                    let frac = min(0.9, max(0, (pct / 100 * 1000).rounded() / 1000))
                    if final {
                        self.run("clip.setTransform", ["ids": self.ids, key: .number(frac)])
                        self.owner?.endPreview()
                    } else if var p = self.project {
                        for id in self.selection {
                            guard let (t, c) = try? p.locate(clip: id) else { continue }
                            switch key {
                            case "cropLeft": p.tracks[t].clips[c].transform.cropLeft = frac
                            case "cropRight": p.tracks[t].clips[c].transform.cropRight = frac
                            case "cropTop": p.tracks[t].clips[c].transform.cropTop = frac
                            default: p.tracks[t].clips[c].transform.cropBottom = frac
                            }
                        }
                        self.owner?.preview(p)
                    }
                }
                controls[key] = f
                let pair = NSStackView(views: [l, f])
                pair.spacing = 6
                pair.alignment = .centerY
                return pair
            }
            let r1 = NSStackView(views: [cropField("cropLeft", "Left", tr.cropLeft), cropField("cropRight", "Right", tr.cropRight)])
            let r2 = NSStackView(views: [cropField("cropTop", "Top", tr.cropTop), cropField("cropBottom", "Bottom", tr.cropBottom)])
            r1.distribution = .fillEqually
            r2.distribution = .fillEqually
            r1.spacing = 12
            r2.spacing = 12
            let grid = NSStackView(views: [r1, r2])
            grid.orientation = .vertical
            grid.alignment = .leading
            grid.spacing = 6
            let gridCard = card(grid, inset: 8)
            r1.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
            r2.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
            fitSec.add(gridCard)
            gridCard.widthAnchor.constraint(equalTo: fitSec.body.widthAnchor).isActive = true
            addFull(fitSec)
        }

        // Slip and replace (single non-image, non-native clip)
        if count == 1, !asset.isImage, !isNativeLayer {
            let slipSec = FoldingSection(key: "clip.slip", title: "Slip and replace", defaultOpen: false, showDivider: true)
            let offsetLabel = NSTextField(labelWithString: String(format: "%.2fs", clip.sourceStart.seconds))
            offsetLabel.font = Theme.digits(11, .medium)
            offsetLabel.textColor = Theme.quiet
            offsetLabel.alignment = .center
            let jog = NSStackView(views: [
                slipButton(-1.0, "−1s"), slipButton(-1.0 / 30, "−1f"),
                offsetLabel,
                slipButton(1.0 / 30, "+1f"), slipButton(1.0, "+1s"),
            ])
            jog.spacing = 4
            jog.alignment = .centerY
            slipSec.add(jog)
            if let p = project {
                let others = p.media.filter { $0.id != asset.id && !$0.isHyperFrames && ($0.info.video != nil) == (asset.info.video != nil) }
                if !others.isEmpty {
                    let pop = SoftPopUp(frame: .zero, pullsDown: true)
                    pop.addItem(withTitle: "Replace media…")
                    for m in others {
                        pop.addItem(withTitle: m.name)
                        pop.lastItem?.representedObject = m.id.raw
                    }
                    pop.controlSize = .small
                    pop.target = self
                    pop.action = #selector(replaceMedia(_:))
                    controls["replace"] = pop
                    slipSec.add(pop)
                }
            }
            addFull(slipSec)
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
            matteSec.add(seg)
            seg.widthAnchor.constraint(equalTo: matteSec.body.widthAnchor).isActive = true
            if asset.matte != nil {
                matteSec.add(NSStackView(views: [button("Make", #selector(matteGenerate)), button("Status", #selector(matteStatus))]))
            }
            addFull(matteSec)
        }
    }

    private var isCropModeActive: Bool {
        // Wired to PictureOverlay.mode in Commit 4; false until then.
        owner?.playerView.overlay.isCropping == true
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
        sec.add(NSStackView(views: [button("Find pauses", #selector(findSilence)), button("Remove pauses", #selector(applySilence)), button("Close gaps", #selector(closeGaps))]))
        sec.add(NSStackView(views: [button("Even loudness", #selector(normalize)), button("Measure", #selector(loudness)), button("Soften cuts", #selector(joinFades))]))
        addFull(sec)
    }

    // MARK: actions

    var ids: JSONValue { .array(selection.map { .string($0.raw) }) }
    private var trackArg: [String: JSONValue] {
        guard let t = track, t.kind == .audio else { return [:] }
        return ["track": .string(t.id.raw)]
    }

    @objc private func toggleCropOnPicture() {
        owner?.playerView.overlay.toggleCropMode()
        rebuild()
    }

    @objc private func resetCropPressed() {
        run("clip.setTransform", ["ids": ids, "cropLeft": .number(0), "cropRight": .number(0), "cropTop": .number(0), "cropBottom": .number(0)])
    }

    @objc private func sliderChanged(_ s: NSSlider) {
        guard let key = s.identifier?.rawValue else { return }
        if key == "gainDB" {
            let g = fader.gain(at: s.doubleValue)
            numericRows[key]?.0.value = g
            numericRows[key]?.1.isModified = abs(g) > 0.05
            guard TrackSlider.isFinal(s), g != clip?.gainDB else { return }
            run("clip.setAudio", ["ids": ids, "gainDB": .number(g)])
            return
        }
        let v = (s.doubleValue * 100).rounded() / 100
        numericRows[key]?.0.value = v
        numericRows[key]?.1.isModified = abs(v) > 0.001
        guard TrackSlider.isFinal(s) else { return }
        switch key {
        case "speed": run("clip.setSpeed", ["ids": ids, "speed": .number(max(0.1, v))])
        case "gainDB", "fadeIn", "fadeOut": run("clip.setAudio", ["ids": ids, key: .number(v)])
        default: run("clip.setTransform", ["ids": ids, key: .number(v)])
        }
    }

    @objc private func muteChanged(_ b: NSButton) { run("clip.setAudio", ["ids": ids, "muted": .bool(b.state == .on)]) }

    @objc private func toggleSpeakerMute() {
        guard let clip else { return }
        run("clip.setAudio", ["ids": ids, "muted": .bool(!clip.muted)])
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
            "Removed \(Int(r["count"]?.doubleValue ?? 0)) pauses (\(String(format: "%.1f", r["removedSeconds"]?.doubleValue ?? 0)) s). Undo with ⌘Z."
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

    /// Volume on an audio taper with speaker-mute icon button and fader track.
    private func volumeRow(_ gain: Double, muted: Bool) -> NSView {
        fader = VolumeFader.standard.covering(gain)
        let pos = fader.position(of: gain)
        let s = TrackSlider(value: pos, minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged(_:)))
        s.identifier = .init("gainDB")
        s.style = .taper(fader)
        s.origin = fader.position(of: 0)
        s.detents = [fader.position(of: 0)]
        s.fineStep = 0.02
        s.coarseStep = 0.08
        s.isEnabled = !muted
        s.setAccessibilityLabel("Volume")
        let faderCopy = fader
        s.valueFormatter = { Self.formatDB(faderCopy.gain(at: $0)) }
        controls["gainDB"] = s

        let field = ScrubNumberField(value: gain, range: fader.floor...fader.top, step: 0.5, unit: " dB", width: 58)
        field.follow(s, unit: " dB", step: 0.5, format: Self.formatDB,
                     toSlider: { faderCopy.position(of: $0) },
                     fromSlider: { faderCopy.gain(at: $0) }, width: 58)
        field.isEnabled = !muted
        field.setAccessibilityLabel("Volume dB")

        let speaker = SoftButton(image: Theme.symbol(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", 11, .medium, muted ? "Unmute" : "Mute") ?? NSImage(),
                                 target: self, action: #selector(toggleSpeakerMute))
        speaker.look = .bare
        speaker.side = 22
        speaker.contentTintColor = muted ? Theme.wrong : Theme.quiet
        speaker.toolTip = muted ? "Unmute clip" : "Mute clip"

        let row = ParameterRow(label: "Volume", labelWidth: 64, control: s, number: field) { [weak self] in
            self?.run("clip.setAudio", ["ids": self?.ids ?? .array([]), "gainDB": .number(0)])
        }
        row.isModified = abs(gain) > 0.05
        row.isEnabled = !muted
        numericRows["gainDB"] = (field, row)

        let combined = NSStackView(views: [speaker, row])
        combined.spacing = 4
        combined.alignment = .centerY
        return combined
    }

    func sliderRow(_ key: String, _ text: String, _ value: Double, _ range: ClosedRange<Double>, unit: String,
                   style: TrackSlider.TrackStyle = .neutral, step: Double = 0.1, defaultValue: Double = 0) -> ParameterRow {
        let s = TrackSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound, target: self, action: #selector(sliderChanged(_:)))
        s.identifier = .init(key)
        s.style = style
        s.origin = defaultValue
        s.fineStep = step
        s.coarseStep = step * 5
        s.setAccessibilityLabel(text)
        controls[key] = s

        let field = ScrubNumberField(value: value, range: range, step: step, unit: unit, width: 54)
        field.follow(s, unit: unit, step: step, width: 54)
        field.setAccessibilityLabel("\(text) value")

        let row = ParameterRow(label: text, labelWidth: 88, control: s, number: field) { [weak self] in
            guard let self else { return }
            s.doubleValue = defaultValue
            field.value = defaultValue
            self.sliderChanged(s)
        }
        row.isModified = abs(value - defaultValue) > 0.001
        numericRows[key] = (field, row)
        return row
    }

    func button(_ t: String, _ a: Selector) -> SoftButton {
        let b = SoftButton(title: t, target: self, action: a)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }
}
