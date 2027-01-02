import AppKit
import CoreGraphics
import EditorCore
import EditorKit
import ImageIO
import MediaEngine
import UniformTypeIdentifiers
import WebKit

/// The Accent tab: the hyperframes skill's own color picker page when the
/// setting `hyperframes.pickerPage` names it, else the built-in panel.
@MainActor
final class AccentTab: NSView {
    let native: AccentPanel
    let skill = SkillPickerView()

    init(native: AccentPanel) {
        self.native = native
        super.init(frame: .zero)
        for v in [native as NSView, skill] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
                v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Whether the skill's page is shown (the setting names a page).
    var usesSkill: Bool { skill.pageSetting != nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        refresh()
    }

    /// Shows the page or the panel, as the setting says now.
    func refresh() {
        let page = usesSkill
        native.isHidden = page
        skill.isHidden = !page
        if page { skill.shown() }
    }

    func update(project p: Project?) {
        native.update(project: p)
        skill.update(project: p)
    }
}

/// The hyperframes skill's color picker page (colour_picker.html), read
/// from the skill every time it loads, so a redesign of the picker shows
/// here without a change to the editor. The editor gives the page what the
/// skill's own script gives it: frames of the timeline (the editor's own
/// render, in sRGB), the saved pick and the picks saved this session. The
/// page's save runs project.setAccent, like an agent's call.
@MainActor
final class SkillPickerView: NSView, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    weak var owner: MainWindowController?
    private(set) var web: WKWebView!
    private let note = NSTextField(wrappingLabelWithString: "")
    private let scheme = PickerScheme()
    private var project: Project?
    /// What the page on screen was made from: the file's date and the accent.
    private var loaded: (path: String, modified: Date?, project: EntityID?, accent: Accent?)?
    private var loading: Task<Void, Never>?
    /// Picks saved this session, newest first, for the page's history list.
    private var history: [JSONValue] = []
    /// The page finished loading.
    private(set) var ready = false
    /// After a save: whether the CSS the page wrote is the editor's own for
    /// that accent. A difference means the picker's math changed and
    /// Accent must follow it.
    private(set) var lastCheck: (same: Bool, page: String, editor: String)?

