import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The library in Edit and the project in Footage share selection, file
/// availability and the commands behind every gesture.
@MainActor
final class MediaPoolPanel: NSView {
    weak var owner: MainWindowController?
    let browser = FootageBrowser(compact: true)
    /// Footage shows a file with the picture that was read for it here, and the other way round.
    weak var full: FootageBrowser? { didSet { full?.grid.films.share(browser.grid.films) } }
    private var project: Project?
    private(set) var rows: [MediaAsset] = []
    private(set) var originals: [EntityID: String] = [:]
    private var files: [EntityID: String] = [:]
    private var looking: Task<Void, Never>?
    /// For the self-test: a disk that is slow to answer.
    var beforeLooking: (() async -> Void)?
    static let layerType = NSPasteboard.PasteboardType("bombilla.layer")
    enum Place: String { case here = "", preview = "preview only", missing }
    private(set) var places: [EntityID: Place] = [:]
    let layers = LayerPictures()

    private lazy var add = SoftButton(title: "Import and add…", target: self, action: #selector(importFiles))
    private lazy var camera = SoftButton(title: "Camera…", target: self, action: #selector(fromCard))

    func refreshTooltips(_ app: AppDelegate) {
        add.toolTip = app.tooltip("Add files to the project and timeline", menuAction: #selector(AppDelegate.importMedia(_:)))
        camera.toolTip = app.tooltip("Import from camera", menuAction: #selector(AppDelegate.importFromCard(_:)))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        browser.grid.pool = self
        layers.pool = self
        layers.onNew = { [weak self] id in
            for grid in [self?.browser.grid, self?.full?.grid] { grid?.tiles.values.first { $0.item.id == id }?.showLayer() }
        }
        let bar = NSStackView(views: [add, camera])
        let stack = NSStackView(views: [bar, browser])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        cover(stack, insets: .init(top: 12, left: 12, bottom: 8, right: 12))
        browser.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(project p: Project?) {
        let old = project
        project = p
        // Before the rest: a marker or a clip that moved changes what a layer shows, and nothing else here.
        layers.follow(p, from: old)
        guard p?.media != old?.media || p?.tracks != old?.tracks || p?.plan != old?.plan || p?.versions != old?.versions || p?.id != old?.id else { return }
        let changed = p?.id != old?.id
        rows = p?.media.filter { !$0.isHyperFrames } ?? []
        if changed { places = [:]; files = [:]; originals = [:]; browser.grid.films.shelf.clear() }
        if p?.media != old?.media {
            // Another file now: neither it nor its preview is where the one before was.
            let now = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
            for a in old?.media ?? [] where now[a.id].map({ $0.isFile(of: a) }) != true { (originals[a.id], files[a.id], places[a.id]) = (nil, nil, nil) }
        }
        select(changed ? [] : rows.map(\.id).filter(browser.grid.picked.contains))
        browser.show(items, reset: changed)
        if p?.media != old?.media || changed { lookAgain() }
    }

    private var used: Set<EntityID> { used(in: project) }

    private func used(in project: Project?) -> Set<EntityID> {
        var ids = project?.mediaInUse ?? []
        for c in project?.plan ?? [] { ids.formUnion(c.takes.map(\.asset)) }
        ids.formUnion(project?.covers.map(\.asset) ?? [])
        return ids
    }

    var items: [FootageItem] {
        let used = used
        return rows.map { FootageItem(asset: $0, local: files[$0.id], used: used.contains($0.id), place: places[$0.id] ?? .here) }
    }

    /// A disk can be slow to answer. A newer pass always wins.
    func lookAgain() {
        let assets = rows.filter { $0.layer == nil }, package = owner?.window?.representedURL
        looking?.cancel()
        looking = Task { [weak self, beforeLooking] in
            await beforeLooking?()
            guard let (now, paths, found) = try? await MediaReads.files.run({ () -> ([EntityID: Place], [EntityID: String], [EntityID: String]) in
                var now: [EntityID: Place] = [:], paths: [EntityID: String] = [:], found: [EntityID: String] = [:]
                for a in assets {
                    try Task.checkCancellation()
                    let original = a.original(package: package)
                    let small = package.flatMap { Previews.made(a, package: $0) }?.path
                    now[a.id] = original != nil ? .here : small != nil ? .preview : .missing
                    paths[a.id] = small ?? original
                    found[a.id] = original
                }
                return (now, paths, found)
            }), let self, !Task.isCancelled else { return }
            if now != places || paths != files {
                browser.grid.lookAgain()
                if owner?.footagePlace.card.projectShown == true { full?.grid.lookAgain() }
            }
            places = now
            files = paths
            originals = found
            browser.show(items)
            owner?.footageChecked()
        }
    }

    private var activeGrid: FootageGrid {
        if owner?.here == .footage, owner?.footagePlace.card.projectShown == true, let full { return full.grid }
        return browser.grid
    }

    var selected: [MediaAsset] { activeGrid.selection }

    func select(_ ids: [EntityID]) {
        browser.grid.picked = Set(ids)
        full?.grid.picked = Set(ids)
    }

    /// Repeats belong to the grid that took the press, even after Return
    /// has switched from Footage to Edit.
    private var taken: Set<UInt16> = []

    func takeFootageKey(_ key: String, code: UInt16?, held: Bool) -> Bool {
        let viewer = owner?.here == .footage ? owner?.footagePlace.card.viewer : nil
        if let code {
            // A held arrow goes on stepping. Any other key did its work on the press.
            if held {
                guard taken.contains(code) else { return false }
                _ = viewer?.take(key, held: true)
                return true
            }
            taken.remove(code)
        }
        if let code, viewer?.take(key, held: false) == true { taken.insert(code); return true }
        let grid = owner?.here == .footage ? full?.grid : browser.grid
        guard grid?.take(key) == true, let code else { return false }
        taken.insert(code)
        return true
    }

    @objc func importFiles() { (NSApp.delegate as? AppDelegate)?.importMedia(nil) }

    @objc func fromCard() {
        owner?.go(to: .footage)
        owner?.footagePlace.card.firstCard()
    }

    @objc func edit() { owner?.go(to: .edit, tab: "Media") }

    private var marking: Task<Void, Never>?

    /// A fast Return can arrive before the project has caught up with O.
    func marked(_ files: [MediaAsset]) async -> [MediaAsset] {
        await marking?.value
        return files.compactMap { try? owner?.project?.asset($0.id) }
    }

    @objc func addAtPlayhead() {
        guard let owner else { return }
        let files = selected.filter { places[$0.id] != .missing }, session = owner.openSession
        // A missing file can't go in. Return, a double-click and the button ask where it is now.
        guard !files.isEmpty else {
            if let lost = selected.first { locate(lost) }
            return
        }
        let show = owner.here == .footage
        Task {
            let latest = await marked(files)
            guard let session, owner.openSession === session, !latest.isEmpty else { return }
            await owner.addAtPlayhead(latest, in: session)
            guard show, owner.here == .footage, owner.openSession === session else { return }
            edit()
            // The timeline had no room of its own until now.
            owner.timeline.reveal(owner.timeline.selection, upTo: owner.playhead)
        }
    }

    func mark(_ file: MediaAsset, fraction: Double, start: Bool) {
        guard let owner, let p = owner.project else { return }
        let rate = p.settings.frameRate, frame = rate.frameDuration, end = file.info.duration
        guard end >= frame else { owner.show("This file is shorter than one frame."); return }
        let at = Time(seconds: end.seconds * fraction).snapped(to: rate)
        let session = owner.openSession, last = marking
        marking = Task {
            await last?.value
            _ = await owner.perform(in: session) { p in
                guard let a = try? p.asset(file.id) else { return [] }
                var lo = a.marks?.start ?? .zero, hi = a.marks?.end ?? end
                if start {
                    lo = Time.min(at, end - frame)
                    if hi - lo < frame { hi = end }
                } else {
                    hi = Time.min(end, Time.max(frame, at))
                    if hi - lo < frame { lo = .zero }
                }
                if a.marks == TimeRange(start: lo, duration: hi - lo) { return [] }
                return [MarkMedia(id: a.id, from: lo, to: hi)]
            }
        }
    }

    @objc private func clearMarks() {
        let commands = selected.filter { $0.marks != nil }.map { MarkMedia(id: $0.id) }, session = owner?.openSession
        Task { _ = await owner?.perform(commands, in: session) }
    }

    func menuForSelection() -> NSMenu {
        let m = NSMenu()
        func item(_ t: String, _ a: Selector) { m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self }
        item("Add at Playhead", #selector(addAtPlayhead))
        if selected.contains(where: { $0.marks != nil }) { item("Clear Marks", #selector(clearMarks)) }
        if let cards = project?.plan, !cards.isEmpty {
            let sub = NSMenu()
            for c in cards {
                let i = sub.addItem(withTitle: c.what, action: #selector(attach(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = c.id.raw
            }
            m.addItem(withTitle: "Attach to Shot", action: nil, keyEquivalent: "").submenu = sub
        }
        if selected.contains(where: { $0.layer == nil }) {
            item("Locate Original…", #selector(relink))
            if !finderURLs.isEmpty { item("Show in Finder", #selector(reveal)) }
        }
        let inUse = used
        if selected.contains(where: { !inUse.contains($0.id) }) { item("Remove Unused Selection…", #selector(removeSelection)) }
        return m
    }

    @objc private func attach(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        let commands = selected.map { $0.attach(to: EntityID(raw)) }
        let session = owner?.openSession
        Task { _ = await owner?.perform(commands, in: session) }
    }

    @objc private func relink() {
        let files = selected.filter { $0.layer == nil }
        if let a = files.first(where: { originals[$0.id] == nil }) ?? files.first { locate(a) }
    }

    func locate(_ a: MediaAsset) {
        if let session = owner?.openSession { locate(a, in: session) }
    }

    func locate(_ a: MediaAsset, in session: EditorSession) {
        guard let owner else { return }
        let panel = NSOpenPanel()
        panel.message = "Locate \(a.name)"
        Task {
            guard await Sheets.run(panel, on: owner.window, about: owner) == .OK, let url = panel.url else { return }
            await owner.locate(a, at: url, in: session)
        }
    }

    @objc func removeUnused() { confirm(rows) }
    func canRemove(_ files: [MediaAsset]) -> Bool {
        let inUse = used
        return files.contains { !inUse.contains($0.id) }
    }

    @objc private func removeSelection() { confirm(selected) }

    func confirm(_ candidates: [MediaAsset]) {
        let inUse = used, session = owner?.openSession
        let list = candidates.filter { !inUse.contains($0.id) }
        guard !list.isEmpty else { owner?.show("Every file is in use. Nothing to remove."); return }
        let alert = NSAlert()
        alert.messageText = "Remove \(list.count) unused file\(list.count == 1 ? "" : "s") from this project?"
        alert.informativeText = "The original files stay on disk."
        let names = NSTextView.scrollableTextView()
        names.frame = NSRect(x: 0, y: 0, width: 340, height: min(200, CGFloat(list.count * 19 + 8)))
        if let text = names.documentView as? NSTextView {
            text.string = list.map(\.name).joined(separator: "\n")
            text.isEditable = false
            text.font = Theme.body
        }
        alert.accessoryView = names
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove")
        Task {
            guard await Sheets.run(alert, on: owner?.window, about: owner) == .alertSecondButtonReturn else { return }
            _ = await owner?.perform(in: session) { project in
                let now = self.used(in: project)
                if let file = list.first(where: { now.contains($0.id) }) {
                    throw EditorError.invalid("“\(file.name)” is now in use. No files were removed.")
                }
                return [RemoveMedia(ids: list.map(\.id))]
            }
        }
    }

    var finderURLs: [URL] {
        selected.compactMap { originals[$0.id].map { URL(fileURLWithPath: $0) } }
    }

    @objc private func reveal() {
        let urls = finderURLs
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}
