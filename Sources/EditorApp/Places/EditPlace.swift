import AppKit

/// Where the film is cut: the library, the picture and the inspector over the timeline.
@MainActor
final class EditPlace: Place {
    let name = PlaceName.edit
    let view: NSView
    let library: TabbedPane, inspector: TabbedPane
    let columns: Columns
    let split = GapSplitView()
    private let slot = NSView()
    private unowned let owner: MainWindowController
    let libraryButton = SoftButton(), inspectorButton = SoftButton()
    /// What was chosen while the window is too small to show it by itself.
    private var smallLibrary = false, drawerOpen = false
    /// The open drawer is folded away: crop or the mask is edited on the picture beside it.
    private var aside = false
    private var width: CGFloat = 0

    init(_ owner: MainWindowController) {
        self.owner = owner
        library = TabbedPane([("Media", owner.mediaPanel), ("Words", owner.wordsPanel), ("Comments", owner.commentsPanel)])
        inspector = TabbedPane([("Clip", owner.clipPanel), ("Effects", owner.effectsPanel)])
        columns = Columns(library, slot, inspector)

        let scroll = TimelineScroll(), timeline = owner.timeline
        owner.runtime.player.onStart = { [weak scroll] in scroll?.byHand = false }
        scroll.documentView = timeline
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.pane
        timeline.scrollView = scroll
        let lower = Pane(), rows = NSStackView(views: [owner.timelineBar, owner.planStrip, scroll])
        rows.orientation = .vertical
        rows.spacing = 0
        lower.fill(rows)
        for v in rows.arrangedSubviews { v.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        columns.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        split.isVertical = false
        split.addArrangedSubview(columns)
        split.addArrangedSubview(lower)
        // The timeline keeps its height; the picture gets what a larger window adds.
        split.setHoldingPriority(.init(251), forSubviewAt: 1)
        view = split

        let m = owner.memory
        library.tab = m.tabs["library"] ?? "Media"
        inspector.tab = m.tabs["inspector"] ?? "Clip"
        columns.asked = (m.library.map { CGFloat($0) }, m.inspector.map { CGFloat($0) })
        front = m.tabs["edit"].flatMap { [library.tab, inspector.tab].contains($0) ? $0 : nil } ?? inspector.tab
        library.onPick = { [weak self] in self?.front = $0; self?.keep() }
        inspector.onPick = { [weak self] in
            self?.owner.playerView.overlay.putBack()
            self?.front = $0
            self?.keep()
        }
        columns.onDrag = { [weak self] in self?.keep() }
        split.onMove = { [weak owner] in
            owner?.memory.timeline = Double(lower.frame.height)
        }
        owner.playerView.overlay.onMode = { [weak self] in self?.makeRoom() }
        for (b, symbol, tip, action) in [(libraryButton, "sidebar.left", "Media, words and comments", #selector(MainWindowController.toggleLibrary(_:))),
                                         (inspectorButton, "sidebar.right", "The clip's controls", #selector(MainWindowController.toggleInspector(_:)))] {
            b.image = Theme.symbol(symbol, 15, .regular, tip)
            b.look = .bare
            b.side = 30
            b.setButtonType(.pushOnPushOff)
            b.toolTip = tip
            b.target = owner
            b.action = action
        }
    }

    var actions: [NSView] { [libraryButton, inspectorButton, owner.exportButton] }
    var showsPicture: Bool { true }
    func takes(_ keys: Keys) -> Bool { true }
    var tabs: [String] { library.names + inspector.names }

    /// The part last brought in front, in either pane, by a tool or by hand.
    private var front = "Clip"
    var tab: String {
        // Of two panes the one that can be seen.
        get { library.names.contains(front) ? showsLibrary || !showsInspector ? front : inspector.tab : showsInspector || !showsLibrary ? front : library.tab }
        set {
            if library.names.contains(newValue) { library.tab = newValue; show(library: true) }
            else if inspector.names.contains(newValue) {
                if newValue != inspector.tab { owner.playerView.overlay.putBack() }
                inspector.tab = newValue
                show(inspector: true)
            }
            else { return }
            front = newValue
            keep()
        }
    }

    func willShow() {
        owner.stage.isBare = false
        slot.cover(owner.stage)
        // The window can have another size since: a pane asked for now is for the one it has.
        measure()
        makeRoom()
    }

    func didHide() {
        owner.timeline.putBack()
        owner.playerView.overlay.putBack()
    }

    func update() {
        if let s = owner.project?.settings, s.height > 0 { columns.shape = CGFloat(s.width) / CGFloat(s.height) }
        library.count(owner.project?.comments.filter { !$0.resolved }.count ?? 0, on: "Comments")
    }

    func resized() {
        measure()
        arrange()
        place()
    }

    private func measure() {
        let w = owner.window?.frame.width ?? 0
        owner.timelineBar.fit(windowWidth: w)
        // Back in a large window, a small one starts from the beginning again.
        if w >= 1080 { smallLibrary = false }
        if w >= 1000 { drawerOpen = false }
        width = w
    }

    /// The timeline's height: as it was dragged, or a part of the window that
    /// leaves the picture the larger one.
    private func place() {
        guard split.window?.isVisible == true, split.window?.inLiveResize == false || owner.memory.timeline == nil else { return }
        split.layoutSubtreeIfNeeded()
        let all = split.bounds.height, want = owner.memory.timeline.map { CGFloat($0) } ?? min(408, max(min(330, all - 280), all * 0.44))
        split.setPosition(max(260, all - Theme.gap - want), ofDividerAt: 0)
    }

    private var small: Bool { width < 1080 }
    private var tiny: Bool { width < 1000 }
    var showsLibrary: Bool { small ? smallLibrary : !owner.memory.hidesLibrary }
    var showsInspector: Bool { tiny ? drawerOpen && !aside : !owner.memory.hidesInspector }

    func show(library on: Bool) {
        if tiny && on { drawerOpen = false }
        if small { smallLibrary = on } else { owner.memory.hidesLibrary = !on }
        arrange()
    }

    func show(inspector on: Bool) {
        // Also by hand while the picture is worked on: then it stays as it is asked for.
        aside = false
        if tiny && on { smallLibrary = false }
        if tiny { drawerOpen = on } else { owner.memory.hidesInspector = !on }
        arrange()
    }

    /// The drawer makes room for the handles on the picture, and comes back after.
    private func makeRoom() {
        aside = tiny && drawerOpen && owner.playerView.overlay.mode != .transform
        arrange()
    }

    private func arrange() {
        columns.drawer = tiny
        columns.showsLeft = showsLibrary
        columns.showsRight = showsInspector
        libraryButton.state = showsLibrary ? .on : .off
        inspectorButton.state = showsInspector ? .on : .off
        // Amber is for what the person picked in the film, not for a pane.
        for b in [libraryButton, inspectorButton] { b.contentTintColor = b.state == .on ? Theme.text : Theme.quiet }
    }

    private func keep() {
        owner.memory.tabs["library"] = library.tab
        owner.memory.tabs["inspector"] = inspector.tab
        owner.memory.tabs["edit"] = front
        owner.memory.library = columns.asked.left.map { Double($0) }
        owner.memory.inspector = columns.asked.right.map { Double($0) }
    }
}
