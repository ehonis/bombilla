import AppKit
import AVFoundation
import EditorCore
import EditorKit
import MediaEngine

/// Only the visible rows own views or ask for pictures. Scrolling replaces
/// the outstanding requests with the ones for the new viewport.
@MainActor
final class FootageGrid: NSView, NSDraggingSource {
    weak var pool: MediaPoolPanel?
    var toggle: ((FootageItem, Bool) -> Void)?
    var ticked = Set<String>() { didSet { for tile in tiles.values { tile.refresh() } } }
    var picked = Set<EntityID>() { didSet { for tile in tiles.values { tile.needsDisplay = true } } }
    let compact: Bool
    var size: CGFloat = 180
    private(set) var items: [FootageItem] = []
    private(set) var tiles: [Int: FootageTile] = [:]
    private var columns = 1, cell = NSSize.zero
    private let films = Filmstrips(), scrub = Filmstrips()
    private var sounds: [Int: Task<Void, Never>] = [:]
    private(set) weak var hovered: FootageTile?
    private var player: AVPlayer?
    private var monitor: Any?
    private var anchor: Int?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    init(compact: Bool) {
        self.compact = compact
        super.init(frame: .zero)
        films.onNew = { [weak self] in self?.pictures() }
        scrub.onNew = { [weak self] in self?.skimPicture() }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Footage")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidHide() { super.viewDidHide(); clear() }
    override func viewDidUnhide() { super.viewDidUnhide(); showVisible() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if window == nil { clear(); return }
        // Under the mouse even before a click. A field editor always keeps
        // its letters, and a hidden library never gets a key.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let key = MainWindowController.keyString(e), number = e.windowNumber
            let handled = MainActor.assumeIsolated {
                guard let self, self.window?.windowNumber == number, !(self.window?.firstResponder is NSText),
                      !self.isHiddenOrHasHiddenAncestor, self.hovered != nil else { return false }
                return self.take(key)
            }
            return handled ? nil : e
        }
        showVisible()
    }

    func display(_ list: [FootageItem], reset: Bool) {
        if list != items {
            if list.map(\.id) != items.map(\.id) { clear(); anchor = nil }
            items = list
            for (i, tile) in tiles {
                let next = items[i]
                if tile.item.local != next.local || tile.item.asset.fingerprint != next.asset.fingerprint {
                    remove(i)
                } else {
                    tile.item = next
                    tile.refresh()
                }
            }
        }
        if reset { scroll(.zero) }
        fit()
    }

