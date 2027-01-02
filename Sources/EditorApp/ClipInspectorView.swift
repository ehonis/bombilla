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
    /// What the button pressed last said, and the line it stands in (ClipAnswer.swift).
    var answer: ClipAnswer?
    let answerLine = AnswerLine()

    override init(frame: NSRect) {
        super.init(frame: frame)
        answerLine.panel = self
        if let clip = content.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            for moved in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(followAnswer), name: moved, object: clip)
            }
        }
        rebuild()
    }

    @objc private func followAnswer() { answerLine.follow() }

    /// Details is open only while its answer is the one in the panel.
    override func rebuild() {
        super.rebuild()
        guard answerLine.popup.isShown else { return }
        if answerLine.superview == nil { return answerLine.popup.closeAtOnce() }
        layoutSubtreeIfNeeded()
        answerLine.follow()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Another tab came to the front: its controls are about the real picture.
        if window == nil {
            owner?.playerView.overlay.exitSpecialMode()
            answerLine.popup.closeAtOnce()
        }
        owner?.playerView.overlay.onModeChange = { [weak self] in self?.showPictureModes() }
        showPictureModes()
    }

    func update(project p: Project?, selection: [EntityID]) {
        project = p
        self.selection = selection
        dropOldAnswer()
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

    var track: Track? {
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
                buildHeader(clip, kind: "HyperFrames", name: asset.name)
                buildHyperFrames(asset)
                if let row = anchorRow(clip) { addFull(row) }
            } else {
                buildClip(clip, asset)
            }
            if asset.info.video != nil { buildMask(clip) }
            if asset.layer == nil, !asset.isHyperFrames { buildCredit(asset) }
        } else {
            addFull(note("Select a clip to change its speed, sound and crop, or to cover a face in it."))
        }
        buildTrackSound()
        placeAnswer()
    }

    /// The name, and under it in one quiet line what it is and how long. With
    /// nothing selected it says which clip this is: the panel follows the playhead.
    private func buildHeader(_ clip: Clip, kind: String, name: String) {
        let count = selection.count, follows = owner?.timeline.selection.isEmpty == true
        let length = String(format: "%.1f s", locale: Locale(identifier: "en_US"), clips.reduce(0) { $0 + $1.duration.seconds })
        let line = note(count > 1 ? "\(length) together" : "\(follows ? "Under the playhead" : kind) · \(length)")
        line.identifier = .init("clip.kind")
        let head = NSStackView(views: [title(count > 1 ? "\(count) clips" : name), line])
        head.orientation = .vertical
        head.alignment = .leading
        head.spacing = 2
        addFull(head)
    }

    private func clipKindName(_ asset: MediaAsset) -> String {
        if let layer = asset.layer {
            switch layer.engine {
            case .text: return "Title"
            case .shape: return "Shape"
            case .html, .script: return "Graphic"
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

        buildHeader(clip, kind: clipKindName(asset), name: asset.name)

        // Layer controls (text, shape, html/script) come first
        if count == 1, asset.layer != nil { buildLayer(asset) }
        // What a graphic moves with is one of its own values.
        if asset.layer != nil, let row = anchorRow(clip) { addFull(row) }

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

        // Face covers (footage only, single selection)
        if isFootage, count == 1 { buildCovers(clip, asset) }

        // Slip and replace: only what runs has other parts to slip to, and any
        // single clip can show other media, a still or a title too.
        let replace = count == 1 ? replaceMenu(asset) : nil, moves = asset.layer == nil ? anchorRow(clip, name: 90) : nil
        let slips = count == 1 && !asset.isImage && !isNativeLayer
        if slips || replace != nil || moves != nil {
            let name = slips ? (replace == nil ? "Slip" : "Slip and replace") : replace != nil ? "Replace" : "Moves with a marker"
            let slipSec = FoldingSection(key: slips ? "clip.slip" : "clip.replace", title: name, defaultOpen: false, showDivider: true)
            slipSec.isDirty = moves != nil && clips.contains { $0.anchor != nil }
            if slips {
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
            }
            if let replace { slipSec.add(replace) }
            if let moves { slipSec.add(moves) }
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
            matteSec.addFull(seg)
            if asset.matte != nil {
                matteSec.add(NSStackView(views: [button("Make", #selector(matteGenerate)), button("How far is it?", #selector(matteStatus))]))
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
        addFull(NSStackView(views: [button("Render", #selector(hfRender)), button("How far is it?", #selector(hfStatus)),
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

    @objc private func matteGenerate(_ b: NSButton) {
        guard let asset else { return }
        ask("matte.generate", ["id": .string(asset.id.raw)], from: Self.key(b), "Cutting the person out") { _ in "Done. The film shows the cut-out now." }
    }

    @objc private func matteStatus(_ b: NSButton) {
        guard let asset else { return }
        ask("matte.status", ["id": .string(asset.id.raw)], from: Self.key(b), "Looking how far it is", Self.matteWords)
    }

    /// What `matte.status` found, in words.
    static func matteWords(_ r: JSONValue) -> String {
        let files = r["mattes"]?.arrayValue ?? []
        guard let odd = files.first(where: { $0["problem"] != nil }) else {
            return progress(files.flatMap { $0["chunks"]?.arrayValue ?? [] }, what: "The cut-out", button: "Make")
        }
        switch odd["problemCode"]?.stringValue {
        case EditorError.Code.notFound.rawValue: return noMasks
        case EditorError.Code.invalid.rawValue: return otherMasks
        default: return unreadMatte
        }
    }

    @objc private func hfRender(_ b: NSButton) {
        guard let asset else { return }
        ask("hf.render", ["id": .string(asset.id.raw)], from: Self.key(b), "Rendering") { _ in "Done. The film shows it as it is now." }
    }

    @objc private func hfStatus(_ b: NSButton) {
        guard let asset else { return }
        ask("hf.status", ["id": .string(asset.id.raw)], from: Self.key(b), "Looking how far it is") { r in
            Self.progress(r["slices"]?.arrayValue ?? [], what: "The page", button: "Render")
        }
    }

    /// How much of what is made in parts is ready, in words.
    private static func progress(_ parts: [JSONValue], what: String, button: String) -> String {
        let ready = parts.filter { $0["state"]?.stringValue == "current" }.count
        if parts.isEmpty { return "\(what) is not on the timeline." }
        if ready == parts.count { return "\(what) is ready." }
        return ready == 0 ? "\(what) is not made yet. Press \(button)." : "\(what) is \(Int(Double(ready) / Double(parts.count) * 100))% ready. \(button) does the rest."
    }

    @objc private func hfCheck(_ b: NSButton) {
        guard let asset else { return }
        ask("hf.check", ["id": .string(asset.id.raw)], from: Self.key(b), "Checking the page",
            details: { ($0["output"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }) { r in
            // 127: the system knows no program of that name.
            if r["status"]?.doubleValue == 127 { return Self.noHyperFrames }
            return r["ok"]?.boolValue == true ? "No problems found." : "The page has problems. Ask your agent to check it and fix them."
        }
    }

    /// "1 pause (0.8 s)"
    private static func pauses(_ r: JSONValue) -> String? {
        let n = Int(r["count"]?.doubleValue ?? 0)
        return n == 0 ? nil : "\(n) pause\(n == 1 ? "" : "s") (\(String(format: "%.1f", r["removedSeconds"]?.doubleValue ?? 0)) s)"
    }

    @objc private func findSilence(_ b: NSButton) {
        ask("audio.findSilence", trackArg, from: Self.key(b), about: .track, "Looking for pauses") { r in
            Self.pauses(r).map { "Found \($0). Remove pauses cuts them out." } ?? "No pauses found."
        }
    }

    @objc private func applySilence(_ b: NSButton) {
        ask("audio.applySilenceCuts", trackArg, from: Self.key(b), about: .track, "Cutting the pauses out") { r in
            guard let cut = Self.pauses(r) else { return "No pauses found." }
            return "Removed \(cut)." + ((NSApp.delegate as? AppDelegate)?.glyphs(tool: "history.undo", args: .object(["whole": .bool(true)])).map { " \($0) brings them back." } ?? "")
        }
    }

    @objc private func normalize(_ b: NSButton) {
        ask("audio.normalize", trackArg, from: Self.key(b), about: .track, "Evening out the loudness") { r in
            String(format: "Volume changed by %+.1f dB. The loudness is %.1f LUFS now, the loudest moment %.1f dB.", r["gainDB"]?.doubleValue ?? 0,
                   r["expectedLUFS"]?.doubleValue ?? .nan, r["expectedPeakDBFS"]?.doubleValue ?? .nan)
        }
    }

    @objc private func loudness(_ b: NSButton) {
        ask("audio.loudness", [:], from: Self.key(b), about: .film, "Measuring the film") { r in
            String(format: "The film’s loudness is %.1f LUFS, its loudest moment %.1f dB.", r["integratedLUFS"]?.doubleValue ?? .nan,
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
        b.identifier = .init(NSStringFromSelector(a))
        return b
    }

    private static func key(_ b: NSButton) -> String { b.identifier?.rawValue ?? "" }
}
