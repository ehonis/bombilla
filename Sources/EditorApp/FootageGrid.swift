import AppKit
import AVFoundation
import EditorCore
import EditorKit
import MediaEngine

/// Only the visible rows own views or ask for pictures. Scrolling replaces
/// the outstanding requests with the ones for the new viewport.
@MainActor
final class FootageGrid: NSView, NSDraggingSource, TakesKeys {
    func takes(_ key: String) -> Bool { !items.isEmpty && ["left", "right", "up", "down"].contains(key) }
    weak var pool: MediaPoolPanel?
    var toggle: ((FootageItem, Bool) -> Void)?
    var ticked = Set<String>() { didSet { for tile in tiles.values { tile.refresh() } } }
    var onSelection: (() -> Void)?
    var picked = Set<EntityID>() {
        didSet {
            guard picked != oldValue else { return }
            for tile in tiles.values { tile.needsDisplay = true }
            onSelection?()
        }
    }
    let compact: Bool
    var size: CGFloat = 180
    private(set) var items: [FootageItem] = []
    private(set) var tiles: [Int: FootageTile] = [:]
    private var columns = 1, cell = NSSize.zero
    private let films = Filmstrips()
    let scrub = FootageSkim()
    private var sounds: [Int: Task<Void, Never>] = [:]
    private(set) weak var hovered: FootageTile?
    private var player: AVPlayer?
    private var marking = false
    private var returnPoint: NSPoint?
    var listening: Bool { player != nil }
    private var anchor: Int?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        tiles.values.forEach { $0.needsDisplay = true }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        tiles.values.forEach { $0.needsDisplay = true }
        return super.resignFirstResponder()
    }

    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }

    init(compact: Bool) {
        self.compact = compact
        super.init(frame: .zero)
        films.onNew = { [weak self] in self?.pictures() }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Footage")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidHide() { super.viewDidHide(); clear() }
    override func viewDidUnhide() { super.viewDidUnhide(); showVisible() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clear(); return }
        showVisible()
    }

    func display(_ list: [FootageItem], reset: Bool) {
        if list != items {
            if list.map(\.id) != items.map(\.id) { clear(); anchor = nil }
            items = list
            for (i, tile) in tiles {
                let next = items[i]
                if tile.item.local != next.local || tile.item.asset.fingerprint != next.asset.fingerprint || tile.item.asset.layer != next.asset.layer {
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

    var showDetails: Bool { !compact && size >= 180 && items.first?.source != nil }

    func fit() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let width = max(1, clip.bounds.width)
        columns = compact ? 1 : max(1, Int(width / (size + 12)))
        cell = NSSize(width: floor(width / CGFloat(columns)), height: compact ? 72 : ceil(size * 0.82) + 88 + (showDetails ? 34 : 0))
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
        tile.loading?.cancel()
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
            if item.asset.layer != nil { tile.showLayer() } else { sound(i, tile) }
        }
        pictures()
    }

    private func sound(_ i: Int, _ tile: FootageTile) {
        let item = tile.item
        guard item.sound, tile.samples == nil, let path = item.local else { return }
        sounds.removeValue(forKey: i)?.cancel()
        guard !Disks.isLeaving(path) else { return }
        sounds[i] = Task { [weak self, weak tile] in
            let levels = try? await AnalysisTools.levels.envelope(for: item.asset, reading: path)
            guard !Task.isCancelled else { return }
            self?.sounds[i] = nil
            tile?.samples = levels?.peakDB
            tile?.needsDisplay = true
        }
    }

    func pictures() {
        films.begin()
        for i in tiles.keys.sorted() {
            guard let tile = tiles[i], tile !== hovered, !tile.item.sound, let url = tile.render?.url ?? tile.item.local.map({ URL(fileURLWithPath: $0) }) else { continue }
            let t = tile.render?.time ?? tile.item.length / 2
            let image = films.picture(url, at: t, level: Filmstrips.level(max(t / 8, 0.125)), still: tile.item.asset.isImage)
            if image !== tile.image { tile.image = image; tile.needsDisplay = true }
        }
        films.end()
    }

    func letGo() {
        if let hovered, let path = hovered.item.local, Disks.isLeaving(path) { leave(hovered) }
    }

    func skim(_ tile: FootageTile, fraction: Double, listen: Bool) {
        guard let path = tile.item.local, tile.item.length > 0, !Disks.isLeaving(path) else { return }
        if hovered !== tile {
            if let hovered { leave(hovered) }
            hovered = tile
        }
        tile.fraction = min(1, max(0, fraction))
        marking = true
        if !tile.item.sound { scrub.show(tile, at: fraction * tile.item.length, path: path) }
        guard listen, tile.item.asset.info.audio != nil else { player?.pause(); return }
        if player == nil { player = AVPlayer(url: URL(fileURLWithPath: path)) }
        let t = CMTime(seconds: fraction * tile.item.length, preferredTimescale: 600)
        player?.currentItem?.forwardPlaybackEndTime = t + CMTime(seconds: 0.15, preferredTimescale: 600)
        player?.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        player?.play()
    }

    func lookAgain() {
        films.lookAgain()
        pictures()
        for (i, tile) in tiles { sound(i, tile) }
        if let tile = hovered, let f = tile.fraction, let path = tile.item.local, !tile.item.sound, !Disks.isLeaving(path) {
            scrub.stop()
            scrub.show(tile, at: f * tile.item.length, path: path)
        }
    }

    func leave(_ tile: FootageTile) {
        guard hovered === tile else { return }
        player?.pause()
        player = nil
        hovered = nil
        marking = false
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

    var selection: [MediaAsset] { items.filter { picked.contains($0.id) && $0.source == nil }.map(\.asset) }

    func revealPicked() {
        window?.contentView?.layoutSubtreeIfNeeded()
        if let i = items.firstIndex(where: { picked.contains($0.id) }) {
            scrollToVisible(rect(i))
            window?.makeFirstResponder(self)
        }
    }

    func add() {
        guard items.first?.source == nil else { return }
        if let owner = pool?.owner, owner.here == .footage, owner.footagePlace.link.shot != nil {
            owner.footagePlace.link.attach()
        } else {
            pool?.addAtPlayhead()
        }
    }

    /// Called before the window keymap and the field editor. Only marking
    /// follows the pointer, until another key or a click takes over.
    func take(_ key: String) -> Bool {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        if marking, ["i", "o", "alt+i", "alt+o"].contains(key),
           let tile = hovered, tile.item.canMark, let f = tile.fraction, let pool {
            guard (window as? EditorWindow)?.typing != true else { return false }
            if !compact || window?.firstResponder === self {
                if picked.contains(tile.item.id) { window?.makeFirstResponder(self) }
                else { pick(tile.item, flags: []) }
            }
            pool.mark(tile.item.asset, fraction: f, start: key.hasSuffix("i"))
            return true
        }
        marking = false
        guard window?.firstResponder === self else { return false }
        if key == "space", items.first?.source != nil {
            let group = items.filter { picked.contains($0.id) && $0.source?.inProject == false && $0.source?.problem == nil }
            if let first = group.first { toggle?(first, group.contains { !ticked.contains($0.asset.path) }) }
            return true
        }
        guard key == "return" else { return false }
        add()
        return true
    }

    override func keyDown(with event: NSEvent) {
        let offsets: [UInt16: Int] = [123: -1, 124: 1, 125: columns, 126: -columns]
        guard let delta = offsets[event.keyCode], !items.isEmpty else { super.keyDown(with: event); return }
        let i = min(items.count - 1, max(0, (items.firstIndex { picked.contains($0.id) } ?? -delta) + delta))
        pick(items[i], flags: [])
        scrollToVisible(rect(i))
    }

    /// The self-test supplies the pasteboard AppKit would give the destination.
    var testBoard: NSPasteboard?

    func drag(_ event: NSEvent, tile: FootageTile) {
        guard tile.item.source == nil, !selection.isEmpty else { return }
        let writers = selection.map { MediaPoolPanel.writer($0, original: pool?.originals[$0.id]) }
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
        if !compact {
            returnPoint = visibleRect.origin
            pool?.edit()
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // A different application can accept the file URL. Nothing was
        // placed in this window in that case either.
        let inside = pool?.owner?.window?.frame.contains(screenPoint) == true
        finishDrag(inside ? operation : [])
    }

    func finishDrag(_ operation: NSDragOperation) {
        defer { returnPoint = nil }
        guard operation.isEmpty, let returnPoint, let owner = pool?.owner, owner.here == .edit else { return }
        owner.go(to: .footage)
        scroll(returnPoint)
        window?.makeFirstResponder(self)
    }
}

/// AppKit asks the first responder before the timeline. A card being
/// imported has no project files to remove.
extension FootageGrid: NSMenuItemValidation {
    private var ready: Bool { pool?.owner?.takesCommands() == true && !isHiddenOrHasHiddenAncestor }

    override func selectAll(_ sender: Any?) {
        guard ready, items.first?.source == nil else { return }
        pool?.select(items.map(\.id))
    }

    @objc func cut(_ sender: Any?) {}

    @objc func delete(_ sender: Any?) {
        guard ready, pool?.canRemove(selection) == true else { return }
        pool?.confirm(selection)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(NSText.cut(_:)): return false
        case #selector(NSText.delete(_:)): return ready && pool?.canRemove(selection) == true
        case #selector(NSText.selectAll(_:)): return ready && !items.isEmpty && items.first?.source == nil
        default: return true
        }
    }
}
