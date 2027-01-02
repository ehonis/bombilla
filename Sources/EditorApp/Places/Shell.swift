import AppKit
import EditorCore
import EditorKit
import Posting

/// The window around the places: the rail, the top row, and the way from one
/// place to another.
extension MainWindowController {
    var places: [any Place] { [planPlace, footagePlace, editPlace, colorPlace, sharePlace] }
    var place: any Place { places.first { $0.name == here }! }

    func layout() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = Theme.ground.cgColor
        stage.owner = self
        versionTabs.owner = self
        inspector.owner = self
        effectsPanel.owner = self
        accentPanel.owner = self
        accentTab.skill.owner = self
        clipPanel.owner = self
        mediaPanel.owner = self
        wordsPanel.owner = self
        planPanel.owner = self
        commentsPanel.owner = self
        planStrip.owner = self
        planStrip.isHidden = true
        timelineBar.owner = self

        allowBar.isHidden = true
        allowBar.onLook = { [weak self] in self?.askToAllow() }
        agentPill.isHidden = true
        agentPill.onUndo = { [weak self] in Task { await self?.runTool("history.undo", .object(["whole": .bool(true)])) } }
        agentPill.onClose = { [weak self] in self?.closeAgentRun() }
        agentPill.onShow = { [weak self] in
            guard let self, window?.attachedSheet == nil else { return }
            guard let clips = agentRun?.clips else { return historyPressed() }
            if presence.isLive { presence.goThere(); return }
            guard go(to: .edit) else { return }
            timeline.reveal(clips)
        }
        exportButton.look = .main
        exportButton.target = self
        exportButton.action = #selector(exportPressed)
        showExport(nil)
        topRow.project.target = self
        topRow.project.action = #selector(projectPressed)
        topRow.show(project: nil)

