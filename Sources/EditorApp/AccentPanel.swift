import AppKit
import EditorCore
import EditorKit
import MediaEngine
import UniformTypeIdentifiers
import WebKit

/// The owner's accent color for motion graphics (the hyperframes skill's
/// color gate, native): any RGB color, a two-stop gradient or three free
/// colors, picked on the video's own frame with a live preview of the kit
/// (on the frame, a cinematic scene, a full-screen cutaway). Saving runs
/// project.setAccent, like an agent's call; agents read it with accent.get.
@MainActor
final class AccentPanel: NSView, HoldsControls {
    weak var owner: MainWindowController?
    private var project: Project?
    /// The working pick: always three stops, the mode says how many are used.
    private var accent = Accent(mode: .solid, stops: ["#FF2D55", "#7A3CFF", "#2E6BF0"])
    /// The hand-picked light color, kept while the mix is on.
    private var handHi = "#FFFFFF"
    private var saved: Accent?
    /// The working pick as it was when a drag began: it is not in the project.
    private var before: (accent: Accent, handHi: String)?

    private let mode = SegmentedChoice(labels: ["Solid", "Gradient", "Three colors"], selected: 0, height: 26)
    let colorFields = [
        ColorSwatchField(hex: "#FF2D55", showsAlpha: false),
        ColorSwatchField(hex: "#7A3CFF", showsAlpha: false),
        ColorSwatchField(hex: "#2E6BF0", showsAlpha: false),
    ]
    private var rowLabels: [NSTextField] = []
    private var rows: [NSView] = []
    private let angleDial = RotaryDial(angle: 135, range: 0...360, defaultAngle: 135, detents: [0, 45, 90, 135, 180, 225, 270, 315])
    private let angleField = ScrubNumberField(value: 135, range: 0...360, step: 1, unit: "°", width: 54)
    private var angleRow: ParameterRow!
    private let hiMode = SegmentedChoice(labels: ["Mixed with white", "Picked"], selected: 0, height: 24)
    private let hiSlider = TrackSlider(value: 72, minValue: 30, maxValue: 95, target: nil, action: nil)
    private let hiField = ScrubNumberField(value: 72, range: 30...95, step: 1, unit: "%", width: 52)
    private var hiAutoRow: ParameterRow!
    private let hiColorField = ColorSwatchField(hex: "#FFFFFF", showsAlpha: false)
    private var hiManualRow: NSView!
    private let blank = Toggle(checkboxWithTitle: "Blank frame", target: nil, action: nil)
    private let examples = Toggle(checkboxWithTitle: "Show examples", target: nil, action: nil)
    private let metrics = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let preview = AccentPreview()
    private var previewHeight: NSLayoutConstraint!
    private var frameTask: Task<Void, Never>?
    private var frameFor: Time?
    /// A picture the owner chose instead of the playhead frame.
    private var ownImage = false

    init() {
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func label(_ s: String, _ width: CGFloat = 86) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = Theme.body
        l.textColor = Theme.quiet
        l.widthAnchor.constraint(equalToConstant: width).isActive = true
        return l
    }

