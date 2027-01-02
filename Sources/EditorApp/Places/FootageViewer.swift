import AppKit
import AVFoundation
import EditorCore
import EditorKit
import MediaEngine

/// One file, large and with its sound, where the grid was. The sources and the footer stay, so a
/// take is watched, marked and added without leaving Footage. It has a player of its own: the
/// film and its playhead are not touched.
@MainActor
final class FootageViewer: NSView, KeepsKeysAfterClick {
    weak var card: CardView?
    private(set) var item: FootageItem?
    /// What the arrows go through: the selected files, or all when one is selected.
    private var group: [FootageItem] = []
    let screen = FootageScreen(), bar = FootageTimeBar()
    let play = SoftButton(title: "", target: nil, action: nil)
    private let shut = SoftButton(title: "", target: nil, action: nil)
    private let name = NSTextField(labelWithString: ""), time = NSTextField(labelWithString: "")
    let check = Toggle(checkboxWithTitle: "Import", target: nil, action: nil)
    private(set) var player: AVPlayer?
    private var ticks: Any?, length = 0.0
    private var loading: Task<Void, Never>?
    /// The file that is open, which may be the original where the grid reads the preview.
    private(set) var reading: String?
    /// Where a seek on its way ends. Steps add up from there.
    private var wanted: Double?
    /// Where the file is isn't known yet, as when another one came in the place of the one that was
    /// open. Whether it plays once it is found.
    private var coming: Bool?
    private var slow: Task<Void, Never>?
    /// Nothing was seen of this file yet, so nothing of it goes into the cut.
    var isLooking: Bool { coming != nil }
    /// It takes long enough to say so. A quick look changes nothing on the screen.
    private(set) var saysLooking = false
    /// There is something to play and to step through.
    var canPlay: Bool { player != nil }
    var isOpen: Bool { item != nil }
    var isPlaying: Bool { (player?.rate ?? 0) != 0 }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isOpen }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for v in [screen, play, bar, shut, name, time, check] as [NSView] { addSubview(v) }
        for b in [play, shut] { b.side = 28; b.imagePosition = .imageOnly }
        shut.look = .bare
        shut.image = Theme.symbol("xmark", 12)
        shut.toolTip = "Close (Esc)"
        shut.setAccessibilityLabel("Close")
        (shut.target, shut.action) = (self, #selector(closed))
        (play.target, play.action) = (self, #selector(toggle))
        (check.target, check.action) = (self, #selector(checked))
        name.font = Theme.font(13, .medium)
        name.textColor = Theme.text
        name.lineBreakMode = .byTruncatingMiddle
        time.textColor = Theme.quiet
        time.font = Theme.digits(12)
        time.alignment = .right
        screen.onClick = { [weak self] in self?.toggle() }
        bar.onSeek = { [weak self] in self?.seek($0 * (self?.length ?? 0)) }
        isHidden = true
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let low = bounds.height - 68
        screen.frame = NSRect(x: 0, y: 2, width: bounds.width, height: max(0, low - 4))
        play.frame = NSRect(x: 0, y: low + 6, width: 28, height: 28)
        shut.frame = NSRect(x: bounds.width - 28, y: low + 6, width: 28, height: 28)
        let left: CGFloat = play.isHidden ? 0 : 38
        bar.frame = NSRect(x: left, y: low + 6, width: max(0, shut.frame.minX - 10 - left), height: 28)
        let box = check.isHidden ? 0 : check.intrinsicContentSize.width + 14
        check.frame = NSRect(x: 0, y: low + 40, width: max(0, box - 14), height: 20)
        let t = ceil(time.intrinsicContentSize.width) + 4
        time.frame = NSRect(x: bounds.width - t, y: low + 42, width: t, height: 18)
        name.frame = NSRect(x: box - 2, y: low + 41, width: max(0, time.frame.minX - 16 - box), height: 18)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard let window else { return close() }
        // Nothing sounds that nobody sees.
        for name in [NSWindow.willMiniaturizeNotification, NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(pause), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(pause), name: NSApplication.didHideNotification, object: nil)
    }

    /// Opens a file at `seconds`, or where its marked part starts, and plays it.
    func open(_ next: FootageItem, at seconds: Double?, in all: [FootageItem]) {
        stop()
        (item, group) = (next, all)
        isHidden = false
        show(next)
        card?.viewerChanged()
        window?.makeFirstResponder(self)
        layoutSubtreeIfNeeded()
        if next.isSought { look(plays: true) } else { load(next, from: seconds ?? next.asset.marks?.start.seconds ?? 0) }
    }

    /// Waits for the disk to say where the file is. `update` goes on from there.
    private func look(plays: Bool) {
        coming = plays
        slow = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, isLooking, let item else { return }
            saysLooking = true
            screen.message = "Looking for \(item.name)…"
            card?.viewerChanged()
        }
    }

    private func found() {
        slow?.cancel()
        (slow, coming) = (nil, nil)
        if saysLooking { (saysLooking, screen.message) = (false, "") }
    }

    private func load(_ it: FootageItem, from seconds: Double, plays: Bool = true) {
        guard let pool = card?.mainWindow?.mediaPanel else { return }
        if it.asset.layer != nil { return loadLayer(it) }
        // A preview is small on purpose. Here the picture is large, so the original comes first.
        guard let path = pool.originals[it.id] ?? it.local else {
            screen.message = it.source == nil ? "\(it.name) is missing." : "This file is on another Mac. Import it to play it."
            return
        }
        reading = path
        if it.asset.isImage { return loadStill(path) }
        start(URL(fileURLWithPath: path), length: it.length, from: seconds, plays: plays)
        guard it.sound else { return }
        loading = Task { [weak self] in
            let levels = try? await AnalysisTools.levels.envelope(for: it.asset, reading: path)
            if !Task.isCancelled { self?.screen.samples = levels?.peakDB ?? [] }
        }
    }

    private func loadStill(_ path: String) {
        let pixels = screen.pixels
        loading = Task { [weak self] in
            let image = try? await MediaReads.pictures.run { FootageScreen.still(path, pixels: pixels) }
            guard !Task.isCancelled, let self else { return }
            if let image { screen.picture = image } else { screen.message = "This picture can’t be shown." }
        }
    }

    /// A graphic shows what has been drawn of it. Looking at one never runs its page or script.
    private func loadLayer(_ it: FootageItem) {
        guard let layer = it.asset.layer, let owner = card?.mainWindow, let p = owner.project, let package = owner.window?.representedURL else { return }
        let engine = owner.runtime.media
        loading = Task { [weak self] in
            if layer.isNative {
                let drawn = try? await engine.layers.frame(it.asset, params: p.resolvedParams(it.asset), at: 0, project: p.id, package: package)
                if !Task.isCancelled { self?.screen.picture = drawn?.0 }
                return
            }
            let part = await engine.layers.pieces(it.asset, in: p, package: package).first { $0.current != nil || $0.stale != nil }
            guard !Task.isCancelled, let self else { return }
            guard let part, let url = part.current ?? part.stale else {
                screen.message = "Nothing is drawn yet. Put it in the cut, and its picture is made."
                return
            }
            if layer.output == .still { return loadStill(url.path) }
            start(url, length: Double(part.to - part.from) / max(1, it.asset.info.video?.frameRate ?? 1), from: 0)
        }
    }

    private func start(_ url: URL, length: Double, from seconds: Double, plays: Bool = true) {
        self.length = length
        let player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        self.player = player
        screen.player = item?.sound == true ? nil : player
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showTime() }
        }
        for v in [play, bar] { v.isHidden = false }
        needsLayout = true
        // The footer names the keys that play it.
        card?.viewerChanged()
        // Opened at its very end there would be nothing to watch.
        if seconds > 0.05, seconds < length - 0.05 { seek(seconds) }
        if plays { run() }
        showTime()
    }

    /// The only way it starts to sound: the film and a finished one stop first.
    private func run(_ rate: Float = 1) {
        FilmPlayer.pauseAll()
        if let film = card?.mainWindow?.runtime.player, film.isPlaying { film.pause() }
        player?.rate = rate
    }

    @objc func pause() {
        if coming == true { coming = false }
        guard isPlaying else { return }
        player?.pause()
        showTime()
    }

    private func stop() {
        loading?.cancel()
        found()
        player?.pause()
        if let ticks { player?.removeTimeObserver(ticks) }
        (ticks, player, loading, reading, wanted, length) = (nil, nil, nil, nil, nil, 0)
        screen.clear()
        bar.range = nil
        for v in [play, bar] { v.isHidden = true }
    }

    /// Back to the grid, with the files that were selected.
    func close() {
        guard isOpen else { return }
        let focused = hasKeys || (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        stop()
        (item, group) = (nil, [])
        isHidden = true
        card?.viewerChanged()
        if focused, let grid = card?.browser.grid {
            grid.revealPicked()
            window?.makeFirstResponder(grid)
        }
    }

    @objc private func closed() { close() }

    /// The project changed: new marks show, a file that is gone closes, and another file in its place
    /// is opened instead, since that is what Return adds now.
    func update(_ items: [FootageItem]) {
        guard let item else { return }
        guard let now = items.first(where: { $0.id == item.id }) else { return close() }
        self.item = now
        group = group.compactMap { old in items.first { $0.id == old.id } }
        if !now.asset.isFile(of: item.asset) {
            let playing = isPlaying || coming == true
            stop()
            look(plays: playing)
        }
        if let plays = coming, !now.isSought {
            found()
            load(now, from: now.asset.marks?.start.seconds ?? 0, plays: plays)
        }
        show(now)
    }

    private func show(_ it: FootageItem) {
        let i = group.count > 1 ? group.firstIndex { $0.id == it.id } : nil
        name.stringValue = it.name + (i.map { " · \($0 + 1) of \(group.count)" } ?? "")
        name.toolTip = it.asset.path
        setAccessibilityLabel("Viewer, \(it.name)")
        check.isHidden = it.source == nil || it.source?.inProject == true || it.source?.problem != nil
        showCheck()
        showTime()
        needsLayout = true
    }

    /// The card knows what is checked. The box only shows it.
    func showCheck() { check.state = isChecked ? .on : .off }
    private var isChecked: Bool { item.map { card?.ticked.contains($0.asset.path) == true } ?? false }

    var seconds: Double { wanted ?? max(0, player?.currentTime().seconds ?? 0) }

    private func showTime() {
        guard let item, length > 0 else { time.stringValue = ""; return }
        let now = min(length, seconds)
        bar.fraction = now / length
        screen.fraction = now / length
        bar.range = item.asset.marks.map { $0.start.seconds / length...max($0.start.seconds, $0.end.seconds) / length }
        let clock = MainWindowController.format
        time.stringValue = "\(clock(Time(seconds: now))) of \(clock(Time(seconds: length)))" + (item.asset.marks.map { " · range \(clock($0.duration))" } ?? "")
        let on = isPlaying
        play.image = Theme.symbol(on ? "pause.fill" : "play.fill", 12)
        play.toolTip = on ? "Pause (Space)" : "Play (Space)"
        play.setAccessibilityLabel(on ? "Pause" : "Play")
        needsLayout = true
    }

    private func seek(_ to: Double) {
        guard let player else { return }
        let to = min(length, max(0, to))
        wanted = to
        player.seek(to: CMTime(seconds: to, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            Task { @MainActor in
                guard done, let self, self.player === player else { return }
                self.wanted = nil
                self.showTime()
            }
        }
        showTime()
    }

    @objc private func toggle() {
        guard let player else { return }
        if isPlaying { player.pause() } else {
            if seconds >= length - 0.02 { seek(0) }
            run()
        }
        showTime()
    }

    private func shuttle(_ action: String?) {
        guard let player else { return }
        let sign: Float = action == "reverse" ? -1 : 1
        guard action == "reverse" || action == "forward" else { player.pause(); return showTime() }
        run(sign * Float([1, 2, 4, 8].first { Float($0) > sign * player.rate } ?? 8))
        showTime()
    }

    private func step(_ frames: Double) {
        guard let player else { return }
        player.pause()
        let rate = item?.asset.info.video?.frameRate ?? 0, fps = rate > 0 ? rate : 30
        seek(((seconds * fps).rounded() + frames) / fps)
    }

    private func go(_ by: Int) {
        guard let item, let grid = card?.browser.grid else { return }
        let list = group.count > 1 ? group : grid.items.filter { $0.source?.problem == nil }
        guard let i = list.firstIndex(where: { $0.id == item.id }), list.indices.contains(i + by) else { return }
        let next = list[i + by]
        if group.count < 2 { grid.pick(next, flags: []) }
        open(next, at: nil, in: group.count > 1 ? group : [next])
    }

    @objc private func checked() {
        guard let item else { return }
        card?.tick(only: item, !isChecked)
    }

    /// Nobody else has the keyboard. A click on a button leaves it with the window.
    private var hasKeys: Bool { window.map { $0.firstResponder === self || $0.firstResponder === $0 } ?? false }

    /// Every key that means something here, before the film's own keys see it. The rail, a button or
    /// a source reached with Tab keeps its own.
    func take(_ key: String, held: Bool) -> Bool {
        guard let item, let owner = card?.mainWindow, owner.takesCommands(), hasKeys else { return false }
        let binding = owner.binding(key)
        if binding?.tool == "player.step" { step(binding?.args?["frames"]?.doubleValue ?? 1); return true }
        if key == "up" || key == "down" { if !held { go(key == "up" ? -1 : 1) }; return true }
        let marks = ["i", "o", "alt+i", "alt+o"].contains(key)
        guard marks || ["escape", "return", "space"].contains(key) || ["player.toggle", "player.shuttle", "player.jump"].contains(binding?.tool) else { return false }
        if held { return true }
        if marks {
            if item.canMark, length > 0 { owner.mediaPanel.mark(item.asset, fraction: seconds / length, start: key.hasSuffix("i")) }
        } else if key == "escape" { close() }
        else if key == "return" {
            if item.source == nil { card?.addSelection() }
            else if !check.isHidden { card?.tick(only: item, !isChecked) }
        } else if key == "space" || binding?.tool == "player.toggle" { toggle() }
        else if binding?.tool == "player.shuttle" { shuttle(binding?.args?["action"]?.stringValue) }
        else { player?.pause(); seek(["start", "previousEdge"].contains(binding?.args?["to"]?.stringValue) ? 0 : length) }
        return true
    }
}
