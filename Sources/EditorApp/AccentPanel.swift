import AppKit
import EditorCore
import EditorKit
import MediaEngine
import UniformTypeIdentifiers
import WebKit

/// The owner's accent color for motion graphics (the hyperframes skill's
/// color gate, native): any RGB color, a two-stop gradient or three free
/// colors, picked on the video's own frame with a live preview of the kit
/// on that frame. "Use in film" runs project.setAccent, like an agent's call,
/// and gives the color to the layers that use it; agents read it with accent.get.
@MainActor
final class AccentPanel: NSView, HoldsControls {
    weak var owner: MainWindowController?
    private var project: Project?
    /// The working pick: always three stops, the mode says how many are used.
    private var accent = Accent(mode: .solid, stops: ["#FF2D55", "#7A3CFF", "#2E6BF0"])
    /// The hand-picked light color, kept while the mix is on.
    private var handHi = "#FFFFFF"
    private var saved: Accent?
    /// Something was picked here. Until then the panel starts from the color the film wears.
    private var touched = false
    /// What the last press did, until something changes.
    private var said: String?
    private var saidOf: [MediaAsset] = []
    private lazy var use = button("Use in film", #selector(useInFilm))
    private lazy var clearButton = button("Clear", #selector(clear))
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
        let hint = NSTextField(wrappingLabelWithString: "The color your titles, counters and wipes share. Pick it from the video with the eyedropper, then use it in the film.")
        hint.textColor = Theme.quiet
        hint.font = Theme.small

        mode.onSelect = { [weak self] idx in
            guard let self, Accent.Mode.allCases.indices.contains(idx) else { return }
            self.accent.mode = Accent.Mode.allCases[idx]
            self.picked()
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
            self.picked()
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
            self.picked()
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
        hiTitle.font = Theme.section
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
        use.look = .main
        use.toolTip = "Gives this color to every layer that uses the accent, and to new ones"
        clearButton.toolTip = "Forget the accent. Layers keep their colors"
        let more = SoftButton(image: Theme.symbol("ellipsis", 13, .medium, "More") ?? NSImage(), target: self, action: #selector(showMore(_:)))
        more.look = .bare
        more.side = 26
        more.toolTip = "More"
        more.setAccessibilityLabel("More")
        let buttons = NSStackView(views: [use, clearButton, more])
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
        if let said { return said }
        let users = project?.accentLayers ?? [], changes = project?.recolored(accent) ?? []
        // The film wears this color, saved or not.
        if isWorn { return users.isEmpty ? Self.onlyNew : "Used by \(Self.count(users))." }
        if users.isEmpty { return "Not saved yet. No layer here uses an accent." }
        return changes.isEmpty ? "Not saved yet. No layer changes." : "Not in the film yet. \(Self.count(changes)) will change."
    }

    private var isWorn: Bool { same(saved, accent) || (saved == nil && accent.mode == .solid && project?.accentInFilm == accent.acc) }

    private static func count(_ layers: [MediaAsset]) -> String { layers.count == 1 ? "1 layer" : "\(layers.count) layers" }

    /// The layers the line counts, by name: before a press the ones it will
    /// change, after it the ones it did.
    private var named: [MediaAsset] { said != nil ? saidOf : (isWorn ? project?.accentLayers : project?.recolored(accent)) ?? [] }

    static let onlyNew = "Saved for new graphics. No layer here uses an accent."

    /// The person changed the pick.
    private func picked() {
        touched = true
        said = nil
    }

    func update(project p: Project?) {
        if p?.id != project?.id { (touched, said) = (false, nil) }
        if !same(p?.accent, accent) { said = nil }   // undone, or an agent's
        project = p
        if p?.accent == nil, !touched, let worn = p?.accentInFilm, accent.stops[0] != worn || accent.mode != .solid {
            accent.mode = .solid
            accent.stops[0] = worn
            saved = nil
            show()
        }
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
        showStatus()
    }

    private func showStatus() {
        status.stringValue = project == nil ? "" : statusText()
        let names = project == nil ? "" : named.map(\.name).joined(separator: "\n")
        status.toolTip = names.isEmpty ? nil : names
        status.setAccessibilityHelp(names.isEmpty ? nil : names)
        clearButton.isEnabled = saved != nil
        // Off once it is saved and every layer that uses it has it.
        use.isEnabled = project.map { !same(saved, accent) || !$0.recolored(accent).isEmpty } ?? false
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
        showStatus()
    }

    // MARK: actions

    /// Comes before every change of a control that can be dragged.
    private func changing(_ final: Bool) {
        picked()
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
        picked()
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

    @objc private func useInFilm() {
        guard let owner else { return }
        var args: [String: JSONValue] = ["mode": .string(accent.mode.rawValue), "stops": .array(accent.used.map { .string($0) }),
                                         "hiPercent": .number(accent.hiPercent), "hiColor": .string(accent.hiColor ?? "auto"), "recolor": .bool(true)]
        if accent.mode == .gradient { args["angle"] = .number(accent.angle) }
        let changed = project?.recolored(accent) ?? [], users = project?.accentLayers ?? [], film = project?.id
        owner.start { [self] in
            // The answer is about this film, not about one opened in the meantime.
            guard await owner.callTool("project.setAccent", .object(args)) != nil, film == project?.id else { return }
            (said, saidOf) = (!changed.isEmpty ? "Changed \(Self.count(changed))." : users.isEmpty ? Self.onlyNew : nil, changed)
            showStatus()
            NSAccessibility.post(element: status, notification: .valueChanged)
        }
    }

    @objc private func clear() {
        guard let owner else { return }
        said = nil
        owner.start { await owner.runTool("project.setAccent", .object(["mode": .string("none")])) }
    }

    @objc private func showMore(_ b: NSButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy CSS", action: #selector(copyCSS), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.maxY + 4), in: b)
    }

    @objc private func copyCSS() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(accent.css, forType: .string)
        (said, saidOf) = ("CSS copied.", [])
        showStatus()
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

/// A lower third over the picture, and with the examples a counter and one
/// highlighted word on the same frame: flat, as the film's own graphics are.
/// WebKit draws the same CSS as the render.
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
        let fill = a.mode == .solid ? a.acc : "linear-gradient(\(Int(a.mode == .gradient ? a.angle : 135))deg, \(a.used.joined(separator: ", ")))"
        let vars = ["--acc": a.acc, "--acc2": a.acc2, "--acc-hi": a.accHi, "--acc-ink": a.ink, "--fill": fill]
        let obj = vars.map { "\(Self.quoted($0.key)):\(Self.quoted($0.value))" }.joined(separator: ",")
        web.evaluateJavaScript("setVars({\(obj)})")
    }

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The preview page: flat graphics on the film's own frame, drawn on
    /// 1080 × 1920 stages and scaled to fit.
    static let page = #"""
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <style>
    :root { --acc: #FF0000; --acc2: #FF0000; --acc-hi: #FFB8B8; --acc-ink: #0A0A12; --fill: #FF0000; }
    * { box-sizing: border-box; }
    html, body { margin: 0; background: transparent; overflow: hidden; font-family: "Helvetica Neue", -apple-system, sans-serif; }
    .wrap { display: flex; flex-direction: column; align-items: center; gap: 10px; }
    .row2 { display: flex; gap: 10px; width: 100%; }
    .vp { position: relative; border-radius: 8px; overflow: hidden; background: #000; flex: 0 0 auto; }
    .stage { position: absolute; left: 0; top: 0; width: 1080px; height: 1920px; transform-origin: 0 0; overflow: hidden; background: #242424; color: #fff; }
    .stage img.bg { position: absolute; inset: 0; width: 1080px; height: 1920px; object-fit: cover; }
    .g { position: absolute; left: 80px; text-shadow: 0 3px 24px rgb(0 0 0 / .45); white-space: nowrap; }
    #lower { bottom: 230px; font-weight: 700; font-size: 94px; letter-spacing: -.02em; }
    #lower::after { content: ""; display: block; height: 15px; margin-top: 18px; background: var(--fill); }
    #counter { bottom: 200px; }
    #counter b { display: block; font-size: 340px; line-height: .9; letter-spacing: -.05em; font-weight: 700; }
    #counter i { display: block; width: 72%; height: 22px; margin: 36px 0 28px; background: var(--fill); }
    #counter span { font-size: 82px; font-weight: 500; color: var(--acc-hi); }
    #word { top: 1180px; font-size: 138px; line-height: 1.32; font-weight: 700; letter-spacing: -.03em; }
    #word em { font-style: normal; text-shadow: none; color: var(--acc-ink); background: var(--fill); padding: 0 .18em; margin-left: -.18em; }
    body:not(.examples) .row2, .hide-k #lower, .hide-k .bg { display: none; }
    </style></head><body>
    <div class="wrap">
      <div class="vp" id="vpMain"><div class="stage" id="stMain"><img class="bg" alt="" hidden><div class="g" id="lower">Lower third</div></div></div>
      <div class="row2">
        <div class="vp" id="vpCounter"><div class="stage"><img class="bg" alt="" hidden><div class="g" id="counter"><b>1840</b><i></i><span>meters up</span></div></div></div>
        <div class="vp" id="vpWord"><div class="stage"><img class="bg" alt="" hidden><div class="g" id="word">One word<br>that <em>counts</em></div></div></div>
      </div>
    </div>
    <script>
    function setVars(v) { for (const k in v) document.documentElement.style.setProperty(k, v[k]); }
    function setFrame(url) { for (const i of document.querySelectorAll(".bg")) { i.src = url; i.hidden = false; } }
    function examples(on) { document.body.classList.toggle("examples", on); }
    function hideKit(on) { document.getElementById("stMain").classList.toggle("hide-k", on); }
    function fit() {
      const W = document.documentElement.clientWidth, small = (W - 10) / 2;
      const size = (id, w) => { const vp = document.getElementById(id); vp.style.width = w + "px"; vp.style.height = w * 16 / 9 + "px"; vp.querySelector(".stage").style.transform = "scale(" + (w / 1080) + ")"; };
      size("vpMain", W); size("vpCounter", small); size("vpWord", small);
    }
    new ResizeObserver(fit).observe(document.documentElement); fit();
    </script>
    </body></html>
    """#
}
