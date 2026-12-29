import AppKit
import EditorCore
import EditorKit
import Foundation
import WebKit

/// Draws the page of an html layer frame by frame, in the web view that is
/// part of macOS.
///
/// The page never sees real time. Its clock (Date, performance.now, timers,
/// requestAnimationFrame, CSS and web animations, GSAP) stands still and is
/// moved to each frame in turn from frame 0, so a frame is the same picture
/// whenever, and in whatever piece, it is drawn. The page is cut off from the
/// network and from every file but the layer's own.
@MainActor
final class WebLayer {
    struct Page: Sendable {
        var files: [String: String]
        var entry: String
        var store: ProjectFiles
        var params: [LayerParam]
        var width: Int
        var height: Int
        var fps: Int
        var duration: Double
    }

    private let page: Page
    private let view: WKWebView
    private let window: NSWindow
    /// Points on the screen per pixel of the page.
    private let scale: CGFloat
    private let files: FileServer
    private let loading = Loading()
    private var at = -1
    /// It never answered: nothing more is asked of it.
    private var stuck = false
    /// Seconds a page may take to load, and to begin.
    static var patience = 30.0

    init(_ page: Page) async throws {
        self.page = page
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        files = FileServer(page)
        config.setURLSchemeHandler(files, forURLScheme: "layer")
        config.userContentController.addUserScript(WKUserScript(source: try Self.script(page), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.add(try await Self.onlyLocal())
        // One pixel of the page is one pixel of the picture, on every screen.
        // The call is not in the SDK; without it the page is zoomed out to the
        // same size, which gets type sized in vw wrong (measured: half size).
        view = WKWebView(frame: .zero, configuration: config)
        let own = Selector(("_setOverrideDeviceScaleFactor:")), known = view.responds(to: own)
        scale = known ? 1 : NSScreen.main?.backingScaleFactor ?? 1
        if known { unsafeBitCast(view.method(for: own), to: (@convention(c) (AnyObject, Selector, CGFloat) -> Void).self)(view, own, 1) }
        view.pageZoom = 1 / scale
        let frame = NSRect(x: 0, y: 0, width: Double(page.width) / scale, height: Double(page.height) / scale)
        view.frame = frame
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = loading
        // Never shown: a window gives the view a screen's scale and colours.
        window = NSWindow(contentRect: frame.offsetBy(dx: -30_000, dy: -30_000), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.colorSpace = .sRGB
        window.contentView = view
        let entry = page.entry.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? page.entry
        do {
            try await loading.wait(seconds: Self.patience, "the page did not finish loading in \(Int(Self.patience)) s") { _ in
                view.load(URLRequest(url: URL(string: "layer://files/\(entry)")!))
            }
        } catch {
            stuck = true
            await close()
            throw error
        }
    }

    func close() async {
        view.stopLoading()
        // Its own task: closing goes on when the render was cancelled.
        await Task { await self.stop() }.value
        view.navigationDelegate = nil
        window.contentView = nil
        window.close()
    }

    /// Ends the page's process and waits until WebKit has noticed. On macOS 26
    /// a drawing still on its way from the page to a view that is being taken
    /// apart crashes the program (in didCommitLayerTree; WebKit checks for it
    /// since). A page that does not answer is mostly only busy with a frame
    /// and gets a second to finish it.
    private func stop() async {
        func wait(_ seconds: Double, for done: () -> Bool) async {
            let end = ContinuousClock.now + .seconds(seconds)
            while !done(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        }
        if stuck { await wait(1) { !loading.late || loading.gone } }
        let kill = Selector(("_killWebContentProcessAndResetState"))
        guard !loading.gone, view.responds(to: kill) else { return }
        view.perform(kill)
        await wait(5) { loading.gone }
    }

    /// Moves the page on to a frame, through every frame before it.
    func seek(_ frame: Int) async throws {
        precondition(frame >= at, "a page only goes forward")
        guard frame > at else { return }
        // Every frame before it is drawn too; a page that waits for a timer never ends.
        let limit = Self.patience + 2 * Double(frame - at), from = at + 1
        do {
            try await loading.wait(seconds: limit, "the page did not finish frame \(frame) in \(Int(limit)) s. Timers and animation frames run between frames, so code that waits for one in layer.ready or in render() never goes on") { end in
                view.callAsyncJavaScript("await window.__bombilla.go(from, to)", arguments: ["from": from, "to": frame], in: nil, in: .page) { r in
                    end(r.map { _ in }.mapError { EditorError(.io, "the page failed at frame \(frame): \(Self.message($0))") })
                }
            }
        } catch {
            stuck = loading.late
            throw error
        }
        at = frame
        if let lost = loading.ended { throw EditorError(.io, lost) }
    }

    /// The page as it is now, with its transparency.
    func picture() async throws -> CGImage {
        let c = WKSnapshotConfiguration()
        c.afterScreenUpdates = true
        c.snapshotWidth = NSNumber(value: Double(page.width) / scale)
        let image: NSImage
        do { image = try await view.takeSnapshot(configuration: c) } catch {
            throw EditorError(.io, loading.ended ?? "the page could not be drawn: \(error.localizedDescription)")
        }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw EditorError(.io, "the page could not be drawn") }
        return cg
    }

    /// What the page wrote to its console and the errors it did not catch.
    func log() async -> [String] {
        stuck ? [] : (try? await view.evaluateJavaScript("window.__bombilla.log")) as? [String] ?? []
    }

    private static func message(_ e: Error) -> String {
        ((e as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String) ?? e.localizedDescription
    }

    private static var rules: WKContentRuleList?
    /// Everything but the layer's own files is blocked, whatever asks for it.
    private static func onlyLocal() async throws -> WKContentRuleList {
        if let rules { return rules }
        let local = ["layer", "data", "blob", "about"].map { #",{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"ignore-previous-rules"}}"# }
        let json = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"# + local.joined() + "]"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-web-rules-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let r = try await WKContentRuleListStore(url: dir).compileContentRuleList(forIdentifier: "local", encodedContentRuleList: json) else {
            throw EditorError(.io, "cannot cut the page off from the network, so it is not run")
        }
        rules = r
        return r
    }

    private static func script(_ p: Page) throws -> String {
        var values: [String: JSONValue] = [:]
        for prm in p.params {
            values[prm.name] = switch prm.value { case .text(let s): .string(s); case .number(let n): .number(n); case .flag(let b): .bool(b) }
        }
        let info = JSONValue.object(["params": .object(values), "width": .number(Double(p.width)), "height": .number(Double(p.height)),
                                     "fps": .number(Double(p.fps)), "duration": .number(p.duration)])
        let json = String(decoding: try info.data(), as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return "(\(clock))(\(json));"
    }

    /// Runs before anything in the page.
    private static let clock = #"""
    (info) => {
      const RealDate = Date, epoch = RealDate.UTC(2026, 0, 1);
      let now = 0, id = 1, seed = 1;
      const frames = new Map(), timers = new Map(), started = new Map(), log = [];
      const note = (kind, args) => { if (log.length < 100) log.push(kind + args.map(a => a && a.stack ? a.message + ' ' + a.stack : String(a)).join(' ')) };
      for (const k of ['log', 'warn', 'error']) { const real = console[k].bind(console); console[k] = (...a) => { note(k === 'log' ? '' : k + ': ', a); real(...a) } }
      addEventListener('error', e => note('error: ', [e.message ? e.message + ' (' + (e.filename || '').replace('layer://files/', '') + ':' + e.lineno + ')' : 'could not load ' + ((e.target && (e.target.src || e.target.href)) || 'a file')]), true);
      addEventListener('unhandledrejection', e => note('error: ', [e.reason]));

      window.Date = new Proxy(RealDate, {
        construct: (T, a, N) => Reflect.construct(T, a.length ? a : [epoch + now], N),
        apply: () => new RealDate(epoch + now).toString(),
        get: (T, k) => k === 'now' ? () => epoch + now : Reflect.get(T, k),
      });
      Object.defineProperty(performance, 'now', { value: () => now, configurable: true });
      window.requestAnimationFrame = f => { frames.set(++id, f); return id };
      window.cancelAnimationFrame = i => { frames.delete(i) };
      const later = every => (f, ms = 0, ...a) => { ms = Math.max(1, +ms || 0); timers.set(++id, { at: now + ms, every: every ? ms : 0, f, a }); return id };
      window.setTimeout = later(false); window.setInterval = later(true);
      window.clearTimeout = window.clearInterval = i => { timers.delete(i) };
      Math.random = () => { seed = seed + 0x6D2B79F5 | 0; let t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296 };
      // Calls between browsers go around the rules that block the network.
      for (const k of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'WebTransport']) try { delete window[k]; window[k] = undefined } catch {}
      if (window.crypto) crypto.getRandomValues = a => { const b = new Uint8Array(a.buffer, a.byteOffset, a.byteLength); for (let i = 0; i < b.length; i++) b[i] = Math.random() * 256; return a };

      const layer = window.layer = Object.assign(info, { time: 0, frame: 0, ready: null });
      const css = () => { for (const [k, v] of Object.entries(layer.params)) document.documentElement.style.setProperty('--' + k, typeof v === 'boolean' ? (v ? '1' : '0') : String(v)) };
      const fill = () => { for (const e of document.querySelectorAll('[data-param]')) {
        const v = layer.params[e.dataset.param]; if (v === undefined) continue;
        if ('src' in e) { if (v) e.src = '/' + String(v).split('/').map(encodeURIComponent).join('/') } else e.textContent = v } };
      if (document.documentElement) css();
      document.addEventListener('DOMContentLoaded', () => { css(); fill() });

      const pictures = () => Promise.all([...document.images].filter(i => !i.complete).map(i => i.decode().catch(() => {})));
      const animations = () => { for (const a of document.getAnimations()) { if (!started.has(a)) { started.set(a, now); a.pause() } }
        for (const [a, t0] of started) { try { a.currentTime = now - t0 } catch { started.delete(a) } } };
      const run = (f, a) => { try { f(...a) } catch (e) { note('error: ', [e]) } };
      const step = async n => {
        const t = n * 1000 / layer.fps;
        for (let k = 0; k < 10000; k++) {
          let next = null;
          for (const [i, x] of timers) if (x.at <= t && (!next || x.at < next[1].at)) next = [i, x];
          if (!next) break;
          const [i, x] = next; now = Math.max(now, x.at);
          if (x.every) x.at += x.every; else timers.delete(i);
          typeof x.f === 'function' ? run(x.f, x.a) : run(() => (0, eval)(x.f), []);
          await null;
        }
        now = t; layer.time = t / 1000; layer.frame = n;
        const due = [...frames.values()]; frames.clear();
        for (const f of due) run(f, [now]);
        animations();
        for (const tl of Object.values(window.__timelines || {})) if (tl && tl.seek) { tl.pause && tl.pause(); tl.seek(layer.time, false) }
        if (typeof window.render === 'function') await window.render(layer.time, layer);
      };
      let ready = null;
      const begin = async () => {
        if (document.readyState !== 'complete') await new Promise(r => addEventListener('load', r, { once: true }));
        await document.fonts.ready; await pictures();
        if (typeof layer.ready === 'function') await layer.ready(); else await layer.ready;
      };
      Object.defineProperty(window, '__bombilla', { value: {
        log, go: async (from, to) => {
          await (ready = ready || begin());
          for (let n = from; n <= to; n++) await step(n);
          document.body && document.body.offsetWidth;
          await document.fonts.ready; await pictures();
        } } });
    }
    """#
}

/// Hands the page its layer's files, and nothing else.
private final class FileServer: NSObject, WKURLSchemeHandler {
    let page: WebLayer.Page
    init(_ p: WebLayer.Page) { page = p }

    private static let types = ["html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
                                "mjs": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8", "json": "application/json; charset=utf-8",
                                "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp",
                                "gif": "image/gif", "heic": "image/heic", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
                                "wasm": "application/wasm", "txt": "text/plain; charset=utf-8", "csv": "text/csv; charset=utf-8"]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!
        let path = String((url.path(percentEncoded: false)).drop { $0 == "/" })
        guard url.host() == "files", let stored = page.files[path], let data = try? page.store.read(stored) else {
            task.didReceive(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "text/plain"])!)
            task.didFinish()
            return
        }
        let type = Self.types[(path as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": type, "Content-Length": "\(data.count)", "Access-Control-Allow-Origin": "*",
            "Content-Security-Policy": "default-src layer: data: blob: 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval'; form-action 'none'",
        ])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Waits for the page, and keeps it from going anywhere else.
@MainActor
private final class Loading: NSObject, WKNavigationDelegate {
    /// The answer to one question to the page, given once: by the page, by
    /// the time limit, by a cancelled job or by the page's end.
    @MainActor
    private final class Answer {
        private var waiting: CheckedContinuation<Void, Error>?
        private var result: Result<Void, Error>?

        func give(_ r: Result<Void, Error>) {
            guard result == nil else { return }
            result = r
            waiting?.resume(with: r)
            waiting = nil
        }

        func wait(_ c: CheckedContinuation<Void, Error>) { if let result { c.resume(with: result) } else { waiting = c } }
    }

    private var answer: Answer?
    /// Why the page cannot go on, once it cannot.
    private(set) var ended: String?
    /// The page's process is no longer there.
    private(set) var gone = false
    /// The last question had no answer from the page.
    private(set) var late = false

    /// Asks the page something and waits for the answer, at most `seconds`.
    /// Loading is a question too: its answer comes from the navigation.
    func wait(seconds: Double, _ message: String, ask: (@escaping @MainActor (Result<Void, Error>) -> Void) -> Void) async throws {
        if let ended { throw EditorError(.io, ended) }
        let a = Answer()
        answer = a
        let limit = Task {
            try await Task.sleep(for: .seconds(seconds))
            a.give(.failure(EditorError(.io, message)))
        }
        defer { limit.cancel(); answer = nil }
        late = true
        ask { self.late = false; a.give($0) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { a.wait($0) }
        } onCancel: {
            Task { @MainActor in a.give(.failure(CancellationError())) }
        }
    }

    private func end(_ why: String) {
        ended = ended ?? why
        answer?.give(.failure(EditorError(.io, ended!)))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { answer?.give(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { end("the page did not load: \(error.localizedDescription)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { end("the page did not load: \(error.localizedDescription)") }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        gone = true
        end("the page used too much memory or crashed")
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        ["layer", "about", "data", "blob"].contains(action.request.url?.scheme ?? "") ? .allow : .cancel
    }
}
