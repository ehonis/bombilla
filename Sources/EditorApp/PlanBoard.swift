import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// A single scrolling canvas. Only cards in sight ask for pictures.
final class PlanBoard: NSView, TakesKeys {
    weak var owner: MainWindowController?
    private var package: URL?
    var rows: [PlanComparison.Row] = []
    var shape: CGFloat = 1
    var spoken: [PlanElement.Key: PlanElement] = [:]
    var toShootOnly = false
    var day = false {
        didSet {
            if day != oldValue {
                cancel()
                fit()
                NSAccessibility.post(element: self, notification: .layoutChanged)
            }
        }
    }
    var columns = 1
    var tile = NSSize.zero
    var frames: [NSRect] = []
    var groups: [(title: String, y: CGFloat)] = []
    var order: [Int] = []
    let images = PlanPictures()
    var skim: (card: EntityID, image: NSImage)? { didSet { needsDisplay = true } }
    var selected: EntityID? { owner?.planPanel.open }
    var picked: Int? { rows.firstIndex { $0.card.id == selected } }
    var dropLabel = ""
    var drop: Int? { didSet { needsDisplay = true } }

    struct Drag {
        let source: Int, down: NSPoint
        var mouse: NSPoint, gap: Int?
    }
    var drag: Drag?
    /// The neighboring cards stay parted until the command reaches the window.
    private var pending: Drag?
    private(set) var edit: Task<Void, Never>?
    private var queued = 0
    private var requested: [EntityID]?
    private var horizontal = Glide(), vertical = Glide()
    private var link: CADisplayLink?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func draw(_ dirty: NSRect) { paint(dirty) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, MediaPoolPanel.fileType, MediaPoolPanel.layerType])
        images.changed = { [weak self] in self?.needsDisplay = true }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Shot board")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ new: [PlanComparison.Row], _ ratio: CGFloat) {
        if package != owner?.window?.representedURL {
            package = owner?.window?.representedURL
            images.reset()
        }
        let reordered = rows.map(\.card.id) != new.map(\.card.id)
        let was = rows, old = frames, landing = pending
        if reordered || ratio != shape {
            drag = nil
            pending = nil
            horizontal = Glide()
            vertical = Glide()
        }
        skim = nil
        rows = new
        shape = ratio
        fit()
        if !spoken.isEmpty && was != new {
            NSAccessibility.post(element: self, notification: .layoutChanged)
            for row in new {
                let id = row.card.id
                if let box = spoken[.init(id: id, check: true)],
                   was.first(where: { $0.card.id == id })?.card.shotOnDay != row.card.shotOnDay {
                    NSAccessibility.post(element: box, notification: .valueChanged)
                }
            }
        }
        guard reordered else { return }
        revealSelection()
        guard !day, was.count == new.count, old.count == was.count, frames.count == new.count, window != nil,
              !Accessibility.reduceMotion else { return }
        let now = CACurrentMediaTime()
        for i in rows.indices {
            let id = rows[i].card.id
            guard let j = was.firstIndex(where: { $0.card.id == id }), i != j else { continue }
            var from = old[slot(j, landing)]
            if let d = landing, d.source == j {
                let p = convert(d.mouse, from: nil)
                from = old[j].offsetBy(dx: p.x - d.down.x, dy: p.y - d.down.y)
            }
            horizontal.start(id, away: from.minX - frames[i].minX, now)
            vertical.start(id, away: from.minY - frames[i].minY, now)
        }
        if horizontal.isMoving { animate() }
    }

    override func setFrameSize(_ size: NSSize) {
        let old = frame.width
        super.setFrameSize(size)
        if old != size.width { cancel(); fit() }
    }

    func fit() {
        guard let clip = enclosingScrollView?.contentView, clip.bounds.width > 1 else {
            frames = []
            order = []
            return
        }
        let w = clip.bounds.width, gap: CGFloat = 14
        columns = max(1, Int((w - 32 + gap) / ((shape < 0.9 ? 120 : 211) + gap)))
        let width = max(1, floor((w - 32 + gap) / CGFloat(columns) - gap))
        tile = NSSize(width: width, height: min(390, round(width / max(shape, 0.01))) + 100)
        frames = Array(repeating: .zero, count: rows.count)
        order = []
        groups = []
        var end: CGFloat = 16
        if day {
            var cameras: [String] = [], shots: [String: [Int]] = [:]
            for i in rows.indices where rows[i].state != .suggested && (!toShootOnly || rows[i].toShoot) {
                let camera = rows[i].card.camera.trimmingCharacters(in: .whitespacesAndNewlines)
                if shots[camera] == nil { cameras.append(camera) }
                shots[camera, default: []].append(i)
            }
            for camera in cameras {
                groups.append((camera.isEmpty ? "No camera specified" : camera, end))
                end += 32
                for i in (shots[camera] ?? []).sorted(by: { rows[$0].card.mustHave && !rows[$1].card.mustHave }) {
                    frames[i] = NSRect(x: 16, y: end, width: w - 32, height: 76)
                    order.append(i)
                    end += 76
                }
                end += 20
            }
        } else {
            order = Array(rows.indices)
            for i in rows.indices {
                frames[i] = NSRect(x: 16 + CGFloat(i % columns) * (width + gap), y: 12 + CGFloat(i / columns) * (tile.height + gap), width: width, height: tile.height)
                end = frames[i].maxY + 16
            }
        }
        let size = NSSize(width: w, height: max(end, clip.bounds.height))
        if frame.size != size { super.setFrameSize(size) }
        needsDisplay = true
    }

    func revealSelection() {
        guard let i = picked, frames.indices.contains(i), !frames[i].isEmpty else { return }
        scrollToVisible(frames[i].insetBy(dx: 0, dy: -8))
    }

    func index(at p: NSPoint) -> Int? { order.first { frames[$0].contains(p) } }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        guard pending == nil, requested == nil, let i = index(at: p) else { return }
        let c = rows[i].card
        skim = nil
        owner?.planPanel.show(card: c.id, reveal: false)
        if day {
            if p.x < frames[i].minX + 60 { tick(c) }
        } else {
            drag = Drag(source: i, down: p, mouse: e.locationInWindow, gap: nil)
        }
    }

    func tick(_ c: PlanCard) {
        change(c.id) { p, i in UpdateCard(id: c.id, shotOnDay: !p.plan[i].shotOnDay) }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let d = drag else { return }
        drag?.mouse = e.locationInWindow
        let p = convert(e.locationInWindow, from: nil)
        guard d.gap != nil || hypot(p.x - d.down.x, p.y - d.down.y) > 4 else { return }
        follow()
        animate()
    }

    private func follow() {
        guard let d = drag else { return }
        let p = convert(d.mouse, from: nil)
        let column = min(columns - 1, max(0, Int((p.x - 9) / (tile.width + 14))))
        let row = max(0, Int((p.y - 5) / (tile.height + 14)))
        let gap = visibleRect.contains(p) ? min(rows.count - 1, row * columns + column) : nil
        let old = drag
        drag?.gap = gap
        if d.gap != gap { glide(from: old) }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        guard let d = drag else { return }
        guard let to = d.gap, visibleRect.contains(convert(e.locationInWindow, from: nil)) else {
            cancel()
            if d.gap != nil { owner?.show("Card put back. Drop it on the board to move it.") }
            return
        }
        guard to != d.source else { cancel(); return }
        let id = rows[d.source].card.id
        pending = drag
        drag = nil
        let order = rows.map(\.card.id)
        change(id) { p, i in
            guard i != to, p.plan.map(\.id) == order else { return nil }
            return MoveCard(id: id, index: to)
        }
    }

    func cancel() {
        let old = drag ?? pending
        pending = nil
        drag = nil
        if old?.gap != nil, frames.count == rows.count { glide(from: old); needsDisplay = true }
    }

    private func slot(_ i: Int, _ d: Drag?) -> Int {
        guard let d, let gap = d.gap else { return i }
        if i == d.source { return gap }
        if i > d.source && i <= gap { return i - 1 }
        if i < d.source && i >= gap { return i + 1 }
        return i
    }

    func position(_ i: Int, _ now: CFTimeInterval) -> NSRect {
        let id = rows[i].card.id
        return frames[slot(i, drag ?? pending)].offsetBy(dx: horizontal.offset(id, now), dy: vertical.offset(id, now))
    }

    private func glide(from old: Drag?) {
        guard !Accessibility.reduceMotion else { return }
        let now = CACurrentMediaTime()
        for i in rows.indices where i != drag?.source {
            let a = frames[slot(i, old)], b = frames[slot(i, drag)], id = rows[i].card.id
            if a.minX != b.minX { horizontal.start(id, away: a.minX - b.minX + horizontal.offset(id, now), now) }
            if a.minY != b.minY { vertical.start(id, away: a.minY - b.minY + vertical.offset(id, now), now) }
        }
        animate()
    }

    private func animate() {
        guard link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { link?.invalidate(); link = nil; drag = nil }
        else { fit() }
    }

    @objc private func step(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        horizontal.settle(now)
        vertical.settle(now)
        needsDisplay = true
        if let d = drag, d.gap != nil {
            let y = convert(d.mouse, from: nil).y, v = visibleRect
            let speed = max(0, y - v.maxY + 28) - max(0, v.minY + 28 - y)
            if speed != 0 {
                scroll(NSPoint(x: 0, y: v.minY + min(80, max(-80, speed)) * 16 * (l.targetTimestamp - l.timestamp)))
                follow()
            }
        } else if !horizontal.isMoving && !vertical.isMoving {
            l.invalidate()
            link = nil
        }
    }

    /// Keys can arrive faster than the window follows a command. Keep the
    /// requested order for navigation and apply each edit to the latest cut.
    private func change(_ id: EntityID, _ command: @escaping (Project, Int) -> (any EditorCommand)?) {
        guard let owner else { return }
        let session = owner.openSession
        queued += 1
        edit = Task { [edit] in
            await edit?.value
            let ok = await owner.perform(in: session) { p in
                guard let i = try? p.cardIndex(id), let change = command(p, i) else { return [] }
                return [change]
            }
            queued -= 1
            if queued == 0 {
                requested = nil
                if !ok || pending != nil { cancel() }
            }
        }
    }

    func takes(_ key: String) -> Bool {
        selected != nil && (["left", "right", "up", "down", "return", "delete", "forwarddelete"].contains(key) || day && key == "space")
    }

    func canMove(_ by: Int) -> Bool {
        let ids = requested ?? rows.map(\.card.id)
        guard drag == nil, !day, let id = selected, let i = ids.firstIndex(of: id) else { return false }
        return ids.indices.contains(i + by)
    }

    func move(_ by: Int) {
        guard drag == nil, !day, let id = selected else { return }
        var ids = requested ?? rows.map(\.card.id)
        guard let i = ids.firstIndex(of: id), ids.indices.contains(i + by) else { return }
        ids.insert(ids.remove(at: i), at: i + by)
        requested = ids
        change(id) { p, i in
            guard p.plan.indices.contains(i + by) else { return nil }
            return MoveCard(id: id, index: i + by)
        }
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { cancel(); return }
        guard drag == nil, let id = selected else { return }
        var ids = day ? order.map { rows[$0].card.id } : requested ?? rows.map(\.card.id)
        guard let at = ids.firstIndex(of: id) else { return }
        let key = Self.normalizedKey(e)
        if let b = owner?.binding(key), b.tool == "ui.moveCard" { return move(b.args?["by"] == .number(-1) ? -1 : 1) }
        switch key {
        case "left", "right", "up", "down":
            let delta = e.keyCode < 125 || day ? 1 : columns
            let j = at + ([123, 126].contains(e.keyCode) ? -delta : delta)
            if ids.indices.contains(j) { owner?.planPanel.show(card: ids[j]) }
        case "return":
            owner?.planPanel.show(card: id)
            window?.makeFirstResponder(owner?.planPanel.controls["card.what"])
        case "space" where day:
            if !e.isARepeat, let i = picked { tick(rows[i].card) }
        case "delete", "forwarddelete":
            guard !e.isARepeat else { return }
            ids.remove(at: at)
            if !day { requested = ids }
            if !ids.isEmpty { owner?.planPanel.show(card: ids[min(at, ids.count - 1)], reveal: false) }
            change(id) { _, _ in RemoveCards(ids: [id]) }
        default: super.keyDown(with: e)
        }
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        guard !day, let i = index(at: convert(e.locationInWindow, from: nil)) else { return nil }
        owner?.planPanel.show(card: rows[i].card.id, reveal: false)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (label, delta) in [("Move left", -1), ("Move right", 1)] {
            let item = menu.addItem(withTitle: label, action: #selector(shift(_:)), keyEquivalent: "")
            let key = owner?.runtime.keymap.current.key(for: "ui.moveCard", .object(["by": .number(Double(delta))]))
            KeyChord.apply(key, baseTitle: label, to: item, tabStop: 120)
            item.target = self
            item.tag = delta
            item.isEnabled = rows.indices.contains(i + delta)
        }
        return menu
    }

    @objc private func shift(_ item: NSMenuItem) { move(item.tag) }

    /// The mark and the drop use the same reading of the pasteboard.
    enum Drop {
        case reference(URL)
        case takes(MediaPoolPanel.Drop)

        var label: String {
            switch self {
            case .reference: "Set reference"
            case .takes: "Attach footage"
            }
        }
    }

    private func read(_ board: NSPasteboard) -> Drop? {
        guard let p = owner?.project, let files = MediaPoolPanel.drop(board, in: p) else { return nil }
        if case .files(let urls, let layers) = files, layers.isEmpty, urls.count == 1, let url = urls.first,
           UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true { return .reference(url) }
        return .takes(files)
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        dropLabel = read(s.draggingPasteboard)?.label ?? ""
        drop = dropLabel.isEmpty ? nil : index(at: convert(s.draggingLocation, from: nil))
        return drop == nil ? [] : .copy
    }
    override func draggingExited(_ s: NSDraggingInfo?) { drop = nil }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        defer { drop = nil }
        guard let i = index(at: convert(s.draggingLocation, from: nil)), let owner, let action = read(s.draggingPasteboard) else { return false }
        let id = rows[i].card.id
        owner.planPanel.show(card: id)
        switch action {
        case .reference(let url):
            owner.planPanel.run("plan.update", ["id": .string(id.raw), "reference": .string(url.path)])
        case .takes(let files):
            owner.attach(files, to: id)
        }
        return true
    }
}