    func fit() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let width = max(1, clip.bounds.width)
        columns = compact ? 1 : max(1, Int(width / (size + 12)))
        cell = NSSize(width: floor(width / CGFloat(columns)), height: compact ? 72 : ceil(size * 0.82) + 66)
        let lines = (items.count + columns - 1) / columns
        let next = NSSize(width: width, height: max(clip.bounds.height, CGFloat(lines) * cell.height))
        if frame.size != next { setFrameSize(next) }
        showVisible()
    }

    private func rect(_ i: Int) -> NSRect {
        NSRect(x: CGFloat(i % columns) * cell.width, y: CGFloat(i / columns) * cell.height, width: cell.width, height: cell.height)
            .insetBy(dx: compact ? 0 : 5, dy: 3)
    }

    private func remove(_ i: Int) {
        guard let tile = tiles.removeValue(forKey: i) else { return }
        leave(tile)
        sounds.removeValue(forKey: i)?.cancel()
        tile.removeFromSuperview()
    }

    private func clear() {
        for i in tiles.keys { remove(i) }
        films.stop()
    }

    @objc func showVisible() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, cell.height > 0 else { clear(); return }
        let seen = visibleRect
        let start = max(0, Int(floor(seen.minY / cell.height)) * columns)
        let end = min(items.count, Int(ceil(seen.maxY / cell.height)) * columns)
        let range = min(start, end)..<end
        for i in tiles.keys where !range.contains(i) { remove(i) }
        for i in range {
            if let tile = tiles[i] { tile.frame = rect(i); continue }
            let item = items[i], tile = FootageTile(item, grid: self)
            tile.frame = rect(i)
            tiles[i] = tile
            addSubview(tile)
            guard item.sound, let path = item.local else { continue }
            sounds[i] = Task { [weak tile] in
                var asset = item.asset
                asset.path = path
                let levels = try? await AnalysisTools.levels.envelope(for: asset)
                guard !Task.isCancelled else { return }
                tile?.samples = levels?.peakDB
                tile?.needsDisplay = true
            }
        }
        pictures()
    }

    private func pictures() {
        films.begin()
        for i in tiles.keys.sorted() {
            guard let tile = tiles[i], tile !== hovered, !tile.item.sound, let path = tile.item.local else { continue }
            let t = tile.item.length / 2
            let image = films.picture(URL(fileURLWithPath: path), at: t, level: Filmstrips.level(max(t / 8, 0.125)), still: tile.item.asset.isImage)
            if image !== tile.image { tile.image = image; tile.needsDisplay = true }
        }
        films.end()
    }

    func skim(_ tile: FootageTile, fraction: Double, listen: Bool) {
        guard let path = tile.item.local, tile.item.length > 0 else { return }
        if hovered !== tile {
            if let hovered { leave(hovered) }
            hovered = tile
        }
        tile.fraction = min(1, max(0, fraction))
        skimPicture()
        guard listen, tile.item.asset.info.audio != nil else { player?.pause(); return }
        if player == nil { player = AVPlayer(url: URL(fileURLWithPath: path)) }
        let t = CMTime(seconds: fraction * tile.item.length, preferredTimescale: 600)
        player?.currentItem?.forwardPlaybackEndTime = t + CMTime(seconds: 0.15, preferredTimescale: 600)
        player?.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        player?.play()
    }

    private func skimPicture() {
        guard let tile = hovered, !tile.item.sound, let path = tile.item.local, let f = tile.fraction else { return }
        scrub.begin()
        if let image = scrub.picture(URL(fileURLWithPath: path), at: f * tile.item.length, level: -5) {
            tile.image = image
            tile.needsDisplay = true
        }
        scrub.end()
    }

    func leave(_ tile: FootageTile) {
        guard hovered === tile else { return }
        player?.pause()
        player = nil
        hovered = nil
        tile.fraction = nil
        scrub.stop()
        pictures()
    }

    func pick(_ item: FootageItem, flags: NSEvent.ModifierFlags) {
        window?.makeFirstResponder(self)
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        if flags.contains(.shift), let anchor {
            picked = Set(items[min(i, anchor)...max(i, anchor)].map(\.id))
        } else {
            anchor = i
            if flags.contains(.command) { picked.formSymmetricDifference([item.id]) }
            else { picked = [item.id] }
        }
        if item.source == nil { pool?.select(Array(picked)) }
    }

    func add() {
        if let tile = hovered, !picked.contains(tile.item.id) { pick(tile.item, flags: []) }
        guard items.first?.source == nil else { return }
        pool?.addAtPlayhead()
    }

    @discardableResult func take(_ key: String) -> Bool {
        guard let pool, items.first?.source == nil else { return false }
        switch key {
        case "i", "o":
            guard let tile = hovered, tile.item.canMark, let f = tile.fraction else { return false }
            pool.mark(tile.item.asset, fraction: f, start: key == "i")
        case "return": add()
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if take(MainWindowController.keyString(event)) { return }
        let offsets: [UInt16: Int] = [123: -1, 124: 1, 125: columns, 126: -columns]
        guard let delta = offsets[event.keyCode], !items.isEmpty else { super.keyDown(with: event); return }
        let i = min(items.count - 1, max(0, (items.firstIndex { picked.contains($0.id) } ?? -delta) + delta))
        pick(items[i], flags: [])
        scrollToVisible(rect(i))
    }

    /// The self-test supplies the pasteboard AppKit would give the destination.
    var testBoard: NSPasteboard?

    func drag(_ event: NSEvent, tile: FootageTile) {
        guard tile.item.source == nil, let pool, !pool.selected.isEmpty else { return }
        let writers = pool.selected.map(MediaPoolPanel.writer)
        if let testBoard {
            testBoard.writeObjects(writers)
            revealDestination()
            return
        }
        let held = writers.map { writer -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: writer)
            let image = tile.image.map { NSImage(cgImage: $0, size: tile.picture.size) } ?? Theme.symbol("film", 32, Theme.text)
            d.setDraggingFrame(tile.convert(tile.picture, to: self), contents: image)
            return d
        }
        leave(tile)
        beginDraggingSession(with: held, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        revealDestination()
    }

    private func revealDestination() {
        // The destination lives in Edit. Keep the source alive in Footage
        // while AppKit carries its pasteboard into the timeline.
        if !compact { pool?.edit() }
    }
}