    init() {
        super.init(frame: .zero)
        let config = WKWebViewConfiguration()
        // Nothing the page keeps between loads: the project's accent is the truth.
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(scheme, forURLScheme: PickerScheme.name)
        let ucc = config.userContentController
        ucc.addScriptMessageHandler(self, contentWorld: .page, name: "bombillaSave")
        ucc.addUserScript(WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")

        let reload = SoftButton(title: "Reload", target: self, action: #selector(reloadPressed))
        reload.controlSize = .small
        reload.toolTip = "Read the picker page again and take new frames"
        note.font = .systemFont(ofSize: 11)
        note.textColor = Theme.quiet
        let bar = NSStackView(views: [note, reload])
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [bar, web as NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor), bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            web.topAnchor.constraint(equalTo: bar.bottomAnchor), web.leadingAnchor.constraint(equalTo: leadingAnchor),
            web.trailingAnchor.constraint(equalTo: trailingAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The page the setting names, with ~ expanded; nil when it is empty.
    var pageSetting: String? {
        guard let s = owner?.runtime.editor.settings.current.hyperframes.pickerPage.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return (s as NSString).expandingTildeInPath
    }

    func update(project p: Project?) {
        let accentChanged = p?.accent != project?.accent || p?.id != project?.id
        project = p
        if accentChanged, window != nil, !isHidden { shown() }
    }

    /// The tab is on screen: loads the page again if the file, the project
    /// or its accent changed since it was made.
    func shown() {
        guard let path = pageSetting else { return }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        if let l = loaded, l.path == path, l.modified == modified, l.project == project?.id, l.accent == project?.accent { return }
        load(path: path, modified: modified)
    }

    /// The player has a new picture: a page still waiting for frames loads now.
    func pictureChanged() {
        if loaded == nil, window != nil, !isHiddenOrHasHiddenAncestor { shown() }
    }

    @objc private func reloadPressed() {
        guard let path = pageSetting else { return }
        load(path: path, modified: (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)
    }

    var noteText: String { note.stringValue }

    /// Runs a script in the page; its result as text (for the self-test).
    func run(_ js: String) async -> String {
        await withCheckedContinuation { (k: CheckedContinuation<String, Never>) in
            web.evaluateJavaScript(js) { r, e in k.resume(returning: e.map { "\($0)" } ?? "\(r ?? "nil")") }
        }
    }

    /// Reads the page again and takes new frames, now.
    func reloadNow() { reloadPressed() }

    private func load(path: String, modified: Date?) {
        ready = false
        loaded = (path, modified, project?.id, project?.accent)
        loading?.cancel()
        loading = Task { [weak self] in
            guard let self else { return }
            guard let template = try? String(contentsOfFile: path, encoding: .utf8) else {
                self.note.stringValue = "No picker page at \(path). Set hyperframes.pickerPage to the skill's colour_picker.html, or empty for the built-in panel."
                self.web.loadHTMLString("", baseURL: nil)
                return
            }
            guard template.contains(Self.slot) else {
                self.note.stringValue = "\((path as NSString).lastPathComponent) has no \(Self.slot) for its settings; the picker changed in a way the editor does not know yet."
                return
            }
            let frames = await self.frames()
            guard !Task.isCancelled else { return }
            // The page is for picking on the video's own frames (and shows
            // nothing without them): it waits for a picture on the timeline.
            guard !frames.isEmpty else {
                self.loaded = nil
                self.note.stringValue = self.project == nil ? "Open a project to pick its accent." : "Put footage on the timeline: the picker works on its frames."
                self.web.loadHTMLString("", baseURL: nil)
                return
            }
            var files: [String: (Data, String)] = [:]
            for (i, f) in frames.enumerated() { files["/frames/\(i).jpg"] = (f.jpeg, "image/jpeg") }
            let config: JSONValue = .object([
                "post": .string(self.project?.name ?? ""), "src": .string(""),
                "frames": .array(frames.enumerated().map { i, f in .object(["url": .string("frames/\(i).jpg"), "t": .number(f.t)]) }),
                "wall": .array([]), "fonts": .object([:]),
                "saved": self.project?.accent.map { HyperFramesTools.skillPick($0, savedAt: Date()) } ?? .null,
                "history": .array(self.history), "can_save": .bool(self.project != nil),
            ])
            let json = (try? String(data: JSONEncoder().encode(config), encoding: .utf8)) ?? "null"
            files["/picker.html"] = (Data(template.replacingOccurrences(of: Self.slot, with: json).utf8), "text/html; charset=utf-8")
            self.scheme.files = files
            let when = modified.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short) } ?? "?"
            self.note.stringValue = "HyperFrames picker, \((path as NSString).lastPathComponent) of \(when), read from the skill. Save sets the project's accent and gives it to the layers that use it."
            self.web.load(URLRequest(url: URL(string: "\(PickerScheme.name)://picker/picker.html")!))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true }

    /// Up to six frames: the one under the playhead first, then spread over
    /// the timeline as the skill's script spreads them; sRGB JPEG, at most
    /// 1920 wide.
    private func frames() async -> [(t: Double, jpeg: Data)] {
        guard let owner, let built = owner.runtime.player.built, built.duration.ticks > 0 else { return [] }
        let d = built.duration.seconds
        var times = [owner.runtime.player.currentTime.seconds]
        times += (0..<5).map { d * (0.08 + 0.84 * Double($0) / 4) }
        var out: [(Double, Data)] = []
        for t in times where t < d {
            guard !Task.isCancelled else { break }
            if let image = try? await FrameCapture.timelineFrame(built, at: Time(seconds: t).snapped(to: built.frameRate), maxWidth: 1920),
               let jpeg = Self.srgbJPEG(image) { out.append((t, jpeg)) }
        }
        return out
    }

    static func srgbJPEG(_ image: CGImage) -> Data? {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let converted = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, converted, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// The page's save («/save» in the skill's script), as a project.setAccent call.
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let owner, let data = try? JSONSerialization.data(withJSONObject: message.body),
              case .object(let body)? = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return (["ok": false], nil)
        }
        do {
            let a = try HyperFramesTools.accent(fromSkillPick: body)
            var args: [String: JSONValue] = ["mode": .string(a.mode.rawValue), "stops": .array(a.used.map { .string($0) }),
                                             "angle": .number(a.angle), "recolor": .bool(true)]
            if let h = a.hiColor { args["hiColor"] = .string(h) } else { args["hiColor"] = .string("auto"); args["hiPercent"] = .number(a.hiPercent) }
            guard await owner.callTool("project.setAccent", .object(args)) != nil else { return (["ok": false], nil) }
            // The page now shows this accent: no reload for it.
            loaded?.accent = a
            let page = body["css"]?.stringValue ?? ""
            lastCheck = (page == a.css, page, a.css)
            if page != a.css {
                note.stringValue = "Saved. The picker's CSS differs from the editor's for this accent, so the picker's math changed: the editor's Accent must follow it."
            }
            var row = body
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            row["saved_at"] = .string(f.string(from: Date()))
            history.insert(.object(row), at: 0)
            history = Array(history.prefix(12))
            return (["ok": true], nil)
        } catch {
            owner.sayFailure("project.setAccent", error)
            return (["ok": false, "error": "\(error)"], nil)
        }
    }

    static let slot = "/*__CONFIG__*/null"

    /// Before the page's own script: the page keeps nothing of its own (the
    /// project's accent wins), and its save goes to the editor.
    static let bridge = """
    try { localStorage.clear(); } catch (e) {}
    (function () {
      const plain = window.fetch.bind(window);
      window.fetch = function (url, opts) {
        const u = String(url);
        if (u === "/save" || u.endsWith("/save")) {
          return window.webkit.messageHandlers.bombillaSave.postMessage(JSON.parse((opts && opts.body) || "{}"))
            .then(r => new Response(JSON.stringify(r), { status: r && r.ok ? 200 : 400, headers: { "Content-Type": "application/json" } }));
        }
        return plain(url, opts);
      };
    })();
    """
}

/// Serves the page and its frames from memory under bombilla-picker://picker/.
@MainActor
final class PickerScheme: NSObject, WKURLSchemeHandler {
    static let name = "bombilla-picker"
    var files: [String: (Data, String)] = [:]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let (data, mime) = files[url.path] else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                headerFields: ["Content-Type": mime, "Content-Length": "\(data.count)", "Cache-Control": "no-store"])!
        task.didReceive(r)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