    private func button(_ t: String, _ a: Selector) -> SoftButton {
        let b = SoftButton(title: t, target: self, action: a)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    private func build() {
        wantsLayer = true
        layer?.backgroundColor = Theme.pane.cgColor
        let title = NSTextField(labelWithString: "Accent color")
        title.font = Theme.heading
        title.textColor = Theme.text
        let hint = NSTextField(wrappingLabelWithString: "The color your titles, counters and wipes share. Pick from the video with the eyedropper.")
        hint.textColor = Theme.quiet
        hint.font = Theme.small

        mode.onSelect = { [weak self] idx in
            guard let self, Accent.Mode.allCases.indices.contains(idx) else { return }
            self.accent.mode = Accent.Mode.allCases[idx]
            self.refresh()
        }
        mode.setAccessibilityLabel("Accent mode")

        for i in 0..<3 {
            colorFields[i].onChange = { [weak self] hex, final in self?.changing(final); self?.set(i, hex) }
            let l = label("Color \(i + 1)")
            rowLabels.append(l)
            let r = NSStackView(views: [l, colorFields[i], NSView()])
            r.spacing = 8
            r.alignment = .centerY
            rows.append(r)
        }

        angleDial.target = self
        angleDial.action = #selector(angleChanged)
        angleDial.setAccessibilityLabel("Gradient angle")
        angleField.shy = false
        angleField.defaultValue = 135
        angleField.onValueChange = { [weak self] v, final in
            guard let self else { return }
            self.changing(final)
            self.accent.angle = v.rounded()
            self.angleDial.angle = self.accent.angle
            self.refresh()
        }
        let dialSpacer = NSView()
        dialSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let dialWrap = NSStackView(views: [angleDial, dialSpacer])
        dialWrap.alignment = .centerY
        angleRow = ParameterRow(label: "Angle", labelWidth: 86, control: dialWrap, number: angleField) { [weak self] in
            guard let self else { return }
            self.accent.angle = 135
            self.angleDial.angle = 135
            self.angleField.value = 135
            self.refresh()
        }

        hiMode.onSelect = { [weak self] idx in self?.hiModeChanged(index: idx) }
        hiMode.setAccessibilityLabel("Lighter version mode")

        hiSlider.origin = 72
        hiSlider.detents = [72]
        hiSlider.fineStep = 1
        hiSlider.coarseStep = 5
        hiSlider.target = self
        hiSlider.action = #selector(hiSliderChanged)
        hiSlider.setAccessibilityLabel("How light")
        hiField.follow(hiSlider, unit: "%", step: 1, limits: 30...95)
        hiAutoRow = ParameterRow(label: "How light", labelWidth: 86, control: hiSlider, number: hiField) { [weak self] in
            guard let self else { return }
            self.accent.hiPercent = 72
            self.hiSlider.doubleValue = 72
            self.hiField.value = 72
            self.refresh()
        }

        hiColorField.onChange = { [weak self] hex, final in self?.changing(final); self?.set(3, hex) }
        hiManualRow = NSStackView(views: [label("Light color"), hiColorField, NSView()])

        blank.target = self; blank.action = #selector(blankChanged)
        metrics.font = Theme.digits(11, .regular)
        metrics.maximumNumberOfLines = 4
        status.textColor = Theme.quiet
        status.font = Theme.small

        let hiTitle = NSTextField(labelWithString: "Lighter version")
        hiTitle.font = Theme.heading
        examples.target = self
        examples.action = #selector(examplesChanged)
        let frameButtons = NSStackView(views: [button("Image…", #selector(otherImage)), button("Playhead", #selector(playheadFrame))])
        frameButtons.spacing = 6
        let frameTools = NSStackView(views: [blank, examples, frameButtons])
        frameTools.orientation = .vertical
        frameTools.alignment = .leading
        frameTools.spacing = 10
        let frameRow = NSStackView(views: [preview, frameTools])
        frameRow.spacing = 14
        frameRow.alignment = .top
        let keep = button("Save pick", #selector(save))
        keep.look = .main
        let buttons = NSStackView(views: [keep, button("Copy CSS", #selector(copyCSS)), button("Clear", #selector(clear))])
        buttons.spacing = 6

        let stack = NSStackView(views: [title, hint, mode] + rows + [angleRow, hiTitle, hiMode, hiAutoRow, hiManualRow,
                                        metrics, buttons, status, frameRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(14, after: status)
        stack.setCustomSpacing(4, after: buttons)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 16, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let doc = TopDownView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        previewHeight = preview.heightConstraint()
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor), stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor), stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            mode.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            hiMode.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            angleRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            hiAutoRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            frameRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            preview.widthAnchor.constraint(equalTo: frameRow.widthAnchor, constant: -164),
            metrics.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            previewHeight,
        ])
        show()
    }

    // MARK: state

    /// Saved and working pick are the same choice.
    private func same(_ a: Accent?, _ b: Accent) -> Bool {
        guard let a else { return false }
        return a.mode == b.mode && a.used == b.used && (a.mode != .gradient || a.angle == b.angle)
            && a.hiManual == b.hiManual && a.accHi == b.accHi
    }

    private func statusText() -> String {
        saved == nil ? "No accent saved yet." : (same(saved, accent) ? "Saved." : "Not saved yet.")
    }

    func update(project p: Project?) {
        project = p
        if p?.accent != saved {
            saved = p?.accent
            before = nil
            if let a = saved {
                var stops = accent.stops
                for (i, s) in a.used.enumerated() { stops[i] = s }
                accent = Accent(mode: a.mode, stops: stops, angle: a.angle, hiPercent: a.hiPercent, hiColor: a.hiColor)
                if let h = a.hiColor { handHi = h }
            }
            show()
        }
        status.stringValue = statusText()
    }

    /// Shows the frame under the playhead behind the preview shapes.
    func playheadMoved(_ t: Time) {
        guard !ownImage, window != nil, !isHiddenOrHasHiddenAncestor, t != frameFor, let owner else { return }
        frameFor = t
        frameTask?.cancel()
        frameTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)   // only once the playhead rests
            guard !Task.isCancelled, let built = owner.runtime.player.built else { return }
            let image = try? await FrameCapture.timelineFrame(built, at: t, maxWidth: 720)
            guard !Task.isCancelled, self?.ownImage == false else { return }
            self?.preview.frame(image)
        }
    }

    private func show() {
        mode.selectedIndex = Accent.Mode.allCases.firstIndex(of: accent.mode) ?? 0
        for i in 0..<3 {
            colorFields[i].hex = accent.stops[i]
        }
        angleDial.angle = accent.angle
        angleField.value = accent.angle
        hiSlider.doubleValue = accent.hiPercent
        hiField.value = accent.hiPercent
        hiMode.selectedIndex = accent.hiManual ? 1 : 0
        hiColorField.hex = handHi
        refresh()
    }

    private func refresh() {
        let n = Accent.count(accent.mode)
        for i in 0..<3 { rows[i].isHidden = i >= n }
        rowLabels[0].stringValue = accent.mode == .solid ? "Color" : accent.mode == .gradient ? "Start color" : "Color 1"
        rowLabels[1].stringValue = accent.mode == .gradient ? "End color" : "Color 2"
        angleRow.isHidden = accent.mode != .gradient
        angleRow.isModified = abs(accent.angle - 135) > 0.5
        hiAutoRow.isHidden = accent.hiManual
        hiManualRow.isHidden = !accent.hiManual
        hiAutoRow.isModified = abs(accent.hiPercent - 72) > 0.5
        hiSlider.style = .gradient([Self.color(accent.stops[0]), .white])
        let ok = accent.inkContrast >= 4.5, glassOK = accent.glassContrast >= 4.5
        let background = accent.mode == .solid ? accent.acc : accent.mode == .gradient ? "the gradient" : "all three colors"
        var lines = [String(format: "%@ text on %@: %@ (%.1f to 1)", accent.ink == Accent.dark ? "Dark" : "White", background, ok ? "easy to read" : "hard to read", accent.inkContrast),
                     String(format: "As text on a dark panel: %@ (%.1f to 1)", glassOK ? "easy to read" : "hard to read", accent.glassContrast)]
        if !ok { lines.append("Neither dark nor white text reads well on every part of it") }
        metrics.stringValue = lines.joined(separator: "\n")
        metrics.textColor = ok ? Theme.quiet : Theme.wrong
        preview.accent = accent
        if project != nil { status.stringValue = statusText() }
    }

    // MARK: actions

    /// Comes before every change of a control that can be dragged.
    private func changing(_ final: Bool) {
        if final { before = nil } else if before == nil { before = (accent, handHi) }
    }

    func cancelDrags() {
        guard PanelFocus.dropDrags(in: self) else { return }
        if let before { (accent, handHi) = before }
        before = nil
        // Not at once: this also runs while AppKit takes the panel out of the window.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.show() } }
    }

    @objc private func angleChanged() {
        changing(angleDial.isFinal)
        accent.angle = angleDial.angle.rounded()
        angleField.value = accent.angle
        refresh()
    }

    @objc private func hiSliderChanged() {
        changing(hiSlider.isFinal)
        accent.hiPercent = hiSlider.doubleValue.rounded()
        hiField.value = accent.hiPercent
        refresh()
    }

    private func hiModeChanged(index: Int) {
        if index == 1 {
            if !accent.hiManual { handHi = accent.accHi }
            accent.hiColor = handHi
        } else {
            accent.hiColor = nil
        }
        show()
    }

    @objc private func blankChanged() {
        if blank.state == .on { examples.state = .off }
        updatePreview()
    }

    @objc private func examplesChanged() {
        if examples.state == .on { blank.state = .off }
        updatePreview()
    }

    private func updatePreview() {
        preview.hideKit = blank.state == .on
        preview.showExamples = examples.state == .on
        previewHeight.isActive = false
        previewHeight = preview.heightConstraint()
        previewHeight.isActive = true
    }

    private func set(_ target: Int, _ hex: String) {
        if target == 3 {
            handHi = hex
            accent.hiColor = hex
        } else {
            accent.stops[target] = hex
        }
        show()
    }

    @objc private func otherImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        Task {
            guard await Sheets.run(panel, on: self.window, about: owner) == .OK, let url = panel.url,
                  let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                                                           kCGImageSourceThumbnailMaxPixelSize: 1920] as CFDictionary)
            else { return }
            ownImage = true
            frameTask?.cancel()
            preview.frame(image)
        }
    }

    @objc private func playheadFrame() {
        ownImage = false
        frameFor = nil
        if let t = owner?.runtime.player.currentTime { playheadMoved(t) }
    }

    @objc private func save() {
        guard let owner else { return }
        var args: [String: JSONValue] = ["mode": .string(accent.mode.rawValue), "stops": .array(accent.used.map { .string($0) }),
                                         "hiPercent": .number(accent.hiPercent), "hiColor": .string(accent.hiColor ?? "auto")]
        if accent.mode == .gradient { args["angle"] = .number(accent.angle) }
        Task { await owner.runTool("project.setAccent", .object(args)) }
    }

    @objc private func clear() {
        guard let owner else { return }
        Task { await owner.runTool("project.setAccent", .object(["mode": .string("none")])) }
    }

    @objc private func copyCSS() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(accent.css, forType: .string)
        status.stringValue = "CSS copied."
    }

