import AppKit
import AVFoundation
import EditorCore
import EditorKit
import MediaEngine

/// Only the visible rows own views or ask for pictures. Scrolling replaces
/// the outstanding requests with the ones for the new viewport.
@MainActor
final class FootageGrid: NSView, NSDraggingSource, TakesKeys {
    func takes(_ key: String) -> Bool { !items.isEmpty && ["left", "right", "up", "down"].contains(key.replacingOccurrences(of: "shift+", with: "")) }
    weak var pool: MediaPoolPanel?
    var toggle: ((FootageItem, Bool) -> Void)?
    var ticked = Set<String>() { didSet { for tile in tiles.values { tile.refresh() } } }
    var onSelection: (() -> Void)?
    /// Opens a file large, at a time when the pointer is on one. Only Footage has the room for it.
    var onOpen: ((FootageItem, Double?) -> Void)?
    var picked = Set<EntityID>() {
        didSet {
            guard picked != oldValue else { return }
            for tile in tiles.values { tile.needsDisplay = true }
            onSelection?()
        }
    }
    let compact: Bool
    /// How high the pictures are.
    var size: CGFloat = 200
    private(set) var items: [FootageItem] = []
    private(set) var tiles: [Int: FootageTile] = [:]
    private struct Line { var files: Range<Int>, y: CGFloat, height: CGFloat }
    private var frames: [NSRect] = [], rows: [Line] = []
    /// Where a run of selected files began, and the end that ⇧ and the arrows move.
    private var anchor: Int?, head: Int?
    private let films = Filmstrips()
    let scrub = FootageSkim()
    private var sounds: [Int: Task<Void, Never>] = [:]
    private(set) weak var hovered: FootageTile?
    private var player: AVPlayer?
    private var marking = false
    private var returnPoint: NSPoint?
    var listening: Bool { player != nil }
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
            if list.map(\.id) != items.map(\.id) { clear(); (anchor, head) = (nil, nil) }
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

    /// The size of a file's picture in the grid: as high as the slider says, unless that makes it too wide.
    private func picture(_ item: FootageItem, most: CGFloat) -> NSSize {
        // A sound's wave takes the room of an upright picture.
        var aspect: CGFloat = 9 / 16
        if let v = item.asset.info.video, v.width > 0, v.height > 0 { aspect = CGFloat(v.width) / CGFloat(v.height) }
        let w = max(24, min(size * aspect, size * 1.25, most))
        return NSSize(width: w.rounded(), height: max(20, min(size, w / aspect).rounded()))
    }

