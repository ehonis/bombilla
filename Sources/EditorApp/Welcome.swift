import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The same way into a project from every place.
@MainActor
final class Welcome: NSView {
    weak var owner: MainWindowController?
    override var isHidden: Bool {
        didSet {
            if isHidden && !oldValue {
                finding?.cancel()
                loading?.cancel()
                receiving = false
            }
        }
    }
    private let title = NSTextField(labelWithString: "Start a film")
    private let recent = NSTextField(labelWithString: "Recent films")
    let new = SoftButton(), plan = SoftButton(), footage = SoftButton(), open = SoftButton()
    private let drop = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var covers: [WelcomeFilm] = []
    private var card: Footage.Card?
    private var finding: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.ground.cgColor
        title.font = Theme.page
        recent.font = Theme.page
        title.textColor = Theme.text
        recent.textColor = Theme.text
        drop.font = Theme.font(14, .medium)
        drop.alignment = .center
        drop.textColor = Theme.quiet
        icon.image = Theme.symbol("rectangle.stack.badge.plus", 42, .regular)
        icon.contentTintColor = Theme.quiet
        for v in [icon, title, recent, drop] as [NSView] { addSubview(v) }
        for (b, name, symbol, action) in [
            (new, "New film…", "film", #selector(start)),
            (plan, "Start with a plan…", "checklist", #selector(planFilm)),
            (footage, "Bring in footage…", "folder", #selector(bring)),
            (open, "Open project…", "folder", #selector(choose)),
        ] {
            b.allowsTab = true
            b.title = name
            b.image = Theme.symbol(symbol, 15)
            b.imagePosition = .imageLeading
            b.look = b === new ? .main : .plain
            b.target = self
            b.action = action
            addSubview(b)
        }
        open.look = .bare
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ paths: [String]) {
        findCard()
        loading?.cancel()
        covers.forEach { $0.removeFromSuperview() }
        covers = paths.prefix(8).map { path in
            let film = WelcomeFilm(path)
            film.target = self
            film.action = #selector(pick(_:))
            addSubview(film)
            return film
        }
        loading = Task { [covers] in
            for cover in covers {
                if Task.isCancelled { return }
                await cover.load()
            }
        }
        recent.isHidden = covers.isEmpty
        icon.isHidden = !covers.isEmpty
        drop.stringValue = "Drop footage anywhere to start a film"
        needsLayout = true
        needsDisplay = true
    }

    /// The covers come and go outside AppKit's key loop. Treat the
    /// starts and covers as one group, leaving the other stops to AppKit.
    func take(_ key: String) -> Bool {
        guard !isHidden, key == "tab" || key == "shift+tab", let window,
              let focus = window.firstResponder as? NSView, !(focus is NSText) else { return false }
        // A place can have changed in this very event loop.
        window.recalculateKeyViewLoop()
        let back = key == "shift+tab"
        let buttons: [NSButton] = covers + [new, plan, footage, open]
        var from = focus
        if let index = buttons.firstIndex(where: { $0 === focus }) {
            let next = index + (back ? -1 : 1)
            if buttons.indices.contains(next) { return window.makeFirstResponder(buttons[next]) }
            from = back ? new : open
        }

        // Controls in a hidden place may still say they can take keys.
        func step(_ view: NSView) -> NSView? { back ? view.previousValidKeyView : view.nextValidKeyView }
        var neighbor = step(from)
        var seen = Set<NSView>()
        while let view = neighbor, view.isHiddenOrHasHiddenAncestor || view is WelcomeFilm {
            guard seen.insert(view).inserted else { return false }
            neighbor = step(view)
        }
        guard let neighbor else { return false }
        if neighbor.isDescendant(of: self) { return window.makeFirstResponder(back ? open : buttons.first) }
        if neighbor === step(focus) {
            if !back { return false }
            window.selectPreviousKeyView(nil)
            return true
        }
        return window.makeFirstResponder(neighbor)
    }

    func findCard() {
        finding?.cancel()
        finding = Task { [weak self] in
            let found = try? await MediaReads.files.run { Footage.cards().first(where: \.camera) }
            guard let self, !Task.isCancelled else { return }
            card = found
            let label = found.map { "Import from " + $0.name + "…" } ?? "Bring in footage…"
            footage.title = label
            footage.toolTip = label
            footage.image = Theme.symbol(found == nil ? "folder" : "sdcard", 15)
        }
    }

    /// What is dragged is a film, not footage for a new one.
    var opens = false
    var receiving = false {
        didSet {
            drop.stringValue = receiving ? (opens ? "Release to open the film" : "Release to start a film") : "Drop footage anywhere to start a film"
            drop.textColor = receiving ? Theme.you : Theme.quiet
            needsDisplay = true
        }
    }

    private var well = NSRect.zero
    override func layout() {
        super.layout()
        let width = min(bounds.width - 80, covers.count == 1 ? 604 : covers.isEmpty ? 740 : 1080)
        let x = bounds.midX - width / 2, gap: CGFloat = width < 900 ? 36 : 64
        let buttonWidth = min(292, max(248, width * 0.33)), right = x + width - buttonWidth
        let span = right - x - gap
        let rows: CGFloat = covers.count > 4 ? 2 : 1
        let columns = max(1, min(4, covers.count))
        let w = floor((span + 16) / CGFloat(columns)) - 16
        let single = covers.count == 1 ? covers.first : nil
        let height = single.map { min(394, (w - 4) / max(0.01, $0.aspect) + 54) } ?? 258
        let h = min(height, floor((bounds.height - 164) / rows) - 12)
        let top = (bounds.midY - (rows * (h + 12) + 110) / 2).rounded()
        let y = covers.isEmpty ? bounds.midY - 145 : top
        title.frame = NSRect(x: right, y: y, width: buttonWidth, height: 34)
        for (i, b) in [new, plan, footage, open].enumerated() {
            b.frame = NSRect(x: right, y: y + 58 + CGFloat(i) * 56, width: buttonWidth, height: 44)
        }
        recent.frame = NSRect(x: x, y: top, width: span, height: 34)
        for (i, film) in covers.enumerated() {
            let width = single == nil ? w : min(w, ceil((h - 54) * film.aspect) + 4)
            film.frame = NSRect(x: x + CGFloat(i % columns) * (w + 16), y: top + 48 + CGFloat(i / columns) * (h + 12), width: width, height: h)
        }
        well = covers.isEmpty ? NSRect(x: x, y: y - 8, width: span, height: 292) :
            NSRect(x: x, y: top + 56 + rows * (h + 12), width: span, height: 54)
        icon.frame = NSRect(x: x, y: well.midY - 50, width: span, height: 60)
        drop.frame = NSRect(x: x, y: well.midY + (covers.isEmpty ? 24 : -10), width: span, height: 22)
    }

    override func draw(_ dirty: NSRect) {
        let path = NSBezierPath(roundedRect: well, xRadius: Theme.cardRadius, yRadius: Theme.cardRadius)
        Theme.pane.setFill()
        path.fill()
        (receiving ? Theme.you : Theme.controlHover).setStroke()
        path.setLineDash([5, 5], count: 2, phase: 0)
        path.stroke()
    }

    override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
    @objc private func start() { (NSApp.delegate as? AppDelegate)?.startFilm(in: .edit) }
    @objc private func planFilm() { (NSApp.delegate as? AppDelegate)?.startFilm(in: .plan) }
    @objc private func bring() { (NSApp.delegate as? AppDelegate)?.startFilm(in: .footage, card: card) }
    @objc private func choose() { (NSApp.delegate as? AppDelegate)?.openProject(nil) }
    @objc private func pick(_ film: WelcomeFilm) {
        Task { await owner?.runTool("project.open", .object(["path": .string(film.path)])) }
    }
}