    static func color(_ hex: String) -> NSColor {
        guard let (r, g, b) = Accent.rgb(hex) else { return .red }
        return NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }

    static func hex(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? c
        return Accent.hex(s.redComponent * 255, s.greenComponent * 255, s.blueComponent * 255)
    }
}

/// The preview never scrolls itself: the wheel scrolls the panel around it.
private final class PassScrollWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}

/// One lower third over the picture. The examples use separate scenes so
/// titles in the picture stay clear. WebKit draws the same CSS as the render.
@MainActor
final class AccentPreview: NSView, WKNavigationDelegate {
    var accent = Accent(mode: .solid, stops: ["#FF2D55"]) { didSet { push() } }
    var showExamples = false { didSet { run("examples(\(showExamples))") } }
    var hideKit = false { didSet { run("hideKit(\(hideKit))") } }
    private let web: PassScrollWebView
    private var loaded = false
    private var pending: [String] = []
    private var frameURL: String?

    /// Match the page's 9:16 frame and, when open, the two examples
    /// below it (10 pt between the rows and between the two pictures).
    func heightConstraint() -> NSLayoutConstraint {
        heightAnchor.constraint(equalTo: widthAnchor, multiplier: showExamples ? 24 / 9 : 16 / 9, constant: showExamples ? 2 : 1)
    }