        rail.onPick = { [weak self] in self?.choosePlace($0) }
        rail.foot.agent.press = { [weak self] in if let self { agentPopup.toggle(at: rail.foot.agent, .maxX) } }
        (rail.foot.history.target, rail.foot.history.action) = (self, #selector(historyPressed))
        (rail.foot.settings.target, rail.foot.settings.action) = (NSApp.delegate, #selector(AppDelegate.showSettings(_:)))
        rail.foot.onJob = { [weak self] in _ = self?.go(to: $0.place, tab: $0.tab) }

        welcome.isHidden = true
        welcome.owner = self
        window?.registerForDraggedTypes([.fileURL])

        let all = NSStackView(views: [topRow, allowBar, host])
        all.orientation = .vertical
        all.spacing = 0
        all.distribution = .fill
        all.setCustomSpacing(Theme.gap, after: allowBar)
        for v in [rail, all, welcome, toast] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        for v in [host, allowBar] as [NSView] {
            v.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: content.leadingAnchor), rail.topAnchor.constraint(equalTo: content.topAnchor), rail.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            all.leadingAnchor.constraint(equalTo: rail.trailingAnchor), all.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Theme.gap),
            all.topAnchor.constraint(equalTo: content.topAnchor), all.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Theme.gap),
            topRow.widthAnchor.constraint(equalTo: all.widthAnchor),
            welcome.leadingAnchor.constraint(equalTo: host.leadingAnchor), welcome.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            welcome.topAnchor.constraint(equalTo: host.topAnchor), welcome.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            toast.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
        ])
        for p in places { p.update() }
        let saved = memory.place
        go(to: .edit)
        memory.place = saved
    }

    /// Goes to a place, and to a part of it. Everything the person was at (the
    /// project, the playhead, the selection, the marked range) stays as it is.
    /// False when a question is open over the window: what it is about stays behind it.
    @discardableResult
    func go(to name: PlaceName, tab: String? = nil) -> Bool {
        let next = places.first { $0.name == name }!
        let isThere = name == here && !host.subviews.isEmpty
        // Asked for again, a part shows again: its pane can be hidden meanwhile.
        if isThere, let tab, tab == next.tab { next.tab = tab }
        guard !isThere || (tab != nil && tab != next.tab) else { return true }
        guard window?.attachedSheet == nil, isThere || host.subviews.isEmpty || place.mayLeave() else { NSSound.beep(); return false }
        palette?.dismiss()
        if !isThere {
            // What is being typed is done with. The rail keeps the arrow keys.
            if window?.firstResponder !== rail { window?.makeFirstResponder(nil) }
            if !host.subviews.isEmpty {
                let last = place
                last.view.removeFromSuperview()
                last.didHide()
            }
            here = name
            next.willShow()
            host.cover(next.view)
            topRow.show(actions: next.actions)
            if project != nil { memory.place = name }
            showWelcome()
        }
        if let tab { next.tab = tab }
        if !isThere {
            window?.contentView?.layoutSubtreeIfNeeded()
            next.resized()
            // The grid can take Return now. Keep the person's place in the list.
            if name == .footage, window?.firstResponder !== rail, takesCommands() {
                let grid = footagePlace.card.browser.grid
                if grid.items.contains(where: { grid.picked.contains($0.id) }) { window?.makeFirstResponder(grid) }
            }
        }
        pictureChanged()
        return true
    }

    /// The film came into sight or went out of it. It never plays unseen.
    func pictureChanged() {
        if !place.showsPicture { shuttle.cancel(); fullPicture?.leave() }
        if !place.showsPicture, runtime.player.isPlaying { runtime.player.pause() }
        NSLayoutConstraint.deactivate(toastPlace)
        if !place.showsPicture, let h = place.heading, h.window != nil {
            // Never over what is read or written in a place: a post is approved by reading it.
            toastPlace = [toast.trailingAnchor.constraint(equalTo: h.trailingAnchor, constant: -20), toast.centerYAnchor.constraint(equalTo: h.words.centerYAnchor),
                          toast.leadingAnchor.constraint(greaterThanOrEqualTo: h.words.trailingAnchor, constant: 24)]
        } else if stage.player.window != nil {
            toastPlace = [toast.centerXAnchor.constraint(equalTo: stage.player.centerXAnchor), toast.bottomAnchor.constraint(equalTo: stage.player.bottomAnchor, constant: -12),
                          toast.widthAnchor.constraint(lessThanOrEqualTo: stage.player.widthAnchor, constant: -24)]
        } else { toastPlace = [] }
        NSLayoutConstraint.activate(toastPlace)
    }

    /// Whether a key or a menu item that runs this tool counts where the person is.
    func keyCounts(_ tool: String) -> Bool {
        if project == nil, tool == "history.undo" || tool == "history.redo" { return false }
        if tool == "ui.addCard" || tool == "ui.moveCard" { return here == .plan && project != nil }
        return place.takes(Keys(tool: tool))
    }

    // MARK: panels by their old names

    /// The panels as they were called when there was one column of them.
    nonisolated static let tabLabels = ["Media", "Clip", "Color", "Effects", "Accent", "Words", "Plan"]

    func showTab(_ label: String) {
        switch label {
        case "Plan": go(to: .plan)
        case "Color": go(to: .color, tab: "Grade")
        case "Accent": go(to: .color, tab: "Accent")
        default: go(to: .edit, tab: label)
        }
    }

    /// What is in front, in those names.
    var panelName: String? {
        switch here {
        case .plan: "Plan"
        case .edit: editPlace.tab
        case .color: colorPlace.tab == "Accent" ? "Accent" : "Color"
        case .footage, .share: nil
        }
    }

    /// Which files are here was looked up anew: what is said about them outside the list follows.
    func footageChecked() {
        planPanel.updateTakeAvailability()
        planPlace.updateToCut()
        footagePlace.update()
        sharePlace.form.refresh()
    }

    // MARK: buttons

    @objc func exportPressed() { go(to: .share, tab: "Export") }
    @objc func projectPressed() { projectPopup.toggle(at: topRow.project, .minY) }
    @objc func historyPressed() {
        guard project != nil else { return }
        historyPopup.toggle(at: rail.foot.history, .maxX)
    }
    @objc func toggleLibrary(_ sender: Any?) { go(to: .edit); editPlace.show(library: !editPlace.showsLibrary) }
    @objc func toggleInspector(_ sender: Any?) { go(to: .edit); editPlace.show(inspector: !editPlace.showsInspector) }

    /// The shortcuts as they are now, in the tooltips.
    func showKeys() {
        rail.tips { p in
            let b = self.runtime.keymap.current.working.first { $0.tool == "ui.place" && $0.args == .object(["place": .string(p.rawValue)]) }
            return b.map { " (\(AppDelegate.glyphs($0.key)))" } ?? ""
        }
    }

    /// The Export button fills while a film is made.
    func showExport(_ progress: Double?, _ says: String = "") {
        exportButton.progress = progress
        exportButton.title = progress.map { "Exporting \(Int($0 * 100))%" } ?? "Export"
        exportButton.toolTip = progress == nil ? (NSApp.delegate as? AppDelegate)?.tooltip("Make the finished film", menuAction: #selector(AppDelegate.exportFile(_:))) : says.capitalizedFirst
        exportButton.invalidateIntrinsicContentSize()
        sharePlace.form.show(progress, says)
    }

    /// The film without its looks while a key or the button is held, and with
    /// them again. Both let go together, whoever says so: a button that stayed
    /// down would swallow the next press.
    func look(without: Bool) {
        guard without != isWithoutLooks else { return }
        guard let p = project else { isWithoutLooks = false; inspector.hold.letGo(); inspector.hold.show(false); return }
        isWithoutLooks = without
        guard without else {
            inspector.hold.letGo()
            inspector.hold.show(false)
            // Also after a quick tap, with the picture without them still on its way:
            // the end waits for it, and leaves alone a drag that has begun by then.
            preview(p)
            let count = previewCount
            showHeldAgain()
            if previewCount == count { endPreview() }
            return
        }
        // Held by its key, the button says what the picture shows, and where to find it.
        inspector.hold.show(true)
        preview(p)
    }

    /// What is held shows once more as it is under the mouse; its own end comes.
    func showHeldAgain() {
        window?.contentView.flatMap { PanelFocus.held(in: $0) }?.showAgain()
        playerView.overlay.showAgain()
    }

    // MARK: undo made elsewhere

    /// Where what differs between the two is worked on; nil when it is nowhere in particular.
    static func whatChanged(_ a: Project, _ b: Project) -> PlaceName? {
        func bare(_ p: Project) -> [Track] {
            p.tracks.map { t in
                var t = t
                t.look = nil
                for i in t.clips.indices { (t.clips[i].look, t.clips[i].card) = (nil, nil) }
                return t
            }
        }
        if bare(a) != bare(b) || a.markers != b.markers || a.comments != b.comments || a.versions != b.versions || a.version != b.version || a.covers != b.covers || a.transcripts != b.transcripts { return .edit }
        if a.looks != b.looks || a.accent != b.accent || a.tracks.map(\.look) != b.tracks.map(\.look) || a.tracks.flatMap(\.clips).map(\.look) != b.tracks.flatMap(\.clips).map(\.look) { return .color }
        if a.plan != b.plan || a.tracks != b.tracks { return .plan }
        return a.media != b.media ? .footage : nil
    }

    /// An undo that changed something out of sight says so.
    func sayWhere(_ tool: String, from a: Project, to b: Project) {
        guard let p = Self.whatChanged(a, b), p != here else { return }
        show((tool == "history.undo" ? "Undid" : "Redid") + " a change in \(p.title)", button: ("Show", { [weak self] in _ = self?.go(to: p) }))
    }

    // MARK: the window's size

    /// How wide the pane beside a large picture is: as it was dragged, or what the window has room for.
    func sideWidth(_ kept: Double?) -> CGFloat {
        kept.map { CGFloat($0) } ?? ((window?.contentView?.bounds.width ?? 1440) >= 1280 ? 420 : 340)
    }

    /// 88% of the screen's width and 90% of its height, in the middle: the first time, and when
    /// the screen it was on is gone.
    static func firstFrame(on screen: NSRect) -> NSRect {
        let size = NSSize(width: max(least.width, (screen.width * 0.88).rounded()), height: max(least.height, (screen.height * 0.9).rounded()))
        return NSRect(x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }

    /// Whether enough of the window would be on a screen to take hold of it.
    static func fits(_ f: NSRect, on screens: [NSRect]) -> Bool {
        let top = NSRect(x: f.minX, y: f.maxY - Theme.topRow, width: f.width, height: Theme.topRow)
        return f.width >= least.width && f.height >= least.height && screens.contains { let r = $0.intersection(top); return r.width >= 240 && r.height >= Theme.topRow / 2 }
    }

    static let least = NSSize(width: 900, height: 600)

    func rememberFrame() {
        guard placed, !fullScreen, let w = window, w.isVisible, !w.isMiniaturized else { return }
        memory.frame = [w.frame.minX, w.frame.minY, w.frame.width, w.frame.height].map(Double.init)
    }

    /// Whoever lets go of the key now is not heard here.
    func windowDidResignKey(_ n: Notification) {
        shuttle.cancel()
        look(without: false)
        timeline.lookedAway()
    }
    func windowDidMove(_ n: Notification) { rememberFrame() }
    func windowDidResize(_ n: Notification) {
        place.resized()
        rememberFrame()
    }
    func windowWillEnterFullScreen(_ n: Notification) { (fullScreen, filling) = (true, true) }
    func windowDidEnterFullScreen(_ n: Notification) { filling = false }
    func windowWillExitFullScreen(_ n: Notification) { filling = true }
    /// The empty toolbar comes and goes with the menu bar there; hiding it by hand moves the
    /// window's buttons when it is back.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions o: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideToolbar, .autoHideMenuBar, .autoHideDock]
    }
    func windowDidExitFullScreen(_ n: Notification) { (fullScreen, filling) = (false, false) }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { (fullScreen, filling) = (false, false) }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { filling = false }
    func windowWillClose(_ n: Notification) { keepMemory() }

    /// Fills the screen or stops filling it, and comes back when the window has its size.
    func fill(_ on: Bool) async {
        guard on != fullScreen else { return }
        window?.toggleFullScreen(nil)
        for _ in 0..<80 where fullScreen != on || filling { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    /// Another size for a window, at the same top left corner where that fits: never less than it
    /// needs, and never more than the screen can show.
    static func sized(_ f: NSRect, width: CGFloat?, height: CGFloat?, on screen: NSRect) -> NSRect {
        let w = min(max(least.width, width ?? f.width), screen.width).rounded(.down), h = min(max(least.height, height ?? f.height), screen.height).rounded(.down)
        return NSRect(x: max(screen.minX, min(f.minX, screen.maxX - w)), y: max(screen.minY, min(f.maxY, screen.maxY) - h), width: w, height: h)
    }

    func resize(width: CGFloat?, height: CGFloat?) {
        guard let window, let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        window.setFrame(Self.sized(window.frame, width: width, height: height, on: screen), display: true)
    }

    /// An empty toolbar makes the system's own title bar as tall as the top row,
    /// which puts the window's buttons on one line with the project's name.
    func makeRoomForWindowButtons() {
        guard let window else { return }
        let bar = NSToolbar(identifier: "Top")
        bar.allowsUserCustomization = false
        window.toolbar = bar
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
    }

    // MARK: what goes on

    /// Once a second: what runs, what the agent does and how the posts are.
    func pulse() async {
        while !Task.isCancelled {
            var jobs = await runtime.jobs.list().filter { $0.state == .running }.map(Self.tile)
            let posts = (NSApp.delegate as? AppDelegate)?.posting.map { $0.poster.book.all() } ?? []
            if let j = Self.tile(posts) { jobs.append(j) }
            rail.foot.show(jobs)
            rail.badge(.share, posts.filter { $0.parts.contains { $0.state == .failed } }.count, wrong: true)
            rail.foot.agent.state = agents.state(trouble)
            if here == .share { sharePlace.count() }
            if here == .plan { await planPlace.notes.followNotes() }
            // As often as the export's own number while something runs, so the two agree.
            try? await Task.sleep(nanoseconds: jobs.isEmpty ? 1_000_000_000 : 300_000_000)
        }
    }

    /// One tile for all that is posted: how far the one that goes up is, and how many wait for it.
    static func tile(_ posts: [Post]) -> RailJob? {
        let parts = posts.flatMap { p in p.parts.filter { $0.state == .sending }.map { (p, $0) } }, up = parts.filter { !$0.1.isInLine }, waiting = parts.count - up.count
        guard let first = up.first ?? parts.first else { return nil }
        let title = first.0.title.isEmpty ? "A post" : first.0.title, part = up.isEmpty ? nil : up.compactMap(\.1.progress).reduce(0, +) / Double(up.count)
        let rest = waiting == 0 ? "" : up.isEmpty ? "\(waiting) wait" : "\(waiting) more wait\(waiting == 1 ? "s" : "")"
        return RailJob(id: "posts", word: up.isEmpty ? "Posting" : waiting > 0 ? "Upload +\(waiting)" : "Upload", part: part, message: title + (rest.isEmpty ? "" : ". \(rest)"), place: .share, tab: "Sent")
    }

    /// The tile of a job, and the place it belongs to.
    static func tile(_ j: JobCenter.Info) -> RailJob {
        let (word, place, tab): (String, PlaceName, String?) = switch j.kind {
        case "export": ("Export", .share, "Export")
        case "footage.previews": ("Previews", .footage, nil)
        case "footage.import": ("Import", .footage, nil)
        case "footage.copy": ("Copy", .footage, nil)
        case "layers": ("Layers", .edit, "Clip")
        case "hyperframes": ("Render", .edit, "Media")
        case "matte": ("Cut-out", .edit, "Effects")
        case let k where k.hasPrefix("face"): ("Faces", .edit, "Clip")
        default: ("Working", .edit, nil)
        }
        return RailJob(id: j.id, word: word, part: j.progress > 0 ? j.progress : nil, message: j.message, place: place, tab: tab)
    }
}

/// What the agents that talk to this app do, from what they ask of it.
@MainActor
final class AgentWatch {
    private var busy = 0, since = Date.distantPast, last = Date.distantPast, changed = Date.distantPast
    private var who = "An agent"

    /// `changes`: the tool it calls writes to the project.
    func note(_ name: String?, _ busy: Bool?, changes: Bool, at now: Date = Date()) {
        if let name { who = name }
        last = now
        guard let busy else { return }
        if busy, self.busy == 0 { since = now }
        self.busy = max(0, self.busy + (busy ? 1 : -1))
        if changes { changed = now }
    }

    /// Working: something it asked for takes a while, or it changed the project just now. A quick
    /// look at the project is not a run.
    func state(_ trouble: String?, now: Date = Date()) -> AgentState {
        #if DEBUG
        // A picture is asked for by an agent, which is connected then: the other two are held to be looked at.
        switch ProcessInfo.processInfo.environment["BOMBILLA_SHOW_AGENT"] {
        case "none": return .none
        case "blocked": return .blocked("Agents cannot connect: port 7337 is in use. Quit the other Bombilla, or the “bombilla serve” in a terminal, then open this one again.")
        default: break
        }
        #endif
        if let trouble { return .blocked(trouble) }
        if (busy > 0 && now.timeIntervalSince(since) > 1) || now.timeIntervalSince(changed) < 4 { return .working(who) }
        return now.timeIntervalSince(last) < 300 ? .connected(who) : .none
    }
}