    /// Every cell is as wide as its picture with a little room, so the files of a shoot stand close
    /// whatever shape they have. A row is as high as its highest picture.
    func fit() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let width = max(1, clip.bounds.width)
        (frames, rows) = ([], [])
        var y: CGFloat = 0
        if compact {
            for i in items.indices {
                frames.append(NSRect(x: 0, y: y + 3, width: width, height: 66))
                rows.append(Line(files: i..<i + 1, y: y, height: 72))
                y += 72
            }
        } else {
            let caption = FootageTile.caption + (showDetails ? 34 : 0), least: CGFloat = showDetails ? 168 : 132
            var x: CGFloat = 0, first = 0, high: CGFloat = 0
            func close(_ end: Int) {
                guard end > first else { return }
                let h = high + FootageTile.inset + caption
                for i in first..<end { frames[i].size.height = h }
                rows.append(Line(files: first..<end, y: y, height: h + 8))
                (y, x, first, high) = (y + h + 8, 0, end, 0)
            }
            for (i, item) in items.enumerated() {
                let box = picture(item, most: width - 24), w = max(least, box.width + 24)
                if x > 0, x + w - 8 > width { close(i) }
                frames.append(NSRect(x: x, y: y, width: min(w - 8, width), height: 0))
                (x, high) = (x + w, max(high, box.height))
            }
            close(items.count)
        }
        let next = NSSize(width: width, height: max(clip.bounds.height, y))
        if frame.size != next { setFrameSize(next) }
        showVisible()
    }

    /// The picture of a file, in the coordinates of its tile.
    func picture(in tile: FootageTile) -> NSRect {
        let box = picture(tile.item, most: bounds.width - 24)
        let low = tile.bounds.height - FootageTile.caption - (showDetails ? 34 : 0)
        return NSRect(x: FootageTile.inset, y: low - box.height, width: box.width, height: box.height)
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
        guard window != nil, !isHiddenOrHasHiddenAncestor, frames.count == items.count else { clear(); return }
        let seen = visibleRect
        let lines = rows.filter { $0.y < seen.maxY && $0.y + $0.height > seen.minY }
        let range = (lines.first?.files.lowerBound ?? 0)..<(lines.last?.files.upperBound ?? 0)
        for i in tiles.keys where !range.contains(i) { remove(i) }
        for i in range {
            if let tile = tiles[i] { tile.frame = frames[i]; continue }
            let item = items[i], tile = FootageTile(item, grid: self)
            // A graphic's picture takes a moment to find. Until then it looks as it did.
            if item.asset.layer != nil { tile.image = pool?.drawn[item.id] }
            tile.frame = frames[i]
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
            if tile.item.asset.layer != nil {
                guard let image else { continue }
                pool?.drawn[tile.item.id] = image
            }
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
            head = i
            picked = Set(items[min(i, anchor)...max(i, anchor)].map(\.id))
        } else {
            (anchor, head) = (i, i)
            if flags.contains(.command) { picked.formSymmetricDifference([item.id]) }
            else { picked = [item.id] }
        }
        if item.source == nil { pool?.select(Array(picked)) }
    }

    var selection: [MediaAsset] { items.filter { picked.contains($0.id) && $0.source == nil }.map(\.asset) }

    func revealPicked() {
        window?.contentView?.layoutSubtreeIfNeeded()
        if let i = items.firstIndex(where: { picked.contains($0.id) }) {
            scrollToVisible(frames[i])
            window?.makeFirstResponder(self)
        }
    }

    @objc func add() {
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
        let pointed = marking ? hovered : nil
        marking = false
        if plays(key), open(pointed) { return true }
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

    /// Space and the key for Play open a file. On a card Space checks files for import instead.
    private func plays(_ key: String) -> Bool {
        guard onOpen != nil, let window, (window as? EditorWindow)?.typing != true,
              window.firstResponder === self || window.firstResponder === window else { return false }
        if key == "space" { return items.first?.source == nil }
        let binding = pool?.owner?.binding(key)
        return binding?.tool == "player.shuttle" && binding?.args?["action"]?.stringValue == "forward"
    }

    /// The file under the pointer, from where it was skimmed to, or the first that is selected.
    @discardableResult
    func open(_ tile: FootageTile?) -> Bool {
        if let tile {
            let seconds = tile.fraction.map { $0 * tile.item.length }
            if !picked.contains(tile.item.id) { pick(tile.item, flags: []) }
            onOpen?(tile.item, seconds)
            return true
        }
        // A missing file that stands first does not keep the others from playing.
        let chosen = items.filter { picked.contains($0.id) }
        guard let item = chosen.first(where: \.plays) ?? chosen.first else { return false }
        onOpen?(item, nil)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let i = target(event.keyCode) else { super.keyDown(with: event); return }
        pick(items[i], flags: event.modifierFlags.contains(.shift) ? .shift : [])
        scrollToVisible(frames[i])
    }

    /// The file an arrow leads to. Up and down keep to what stands nearest over or under it.
    private func target(_ code: UInt16) -> Int? {
        guard [123, 124, 125, 126].contains(code), !items.isEmpty, frames.count == items.count else { return nil }
        let first = items.firstIndex { picked.contains($0.id) }
        // A file selected from elsewhere, as by an import, is where a run begins.
        if let a = anchor, let h = head, items.indices.contains(a), items.indices.contains(h), picked.contains(items[h].id) {} else { (anchor, head) = (first, first) }
        guard let now = head else { return code == 123 || code == 126 ? items.count - 1 : 0 }
        if code == 123 { return max(0, now - 1) }
        if code == 124 { return min(items.count - 1, now + 1) }
        guard let row = rows.firstIndex(where: { $0.files.contains(now) }), rows.indices.contains(row + (code == 125 ? 1 : -1)) else { return now }
        let x = frames[now].midX
        return rows[row + (code == 125 ? 1 : -1)].files.min { abs(frames[$0].midX - x) < abs(frames[$1].midX - x) }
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
        guard ready, !selection.isEmpty else { return }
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