    override init(frame: NSRect) {
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true
        web = PassScrollWebView(frame: .zero, configuration: config)
        super.init(frame: frame)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.translatesAutoresizingMaskIntoConstraints = false
        addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: leadingAnchor), web.trailingAnchor.constraint(equalTo: trailingAnchor),
            web.topAnchor.constraint(equalTo: topAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        web.loadHTMLString(Self.page, baseURL: nil)
    }

    convenience init() { self.init(frame: .zero) }

    required init?(coder: NSCoder) { fatalError() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        push()
        if let frameURL { run("setFrame(\(Self.quoted(frameURL)))") }
        run("hideKit(\(hideKit))")
        for js in pending { webView.evaluateJavaScript(js) }
        pending = []
    }

    func frame(_ image: CGImage?) {
        guard let image else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return }
        frameURL = "data:image/jpeg;base64," + jpeg.base64EncodedString()
        if loaded, let frameURL { web.evaluateJavaScript("setFrame(\(Self.quoted(frameURL)))") }
    }

    private func run(_ js: String) {
        if loaded { web.evaluateJavaScript(js) } else { pending.append(js) }
    }

    private func push() {
        guard loaded else { return }
        let a = accent
        let vars = ["--acc": a.acc, "--acc2": a.acc2, "--acc-hi": a.accHi, "--acc-ink": a.ink,
                    "--ang": "\(Int(a.mode == .gradient ? a.angle : 135))deg", "--c1": a.c1, "--c2": a.c2, "--c3": a.c3]
        let obj = vars.map { "\(Self.quoted($0.key)):\(Self.quoted($0.value))" }.joined(separator: ",")
        web.evaluateJavaScript("setVars({\(obj)})")
    }

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The preview page: the kit's CSS on three 1080 × 1920 stages, scaled to fit.
    static let page = #"""
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <style>
    :root { --acc: #FF0000; --acc2: #FF0000; --acc-hi: #FFB8B8; --acc-ink: #0A0A12; --ang: 135deg;
      --c1: #FF0000; --c2: #FF0000; --c3: #FF0000;
      --acc-grad: linear-gradient(var(--ang), var(--acc), var(--acc2));
      --glow: color-mix(in srgb, var(--acc) 55%, transparent); --glass: rgba(12, 13, 20, .58); }
    * { box-sizing: border-box; }
    html, body { margin: 0; background: transparent; overflow: hidden; font-family: -apple-system, "SF Pro Display", sans-serif; }
    .wrap { display: flex; flex-direction: column; align-items: center; gap: 10px; }
    .row2 { display: flex; gap: 10px; width: 100%; }
    .vp { position: relative; border-radius: 12px; overflow: hidden; background: #000; flex: 0 0 auto; }
    .cap { display: none; }
    .stage { position: absolute; left: 0; top: 0; width: 1080px; height: 1920px; transform-origin: 0 0; overflow: hidden; }
    .stage img.bg { position: absolute; inset: 0; width: 1080px; height: 1920px; object-fit: cover; }
    #stCine { background: #05060D; color: #fff; }
    #stCine .au { position: absolute; border-radius: 50%; filter: blur(120px); opacity: .55; }
    #stCine .w { position: absolute; left: 60px; width: 960px; text-align: center; font-weight: 900; white-space: nowrap; line-height: 1.25; }
    #stCine .gl { text-shadow: 0 0 18px var(--c1), 0 0 60px color-mix(in srgb, var(--c1) 60%, transparent), 0 0 120px color-mix(in srgb, var(--c2) 55%, transparent); }
    #stCine .gr { background: linear-gradient(100deg, var(--c1), var(--c2) 55%, var(--c3)); -webkit-background-clip: text; background-clip: text; color: transparent; filter: drop-shadow(0 0 26px color-mix(in srgb, var(--c2) 75%, transparent)); }
    #stCine .tl { position: absolute; width: 280px; height: 280px; border-radius: 68px; background: linear-gradient(160deg, rgba(255,255,255,.16), rgba(255,255,255,.04)); border: 3px solid rgba(255,255,255,.55); box-shadow: 0 0 40px color-mix(in srgb, var(--c2) 70%, transparent); }
    #stCine .tl i { position: absolute; left: 60px; top: 60px; width: 160px; height: 160px; border-radius: 42px; background: linear-gradient(135deg, var(--c1), var(--c2)); }
    #stCine .nd { position: absolute; width: 150px; height: 150px; border-radius: 75px; background: radial-gradient(circle at 35% 30%, #3A4660, #0B0E1A 64%); border: 5px solid var(--c1); box-shadow: 0 0 26px var(--c1), 0 0 80px color-mix(in srgb, var(--c1) 45%, transparent); text-align: center; line-height: 140px; font-size: 76px; font-weight: 900; }
    #stCine .bx { position: absolute; left: 290px; top: 1560px; width: 500px; height: 150px; border-radius: 34px; background: linear-gradient(100deg, var(--c1), var(--c2)); color: var(--acc-ink); text-align: center; line-height: 150px; font-size: 96px; font-weight: 900; box-shadow: 0 0 40px color-mix(in srgb, var(--c2) 70%, transparent); }
    .k { position: absolute; }
    .k-vio { height: 96px; padding: 0 44px; border-radius: 48px; display: flex; align-items: center; gap: 16px; white-space: nowrap; font-weight: 700; font-size: 46px; background: var(--acc-grad); color: var(--acc-ink); box-shadow: 0 0 34px var(--glow); }
    .k-gl { height: 80px; padding: 0 34px; border-radius: 40px; display: flex; align-items: center; gap: 14px; white-space: nowrap; font-weight: 700; font-size: 38px; color: #fff; background: var(--glass); backdrop-filter: blur(18px); -webkit-backdrop-filter: blur(18px); box-shadow: 0 12px 30px rgba(0,0,0,.28); }
    .k-gl svg * { fill: none; stroke: var(--acc); stroke-width: 2.6; stroke-linecap: round; stroke-linejoin: round; }
    .k-vio svg * { fill: none; stroke: currentColor; stroke-width: 2.6; stroke-linecap: round; stroke-linejoin: round; }
    .k-glass { border-radius: 36px; overflow: hidden; background: var(--glass); backdrop-filter: blur(22px); -webkit-backdrop-filter: blur(22px); box-shadow: 0 30px 70px rgba(0,0,0,.35), 0 0 0 1px rgba(255,255,255,.06); padding: 30px 34px; }
    .k-glass::before, .k-gl::before, .k-orb.g::before { content: ""; position: absolute; inset: 0; border-radius: inherit; padding: 1.5px; pointer-events: none;
      background: linear-gradient(140deg, rgba(255,255,255,.62), rgba(255,255,255,.10) 32%, rgba(255,255,255,.04) 62%, var(--acc) 100%);
      -webkit-mask: linear-gradient(#000 0 0) content-box, linear-gradient(#000 0 0); -webkit-mask-composite: xor; mask-composite: exclude; }
    .gv { background: var(--acc-grad); -webkit-background-clip: text; background-clip: text; color: transparent; }
    .k-orb { border-radius: 50%; background: var(--acc-grad); box-shadow: 0 0 0 9px color-mix(in srgb, var(--acc) 20%, transparent), 0 0 40px var(--glow); }
    .k-orb.g { background: var(--glass); backdrop-filter: blur(18px); -webkit-backdrop-filter: blur(18px); box-shadow: 0 12px 30px rgba(0,0,0,.3); }
    .k-orb svg { position: absolute; left: 22%; top: 22%; width: 56%; height: 56%; overflow: visible; }
    .k-orb svg * { fill: none; stroke: var(--acc-ink); stroke-width: 3; stroke-linecap: round; stroke-linejoin: round; }
    .k-orb.g svg * { stroke: var(--acc); }
    .k-t { font-weight: 900; color: #fff; white-space: nowrap; }
    .k-s { font-weight: 500; color: var(--acc-hi); white-space: nowrap; }
    .k-big { left: 40px; right: 40px; text-align: center; font-weight: 900; font-size: 116px; line-height: 160px; white-space: nowrap; color: #fff; text-shadow: 0 4px 30px rgba(0,0,0,.35); }
    .k-big .gv { text-shadow: none; filter: drop-shadow(0 0 20px var(--glow)); }
    .k-dash { fill: none; stroke: var(--acc-hi); stroke-width: 7; stroke-linecap: round; stroke-dasharray: 1 20; filter: blur(1.6px) drop-shadow(0 0 7px var(--glow)); }
    .k-cutsolid { position: absolute; inset: 0; background: var(--acc-grad); }
    .k-cutsolid .k-big { color: var(--acc-ink); text-shadow: none; }
    #sample { position: absolute; bottom: 230px; left: 80px; color: white; font-weight: 750; font-size: 94px; text-shadow: 0 3px 12px #000; }
    #sample::after { content: ""; display: block; height: 15px; margin-top: 18px; background: var(--acc-grad); }
    body:not(.examples) #kit, body:not(.examples) .row2, .examples #sample, .hide-k #sample, .hide-k #bgMain { display: none; }
    #stMain { background: #242424; }
    </style></head><body>
    <div class="wrap">
      <div class="vp" id="vpMain">
        <div class="stage" id="stMain">
          <img class="bg" id="bgMain" alt="" hidden>
          <div id="sample">Lower third</div>
          <div id="kit">
          <svg class="lines" width="1080" height="1920" style="position:absolute;left:0;top:0;overflow:visible"><path class="k-dash" d="M 750 1230 C 780 1290 780 1330 720 1370"/></svg>
          <div class="k k-vio" style="left:60px;top:1080px"><svg width="40" height="40" viewBox="0 0 24 24"><path d="M5 12l4 4 10-10"/></svg>Key word 123</div>
          <div class="k k-glass" style="left:60px;top:700px;width:420px">
            <div class="k-t gv" style="font-size:74px;line-height:96px">24%</div>
            <div class="k-t" style="font-size:40px;line-height:58px">Text on glass</div>
            <div class="k-s" style="font-size:30px;line-height:46px">Light subtitle</div>
          </div>
          <div class="k k-orb" style="left:900px;top:720px;width:140px;height:140px"><svg viewBox="0 0 24 24"><path d="M12 3l2.6 5.6 6 .7-4.5 4.1 1.2 6L12 16.4 6.7 19.4l1.2-6L3.4 9.3l6-.7z"/></svg></div>
          <div class="k k-orb g" style="left:900px;top:930px;width:140px;height:140px"><svg viewBox="0 0 24 24"><path d="M4 12h16M12 4v16"/></svg></div>
          <div class="k k-gl" style="left:60px;top:1260px"><svg width="34" height="34" viewBox="0 0 24 24"><circle cx="12" cy="12" r="8"/><path d="M12 8v4l3 2"/></svg>Glass pill</div>
          <div class="k k-big" style="top:1460px">This <span class="gv">word</span> matters</div>
          </div>
        </div>
      </div>
      <div class="row2">
        <div class="vp" id="vpCine"><span class="cap">Cinematic scene</span>
          <div class="stage" id="stCine">
            <div class="au" style="left:-200px;top:150px;width:800px;height:800px;background:var(--c1)"></div>
            <div class="au" style="left:480px;top:650px;width:900px;height:900px;background:var(--c2)"></div>
            <div class="au" style="left:60px;top:1300px;width:700px;height:700px;background:var(--c3);opacity:.4"></div>
            <div class="w gl" style="top:290px;font-size:190px">Word</div>
            <div class="tl" style="left:210px;top:620px"><i></i></div><div class="tl" style="left:590px;top:620px"><i style="background:linear-gradient(135deg,var(--c2),var(--c3))"></i></div>
            <div class="w gr" style="top:960px;font-size:170px">Key</div>
            <svg width="1080" height="1920" style="position:absolute;left:0;top:0"><defs><linearGradient id="cg" x1="0" x2="1"><stop offset="0" stop-color="var(--c1)"/><stop offset=".5" stop-color="var(--c2)"/><stop offset="1" stop-color="var(--c3)"/></linearGradient></defs>
              <path d="M335 1380 H465 M615 1380 H745" stroke="url(#cg)" stroke-width="22" opacity=".8" style="filter:blur(12px)"/><path d="M335 1380 H465 M615 1380 H745" stroke="#fff" stroke-width="7"/></svg>
            <div class="nd" style="left:185px;top:1305px">1</div><div class="nd" style="left:465px;top:1305px;border-color:var(--c2);box-shadow:0 0 26px var(--c2)">2</div><div class="nd" style="left:745px;top:1305px;border-color:var(--c3);box-shadow:0 0 26px var(--c3)">3</div>
            <div class="bx">Box</div>
          </div>
        </div>
        <div class="vp" id="vpCut"><span class="cap">Full-screen cutaway</span>
          <div class="stage" id="stCut">
            <div class="k-cutsolid">
              <div class="k k-big" style="top:700px">Cutaway</div>
              <div class="k k-glass" style="left:50%;top:960px;transform:translateX(-50%);width:640px;text-align:center">
                <div class="k-t" style="font-size:52px;line-height:72px">Glass card</div>
                <div class="k-s" style="font-size:34px;line-height:50px">Subtitle</div>
              </div>
              <div class="k k-orb g" style="left:470px;top:1260px;width:140px;height:140px"><svg viewBox="0 0 24 24"><path d="M5 12l4 4 10-10"/></svg></div>
            </div>
          </div>
        </div>
      </div>
    </div>
    <script>
    function setVars(v) { for (const k in v) document.documentElement.style.setProperty(k, v[k]); }
    function setFrame(url) { const i = document.getElementById("bgMain"); i.src = url; i.hidden = false; }
    function examples(on) { document.body.classList.toggle("examples", on); }
    function hideKit(on) { document.getElementById("stMain").classList.toggle("hide-k", on); }
    function fit() {
      const W = document.documentElement.clientWidth, main = W, small = (W - 10) / 2;
      const size = (id, w) => { const vp = document.getElementById(id); vp.style.width = w + "px"; vp.style.height = w * 16 / 9 + "px"; vp.querySelector(".stage").style.transform = "scale(" + (w / 1080) + ")"; };
      size("vpMain", main); size("vpCine", small); size("vpCut", small);
    }
    new ResizeObserver(fit).observe(document.documentElement); fit();
    </script>
    </body></html>
    """#
}
