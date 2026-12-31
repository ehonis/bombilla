import AppKit
import AVFoundation
import EditorCore
import EditorKit
import MediaEngine

/// The editor window: player on top, transport bar, timeline below.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSTabViewDelegate {
    let runtime: EditorRuntime
    let playerView = PlayerView()
    let timeline = TimelineView()
    let inspector = InspectorView()
    let effectsPanel = EffectsInspectorView()
    let accentPanel = AccentPanel()
    private(set) lazy var accentTab = AccentTab(native: accentPanel)
    let clipPanel = ClipInspectorView()
    let mediaPanel = MediaPoolPanel()
    let wordsPanel = TranscriptPanel()
    let planPanel = PlanPanel()
    let planStrip = PlanStrip()
    private let timeLabel = NSTextField(labelWithString: "")
    private let lengthLabel = NSTextField(labelWithString: "")
    private let playButton = PlayButton()
    private(set) lazy var topBar = TopBar(versions: versionTabs, agent: agentPill)
    let timelineBar = TimelineBar()
    let rail = Rail(zip(MainWindowController.tabLabels, ["film.stack", "slider.horizontal.3", "camera.filters", "wand.and.rays", "paintpalette", "text.quote", "checklist"]).map { (title: $0, symbol: $1) })
    private let toast = Toast()
    private let welcome = Welcome()
    /// What an agent just did, with a button that takes it back.
    let agentPill = AgentPill()
    private(set) var agentRun: AgentRun?
    /// The run whose marks were closed by hand.
    private var closedRun: Int?
    let versionTabs = VersionTabs()
    let allowBar = AllowBar()
    let loopButton = SoftButton()
    let guideButton = SoftPopUp(frame: .zero, pullsDown: true)
    /// How far each layer's render is.
    var layerStates: [EntityID: LayerHost.State] = [:]
    /// Code of the project this Mac may not run yet.
    var foreignCode: [ForeignCode] = []
    var codeWindows: [EntityID: CodeWindow] = [:]
    var compareWindow: PictureWindow?
    private var projectWatch: Task<Void, Never>?
    private var keyMonitor: Any?
    private(set) var message: (String, Date)?
    /// Something that stays wrong until it is put right, like an agent port that is taken.
    var trouble: String? { didSet { refreshStatus() } }

    private(set) var project: Project?
    private(set) var revision = 0

    init(runtime: EditorRuntime) {
        self.runtime = runtime
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Bombilla"
        w.minSize = NSSize(width: 960, height: 640)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.backgroundColor = Theme.ground
        w.appearance = NSAppearance(named: .darkAqua)
        // Opens centered on the screen, sized to it, every time.
        if let screen = NSScreen.main?.visibleFrame {
            let size = NSSize(width: min(1600, screen.width * 0.88), height: min(1000, screen.height * 0.9))
            w.setFrame(NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height), display: false)
        }
        super.init(window: w)
        w.delegate = self
        layout()
        followOtherExports()
        playerView.player = runtime.player.player
        playerView.overlay.owner = self
        playerView.onDrop = { [weak self] urls in Task { await self?.importAndAppend(urls) } }
        timeline.owner = self
        runtime.player.onRebuild = { [weak self] in
            // A new picture (or new look values): an exact still is made again.
            if let self, !self.previewShown { self.stillFor = nil }
            self?.refreshStatus()
            self?.mediaPanel.lookAgain()
            self?.accentTab.skill.pictureChanged()
        }
        installKeys()
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: layout

    private func layout() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = Theme.ground.cgColor

        let pictureSide = Pane(Theme.stage)
        playButton.isBordered = false
        playButton.toolTip = "Play or pause (Space)"
        playButton.target = self
        playButton.action = #selector(togglePlay)
        func transport(_ symbol: String, _ tip: String, _ tool: String, _ args: [String: JSONValue]) -> SoftButton {
            let b = SoftButton(image: Theme.symbol(symbol, 14, .semibold, tip)!, target: self, action: #selector(transportPressed(_:)))
            b.look = .bare
            b.side = 34
            b.toolTip = tip
            transportActions[ObjectIdentifier(b)] = (tool, args)
            return b
        }
        loopButton.look = .bare
        loopButton.side = 34
        loopButton.image = Theme.symbol("repeat", 14, .semibold, "Loop")
        loopButton.setButtonType(.pushOnPushOff)
        loopButton.toolTip = "Repeat the marked range, the selected clips or everything (⌘L)"
        loopButton.target = self
        loopButton.action = #selector(loopPressed)
        versionTabs.owner = self
        guideButton.toolTip = "Show what a crop keeps. Only on screen, never in the export"
        guideButton.addItem(withTitle: "")
        guideButton.item(at: 0)?.image = Theme.symbol("crop", 13, .medium, "Crop guide")
        for g in Guide.allCases { guideButton.addItem(withTitle: g.title) }
        guideButton.target = self
        guideButton.action = #selector(guidePicked)
        let controls = NSStackView(views: [
            loopButton,
            transport("backward.end.fill", "Go to the start (Home)", "player.jump", ["to": .string("start")]),
            transport("chevron.backward", "Back one frame (←)", "player.step", ["frames": .number(-1)]),
            playButton,
            transport("chevron.forward", "Forward one frame (→)", "player.step", ["frames": .number(1)]),
            transport("forward.end.fill", "Go to the end (End)", "player.jump", ["to": .string("end")]), guideButton])
        controls.spacing = 6
        controls.setCustomSpacing(12, after: playButton)
        controls.setCustomSpacing(12, after: controls.arrangedSubviews[2])
        for v in [playerView, timeLabel, lengthLabel, controls, toast] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            pictureSide.addSubview(v)
        }
        timeLabel.font = Theme.digits(17, .semibold)
        timeLabel.textColor = Theme.text
        lengthLabel.font = Theme.digits(12)
        lengthLabel.textColor = Theme.faint

        allowBar.isHidden = true
        allowBar.onLook = { [weak self] in self?.askToAllow() }
        agentPill.isHidden = true
        agentPill.onUndo = { [weak self] in Task { await self?.runTool("history.undo", .object(["whole": .bool(true)])) } }
        agentPill.onClose = { [weak self] in
            guard let self else { return }
            closedRun = agentRun?.id
            showAgentRun(nil)
        }
        agentPill.onShow = { [weak self] in
            guard let self, let clips = agentRun?.clips else { return }
            timeline.reveal(clips)
        }
        topBar.export.target = self
        topBar.export.action = #selector(exportPressed)
        topBar.export.toolTip = "Make the finished film (⌘E)"

        // The panels, one at a time; the rail at the right edge picks which.
        let side = NSTabView()
        side.tabViewType = .noTabsNoBorder
        for (label, view) in zip(Self.tabLabels, [mediaPanel as NSView, clipPanel, inspector, effectsPanel, accentTab, wordsPanel, planPanel]) {
            let item = NSTabViewItem(identifier: label)
            item.label = label
            item.view = view
            side.addTabViewItem(item)
        }
        side.delegate = self
        rail.onPick = { [weak side] i in side?.selectTabViewItem(at: i) }
        let panels = Pane()
        panels.fill(side)
        panels.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.panel).isActive = true
        inspector.owner = self
        effectsPanel.owner = self
        accentPanel.owner = self
        accentTab.skill.owner = self
        clipPanel.owner = self
        mediaPanel.owner = self
        wordsPanel.owner = self
        planPanel.owner = self
        planStrip.owner = self
        planStrip.isHidden = true
        timelineBar.owner = self
        side.selectTabViewItem(at: 2)
        sideTabs = side

        let top = GapSplitView()
        top.isVertical = true
        top.addArrangedSubview(pictureSide)
        top.addArrangedSubview(panels)
        top.setHoldingPriority(.init(260), forSubviewAt: 1)
        topSplit = top
        let upper = NSView()
        for v in [top, rail] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            upper.addSubview(v)
        }

        let scroll = NSScrollView()
        scroll.documentView = timeline
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.pane
        timeline.scrollView = scroll
        let lower = Pane(), rows = NSStackView(views: [timelineBar, planStrip, scroll])
        rows.orientation = .vertical
        rows.spacing = 0
        lower.fill(rows)

        let split = GapSplitView()
        split.isVertical = false
        split.addArrangedSubview(upper)
        split.addArrangedSubview(lower)
        // The timeline keeps its height; the picture gets what a larger window adds.
        split.setHoldingPriority(.init(251), forSubviewAt: 1)
        mainSplit = split

        let all = NSStackView(views: [topBar, allowBar, split])
        all.orientation = .vertical
        all.spacing = 0
        all.distribution = .fill
        all.setCustomSpacing(Theme.gap, after: allowBar)
        welcome.isHidden = true
        welcome.onNew = { (NSApp.delegate as? AppDelegate)?.newProject(nil) }
        welcome.onOpen = { (NSApp.delegate as? AppDelegate)?.openProject(nil) }
        welcome.onPick = { [weak self] p in Task { await self?.runTool("project.open", .object(["path": .string(p)])) } }
        for v in [all, welcome] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        let quiet = pictureSide.widthAnchor.constraint(greaterThanOrEqualToConstant: 440)
        quiet.priority = .init(490)
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: content.leadingAnchor), all.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            all.topAnchor.constraint(equalTo: content.topAnchor), all.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Theme.gap),
            welcome.leadingAnchor.constraint(equalTo: content.leadingAnchor), welcome.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            welcome.topAnchor.constraint(equalTo: content.topAnchor), welcome.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            topBar.widthAnchor.constraint(equalTo: all.widthAnchor), allowBar.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -2 * Theme.gap),
            split.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -2 * Theme.gap),

            top.leadingAnchor.constraint(equalTo: upper.leadingAnchor), top.topAnchor.constraint(equalTo: upper.topAnchor), top.bottomAnchor.constraint(equalTo: upper.bottomAnchor),
            rail.leadingAnchor.constraint(equalTo: top.trailingAnchor, constant: 4), rail.trailingAnchor.constraint(equalTo: upper.trailingAnchor, constant: 4),
            rail.topAnchor.constraint(equalTo: upper.topAnchor), rail.bottomAnchor.constraint(equalTo: upper.bottomAnchor),

            playerView.leadingAnchor.constraint(equalTo: pictureSide.leadingAnchor, constant: 14), playerView.trailingAnchor.constraint(equalTo: pictureSide.trailingAnchor, constant: -14),
            playerView.topAnchor.constraint(equalTo: pictureSide.topAnchor, constant: 14), playerView.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -10),
            playerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            controls.centerXAnchor.constraint(equalTo: pictureSide.centerXAnchor), controls.bottomAnchor.constraint(equalTo: pictureSide.bottomAnchor, constant: -10),
            controls.heightAnchor.constraint(equalToConstant: 44),
            timeLabel.leadingAnchor.constraint(equalTo: pictureSide.leadingAnchor, constant: 18), timeLabel.centerYAnchor.constraint(equalTo: controls.centerYAnchor, constant: -7),
            lengthLabel.leadingAnchor.constraint(equalTo: timeLabel.leadingAnchor), lengthLabel.topAnchor.constraint(equalTo: timeLabel.bottomAnchor, constant: -1),
            toast.centerXAnchor.constraint(equalTo: playerView.centerXAnchor), toast.bottomAnchor.constraint(equalTo: playerView.bottomAnchor, constant: -12),
            toast.widthAnchor.constraint(lessThanOrEqualTo: playerView.widthAnchor, constant: -24), toast.widthAnchor.constraint(lessThanOrEqualToConstant: 620),

            timelineBar.widthAnchor.constraint(equalTo: rows.widthAnchor), planStrip.widthAnchor.constraint(equalTo: rows.widthAnchor), scroll.widthAnchor.constraint(equalTo: rows.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150), quiet,
        ])
    }

    // MARK: the window's own buttons

    /// An empty toolbar makes the system's own title bar taller, which puts the
    /// window's buttons on the same line as the project's name.
    private func makeRoomForWindowButtons() {
        guard let window else { return }
        let bar = NSToolbar(identifier: "Top")
        bar.allowsUserCustomization = false
        window.toolbar = bar
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
    }

    func windowWillEnterFullScreen(_ n: Notification) { window?.toolbar?.isVisible = false }
    func windowDidEnterFullScreen(_ n: Notification) { topBar.fullScreen = true }
    func windowDidExitFullScreen(_ n: Notification) {
        window?.toolbar?.isVisible = true
        topBar.fullScreen = false
    }

    @objc private func exportPressed() {
        guard exportJob != nil else { (NSApp.delegate as? AppDelegate)?.exportFile(nil); return }
        let m = NSMenu()
        m.addItem(withTitle: "Stop exporting", action: #selector(stopExport), keyEquivalent: "").target = self
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: topBar.export.bounds.height + 4), in: topBar.export)
    }

    @objc private func stopExport() { cancelExport() }

    /// The Export button fills while a film is made.
    private func showExport(_ progress: Double?, _ says: String = "") {
        topBar.export.progress = progress
        topBar.export.title = progress.map { "Exporting \(Int($0 * 100))%" } ?? "Export"
        topBar.export.toolTip = progress == nil ? "Make the finished film (⌘E)" : says
        topBar.export.invalidateIntrinsicContentSize()
    }

    /// With no project there is nothing to cut: a way in instead.
    private func showWelcome() {
        guard project == nil else { welcome.isHidden = true; return }
        Task { [weak self] in
            // At launch the last project is on its way; do not flash.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, project == nil else { return }
            welcome.show(runtime.editor.settings.current.recentProjects.filter { FileManager.default.fileExists(atPath: $0) })
            welcome.isHidden = false
        }
    }

    private weak var topSplit: NSSplitView?
    private weak var mainSplit: NSSplitView?
    private var placed = false

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        // Only a window on screen has its real size.
        guard !placed, let split = mainSplit else { return }
        placed = true
        window?.contentView?.layoutSubtreeIfNeeded()
        split.setPosition(max(300, split.bounds.height - (split.bounds.height > 850 ? 408 : 366)), ofDividerAt: 0)
        if let top = topSplit { top.setPosition(top.bounds.width - Theme.panel - Theme.gap, ofDividerAt: 0) }
        makeRoomForWindowButtons()
        topBar.titleBar = (window?.frame.height ?? 0) - (window?.contentLayoutRect.height ?? 0)
    }

    @objc private func loopPressed() { runBinding(tool: "ui.loop", args: nil) }
    @objc private func guidePicked() {
        let i = guideButton.indexOfSelectedItem - 1
        if Guide.allCases.indices.contains(i) { setGuide(Guide.allCases[i]) }
    }

    // MARK: following the project

    /// Follows project open and close, then every change to the open project,
    /// whoever made it (the owner here or an agent over MCP).
    func followSessions() async {
        for await ref in await runtime.editor.sessions() {
            projectWatch?.cancel()
            await runtime.player.follow()
            guard let session = ref?.session else {
                project = nil
                showPlan(nil)
                timeline.setProject(nil)
                closedRun = nil
                showAgentRun(nil)
                checkCode(nil, nil)
                versionTabs.update(nil)
                for w in codeWindows.values { w.update() }
                runtime.player.setLoop(nil)
                selectionChanged()
                window?.title = "Bombilla"
                topBar.name.stringValue = ""
                refreshStatus()
                showWelcome()
                continue
            }
            // Subscribe before loading, so an edit made in between (an agent
            // that creates a project and edits it at once) is not missed.
            let changes = await session.changes()
            await load(session)
            timeline.zoomToFit()
            // Nothing to work on yet: start with the footage.
            if project?.media.isEmpty == true { showTab("Media") }
            projectWatch = Task { [weak self] in
                for await _ in changes {
                    await self?.load(session)
                }
            }
        }
    }

    func load(_ session: EditorSession) async {
        let (p, rev, run) = await (session.project, session.revision, session.agentRun())
        let codeMayDiffer = p.media != project?.media || p.versions != project?.versions || !foreignCode.isEmpty
        project = p
        revision = rev
        window?.title = "\(p.name) — Bombilla"
        window?.representedURL = session.url
        // The icon beside the title is the title bar's; ours has none.
        window?.standardWindowButton(.documentIconButton)?.isHidden = true
        topBar.name.stringValue = p.name
        welcome.isHidden = true
        if codeMayDiffer { checkCode(p, session.url) }
        versionTabs.update(p)
        playerView.canvas = CGSize(width: p.settings.width, height: p.settings.height)
        for w in codeWindows.values { w.update() }
        showPlan(p)
        timeline.setProject(p)
        showAgentRun(run?.id == closedRun ? nil : run)
        selectionChanged()
        refreshStatus()
    }

    private func showPlan(_ p: Project?) {
        let c = p?.plan.isEmpty == false ? p!.comparePlan() : PlanComparison()
        planStrip.update(p, c)
        planStrip.isHidden = c.rows.isEmpty
        planPanel.update(project: p, plan: c)
        rail.badge(Self.tabLabels.count - 1, c.missing.count)
    }

    private func showAgentRun(_ run: AgentRun?) {
        agentRun = run
        timeline.highlight = run?.clips ?? []
        agentPill.show(run)
    }

    /// Applies a command from the window itself and shows the project as it is then.
    func perform(_ command: any EditorCommand) async {
        guard let session = await runtime.editor.session else { return }
        do {
            try await session.apply([command])
            await load(session)
        } catch {
            show("\(command.name): \(error)")
            NSSound.beep()
        }
    }

    /// Called by the timeline when the selected clips change.
    func selectionChanged() {
        let target = inspectorTarget()
        lastPanelTarget = target
        inspector.update(project: project, selection: target)
        effectsPanel.update(project: project, selection: target)
        playerView.overlay.update()
        clipPanel.update(project: project, selection: target)
        accentTab.update(project: project)
        mediaPanel.update(project: project)
        wordsPanel.update(project: project)
    }

    private(set) var lastPanelTarget: [EntityID] = []
    /// The right-hand tabs, in order.
    nonisolated static let tabLabels = ["Media", "Clip", "Color", "Effects", "Accent", "Words", "Plan"]
    private(set) weak var sideTabs: NSTabView?

    func tabView(_ v: NSTabView, didSelect item: NSTabViewItem?) {
        rail.selected = item.map { v.indexOfTabViewItem($0) } ?? -1
    }

    /// Brings a right-hand tab to the front by its label.
    func showTab(_ label: String) {
        guard let tabs = sideTabs, let i = tabs.tabViewItems.firstIndex(where: { ($0.identifier as? String) == label }) else { return }
        tabs.selectTabViewItem(at: i)
    }
    /// Clips copied with Cmd+C, pasted with Cmd+V.
    var copiedClips: [EntityID] = []
    /// The app's own tools (ui.*), for shortcuts and the MCP server.
    private(set) lazy var uiTools: [Tool] = appTools() + [perfTool()]

    /// What the color and effects panels act on: the selected clips, or with
    /// nothing selected the footage clip under the playhead on the topmost
    /// visible picture track, so the sliders are never dead.
    private func inspectorTarget() -> [EntityID] {
        let selected = timeline.selection.sorted()
        guard selected.isEmpty, let p = project else { return selected }
        for t in p.tracks.reversed() where t.kind != .audio && !t.hidden {
            guard let i = t.clipIndex(containing: timeline.playhead) else { continue }
            let c = t.clips[i]
            if let a = try? p.asset(c.asset), a.isHyperFrames || a.layer != nil { continue }
            return [c.id]
        }
        return []
    }

    // MARK: export

    private var exportJob: String?
    private(set) var exportWarnings: [String] = []

    /// True while an export the person started is followed below.
    private var ownExport = false

    /// An export an agent started fills the Export button too, and can be
    /// stopped from it.
    private func followOtherExports() {
        Task { [weak self] in
            while let self {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !ownExport, let job = await runtime.jobs.list().last(where: { $0.kind == "export" && $0.state == .running }), !ownExport else { continue }
                exportJob = job.id
                while let now = try? await runtime.jobs.info(job.id), now.state == .running {
                    showExport(now.progress, now.message)
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
                if exportJob == job.id { exportJob = nil; showExport(nil) }
                if (try? await runtime.jobs.info(job.id))?.state == .done { show("Your agent exported the film") }
            }
        }
    }

    /// Starts an export through the export.start tool and follows the job in
    /// the status bar.
    /// Whether the file was finished.
    @discardableResult
    func startExport(path: String, preset: String, overwrite: Bool, reveal: Bool = true, on mac: String? = nil, draft: Bool = false) async -> Bool {
        guard let tool = runtime.tool("export.start") else { return false }
        ownExport = true
        defer { ownExport = false }
        do {
            var args: [String: JSONValue] = ["path": .string(path), "preset": .string(preset), "overwrite": .bool(overwrite), "draft": .bool(draft)]
            if let mac { args["on"] = .string(mac) }
            let r = try await tool.call(runtime.editor, arguments: .object(args))
            guard let id = r["jobId"]?.stringValue else { return false }
            exportJob = id
            while true {
                let info = try await runtime.jobs.info(id)
                if info.state == .running {
                    showExport(info.progress, info.message)
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    continue
                }
                exportJob = nil
                showExport(nil)
                switch info.state {
                case .done:
                    let rendered = info.result?["rendered"]?.doubleValue ?? 0, reused = info.result?["reused"]?.doubleValue ?? 0
                    let secs = info.result?["totalSeconds"]?.doubleValue ?? 0
                    show("Exported \((path as NSString).lastPathComponent) in \(Int(secs.rounded())) s" + (reused > 0 ? ". \(Int(reused)) of \(Int(rendered + reused)) parts had not changed" : ""))
                    if let w = info.result?["warnings"]?.arrayValue?.compactMap(\.stringValue), !w.isEmpty { warnAfterExport(w, path) }
                    if reveal { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                case .cancelled: show("Export stopped. What was finished is kept for next time")
                default: show("Export failed: \(info.error ?? "")"); NSSound.beep()
                }
                return info.state == .done
            }
        } catch {
            show("export: \(error)")
            NSSound.beep()
            return false
        }
    }

    /// The file is made; something in it wants a look before anyone sees it.
    private func warnAfterExport(_ list: [String], _ path: String) {
        show("Exported with a warning: \(list[0])")
        exportWarnings = list
        guard let window, window.isVisible else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Look at \((path as NSString).lastPathComponent) before you share it"
        a.informativeText = list.map { $0.replacingOccurrences(of: "; face_check lists them", with: "") }.joined(separator: "\n").capitalizedFirst + "."
        a.beginSheetModal(for: window)
    }

    func cancelExport() {
        guard let id = exportJob else { show("no export is running"); return }
        Task { try? await runtime.jobs.cancel(id) }
    }

    // MARK: running tools

    /// Runs a tool exactly as an agent would; errors show in the status bar.
    func runTool(_ name: String, _ args: JSONValue) async {
        guard let tool = runtime.tool(name) ?? uiTools.first(where: { $0.name == name }) else { show("no tool \(name)"); return }
        do {
            _ = try await tool.call(runtime.editor, arguments: args)
        } catch {
            show("\(name): \(error)")
            NSSound.beep()
        }
    }

    /// Runs a tool and returns its result; errors show in the status bar and give nil.
    func callTool(_ name: String, _ args: JSONValue) async -> JSONValue? {
        guard let tool = runtime.tool(name) ?? uiTools.first(where: { $0.name == name }) else { show("no tool \(name)"); return nil }
        do {
            return try await tool.call(runtime.editor, arguments: args)
        } catch {
            show("\(name): \(error)")
            NSSound.beep()
            return nil
        }
    }

    /// Runs a key binding: fills in the playhead and the selection first.
    func runBinding(tool: String, args: JSONValue?) {
        let b = Keymap.Binding("", tool, args)
        // While a seek from scrubbing is on its way, the playhead as shown;
        // otherwise the player's own time (it can move without the timeline,
        // for example by an agent's player.seek).
        let playhead = timeline.pendingSeek ?? runtime.player.currentTime
        var filled = runtime.keymap.current.arguments(for: b, playhead: playhead, selection: timeline.selection.sorted(),
                                                       selectedTracks: timeline.selectedTracks)
        // What only the window knows: the copied clips and every clip.
        func fill(_ v: JSONValue) -> JSONValue {
            switch v {
            case .string("$copied"): .array(copiedClips.map { .string($0.raw) })
            case .string("$all"): .array((project?.tracks.flatMap(\.clips).map(\.id) ?? []).map { .string($0.raw) })
            case .object(let o): .object(o.mapValues(fill))
            default: v
            }
        }
        filled = fill(filled)
        // Delete with a marked range and no clips selected removes the range.
        if tool == "clip.remove", filled["ids"]?.arrayValue?.isEmpty ?? true, timeline.markedRange != nil {
            Task { await runTool("ui.deleteRange", .object([:])) }
            return
        }
        // Nothing to act on: a key that needs clips does nothing without them.
        if ["clip.remove", "clip.duplicate", "clip.nudge", "clip.copyTo", "clip.detachAudio"].contains(tool), filled["ids"]?.arrayValue?.isEmpty ?? true {
            show("select clips first")
            return
        }
        Task { await runTool(tool, filled) }
    }

    /// Imports files and puts them on the timeline, the way a person expects:
    /// footage at the end of the main track (or where it was dropped),
    /// pictures on a free overlay track and sound on a free audio track at
    /// the playhead (or where dropped). Files already in the pool are placed
    /// again. One undo step for the placing.
    func importAndAppend(_ urls: [URL], at: Time? = nil, track dropTrack: EntityID? = nil) async {
        guard let session = await runtime.editor.session else {
            show("open or create a project first")
            return
        }
        guard let r = await callTool("media.import", .object(["paths": .array(urls.map { .string($0.path) })])) else { return }
        for f in r["failed"]?.arrayValue ?? [] { show("cannot import \(f["path"]?.stringValue ?? ""): \(f["error"]?.stringValue ?? "")") }
        let p = await session.project
        var ids = (r["added"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
        ids += (r["alreadyInPool"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
        await place(ids.compactMap { try? p.asset(EntityID($0)) }, in: p, at: at, track: dropTrack)
    }

    /// Puts files and layers of the pool on the timeline.
    func place(_ assets: [MediaAsset], in p: Project, at: Time?, track dropTrack: EntityID?) async {
        let commands = Self.placement(assets, in: p, at: at, playhead: timeline.pendingSeek ?? runtime.player.currentTime, dropTrack: dropTrack)
        if !commands.isEmpty { await runTool("batch.apply", .object(["commands": .array(commands)])) }
        if at == nil { timeline.zoomToFit() }
    }

    /// clip.add (and track.add) commands that place `assets`; pure, so the
    /// self-test can check it.
    static func placement(_ assets: [MediaAsset], in p: Project, at: Time?, playhead: Time, dropTrack: EntityID?) -> [JSONValue] {
        var commands: [JSONValue] = []
        var tracks = p.tracks
        var made = 0
        // Ranges taken by clips placed in this same drop, per track.
        var taken: [EntityID: [TimeRange]] = [:]
        func free(_ t: Track, _ r: TimeRange) -> Bool {
            !t.locked && t.overlapping(r).isEmpty && !(taken[t.id] ?? []).contains { $0.start < r.end && r.start < $0.end }
        }
        func add(_ asset: MediaAsset, track: EntityID, start: Time?) {
            var a: [String: JSONValue] = ["track": .string(track.raw), "asset": .string(asset.id.raw)]
            if let start { a["start"] = .number(start.seconds) }
            commands.append(.object(["name": .string("clip.add"), "args": .object(a)]))
        }
        var cursor = at ?? playhead
        for asset in assets where !asset.isHyperFrames {
            let length = asset.isImage ? Time(seconds: MediaAsset.stillDefaultSeconds) : asset.info.duration
            let footage = asset.info.video != nil && !asset.isImage && asset.layer == nil
            let wanted: TrackKind = footage ? .main : asset.info.video != nil ? .overlay : .audio
            let range = TimeRange(start: cursor, duration: length)
            // Dropped on a track that can hold it.
            if let d = dropTrack, let t = tracks.first(where: { $0.id == d }),
               (t.kind == .audio) == (wanted == .audio), !t.locked {
                add(asset, track: t.id, start: t.kind == .main && at == nil ? nil : cursor)
                taken[t.id, default: []].append(range)
                cursor = cursor + length
                continue
            }
            // Footage: the end of the main track, or at a given time on the
            // main track when it is free there, else on a free overlay track.
            if wanted == .main, let main = tracks.first(where: { $0.kind == .main }), at == nil || free(main, range) {
                add(asset, track: main.id, start: at.map { _ in cursor })
                if at != nil { taken[main.id, default: []].append(range); cursor = cursor + length }
                continue
            }
            let kind: TrackKind = wanted == .main ? .overlay : wanted
            if let t = tracks.first(where: { $0.kind == kind && free($0, range) }) {
                add(asset, track: t.id, start: cursor)
                taken[t.id, default: []].append(range)
            } else {
                made += 1
                let id = EntityID("track_\(kind.rawValue)_\(Int(Date().timeIntervalSince1970))_\(made)")
                let name = kind == .audio ? "Audio \(tracks.filter { $0.kind == .audio }.count + 1)" : "Overlay \(tracks.filter { $0.kind == .overlay }.count + 1)"
                commands.append(.object(["name": .string("track.add"), "args": .object(["kind": .string(kind.rawValue), "id": .string(id.raw), "name": .string(name)])]))
                tracks.append(Track(id: id, kind: kind, name: name))
                add(asset, track: id, start: cursor)
                taken[id, default: []].append(range)
            }
        }
        return commands
    }

    // MARK: keys

    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors run on the main thread; only plain values cross into the actor.
            let key = Keymap.normalize(MainWindowController.keyString(event))
            let windowNumber = event.windowNumber
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, windowNumber == self.window?.windowNumber,
                      !(self.window?.firstResponder is NSText) else { return false }
                if key == "escape", self.timeline.cancelDrag() { return true }
                if key == "delete", self.window?.firstResponder === self.playerView.overlay, self.playerView.overlay.removePicked() { return true }
                return self.handleKey(key)
            }
            return handled ? nil : event
        }
    }

    /// Runs the binding of a normalized key string; false when none.
    @discardableResult
    func handleKey(_ key: String) -> Bool {
        guard let b = runtime.keymap.current.bindings.first(where: { Keymap.normalize($0.key) == Keymap.normalize(key) }) else { return false }
        runBinding(tool: b.tool, args: b.args)
        return true
    }

    nonisolated static func keyString(_ e: NSEvent) -> String {
        var parts: [String] = []
        let f = e.modifierFlags
        if f.contains(.control) { parts.append("ctrl") }
        if f.contains(.option) { parts.append("alt") }
        if f.contains(.shift) { parts.append("shift") }
        if f.contains(.command) { parts.append("cmd") }
        let special: [UInt16: String] = [49: "space", 123: "left", 124: "right", 125: "down", 126: "up",
                                         115: "home", 119: "end", 51: "delete", 117: "forwarddelete",
                                         36: "return", 76: "return", 53: "escape", 48: "tab", 116: "pageup", 121: "pagedown"]
        parts.append(special[e.keyCode] ?? (e.charactersIgnoringModifiers ?? "").lowercased())
        return parts.joined(separator: "+")
    }

    // MARK: status

    // MARK: standard edit actions (the Edit menu, when no text field takes them)

    @objc func copy(_ sender: Any?) { runBinding(tool: "ui.copy", args: nil) }
    @objc func cut(_ sender: Any?) {
        runBinding(tool: "ui.copy", args: nil)
        runBinding(tool: "clip.remove", args: .object(["ids": .string("$selection")]))
    }
    @objc func paste(_ sender: Any?) { runBinding(tool: "clip.copyTo", args: .object(["ids": .string("$copied"), "start": .string("$playhead")])) }
    override func selectAll(_ sender: Any?) { runBinding(tool: "ui.select", args: .object(["ids": .string("$all")])) }

    private var transportActions: [ObjectIdentifier: (String, [String: JSONValue])] = [:]
    @objc private func transportPressed(_ b: NSButton) {
        guard let (tool, args) = transportActions[ObjectIdentifier(b)] else { return }
        Task { await runTool(tool, .object(args)) }
    }

    @objc private func togglePlay() { Task { await runTool("player.toggle", .object([:])) } }

    func show(_ text: String) {
        message = (text, Date())
        refreshStatus()
    }

    func refreshStatus() {
        var parts: [String] = []
        if let m = message, Date().timeIntervalSince(m.1) < 6 { parts.append(m.0) }
        if let e = runtime.player.lastError { parts.append("Cannot play this: \(e)") }
        if parts.isEmpty, let trouble { parts.append(trouble) }
        toast.text = parts.joined(separator: "\n")
    }

    private func tick() {
        let p = runtime.player
        // Potential, not current, headroom: macOS raises the current one only once HDR is on screen.
        p.refreshPreviewRange(displayHDR: window?.screen.map { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 })
        let t = p.currentTime
        if (p.loop != nil) != (loopButton.state == .on) {
            loopButton.state = p.loop == nil ? .off : .on
        }
        timeline.loop = p.loop
        let time = Self.format(t), length = "of " + Self.format(p.duration)
        if timeLabel.stringValue != time { timeLabel.stringValue = time }
        if lengthLabel.stringValue != length { lengthLabel.stringValue = length }
        timeline.playing = p.isPlaying
        timelineBar.show(timeline.pixelsPerSecond)
        if p.isPlaying != playButtonShowsPause {
            playButtonShowsPause = p.isPlaying
            playButton.playing = p.isPlaying
        }
        // While a seek from scrubbing is on its way the player is behind.
        if timeline.pendingSeek == nil || p.isPlaying { timeline.playhead = t }
        if !p.isPlaying { effectsPanel.playheadMoved(t); accentPanel.playheadMoved(t) }
        wordsPanel.playheadMoved(t)
        // With nothing selected the panels follow the clip under the playhead;
        // during a scrub only where it ends.
        if !p.isPlaying, !timeline.isScrubbing, timeline.selection.isEmpty, inspectorTarget() != lastPanelTarget { selectionChanged() }
        updateStill(t, playing: p.isPlaying)
        if outlined?.0 != timeline.playhead || outlined?.1 != p.isPlaying {
            outlined = (timeline.playhead, p.isPlaying)
            playerView.overlay.update()
        }
        if p.isPlaying { timeline.keepPlayheadVisible() }
        if let m = message, Date().timeIntervalSince(m.1) >= 6 { message = nil; refreshStatus() }
    }

    private var playButtonShowsPause: Bool?
    /// The moment the outlines on the picture are for.
    private var outlined: (Time, Bool)?
    private var stillFor: Time?
    /// The time of the exact still on screen, if one is.
    private var stillShownAt: Time?
    private var stillTask: Task<Void, Never>?

    // MARK: live preview of a slider being dragged

    private var previewTask: Task<Void, Never>?
    private var previewPending: (project: Project, fast: Bool)?
    private(set) var previewShown = false

    /// Shows the frame under the playhead as `p` would draw it, without
    /// changing the project: a slider being dragged. The newest change wins
    /// and only one frame is made at a time.
    ///
    /// When only slider values of existing looks, or covers, differ, they go straight
    /// into the player's table: playback picks them up at the next
    /// frame and a paused frame is drawn again. No composition is built.
    func preview(_ p: Project) {
        var fast = false
        if let project, runtime.player.built != nil { fast = project.differsOnlyLive(from: p) }
        if fast {
            runtime.player.previewLive(p)
            // The player draws the paused frame again with the new values;
            // a still left from a slower preview would hide it. On a frame
            // the player cannot show itself (an exact still lies over it),
            // the still is made again from the same composition instead.
            if stillFor == nil {
                previewPending = nil
                if previewShown { previewShown = false; playerView.showStill(nil) }
                return
            }
        }
        guard !runtime.player.isPlaying else { return }
        previewPending = (p, fast)
        guard previewTask == nil else { return }
        previewTask = Task { [weak self] in
            while let self, let next = self.previewPending {
                self.previewPending = nil
                let t = self.runtime.player.currentTime
                let width = Int(self.playerView.bounds.width * (self.window?.backingScaleFactor ?? 2))
                let built = next.fast ? self.runtime.player.built : try? await self.runtime.media.composition(for: next.project, preview: self.runtime.player.previewMode)
                if let built,
                   let image = try? await FrameCapture.timelineFrame(built, at: t, maxWidth: max(320, width)),
                   self.previewPending != nil || self.previewTask != nil {
                    self.playerView.showStill(image)
                    self.previewShown = true
                }
            }
            self?.previewTask = nil
        }
    }

    /// The clip whose edge is being trimmed, by itself and as long as its file
    /// allows, so every place its edge can go is a frame of one composition.
    private var edgeClip: (id: EntityID, source: Time, built: BuiltComposition, lead: Time)?
    private var edgeWanted: (clip: Clip, edge: TrimClip.Edge, by: Time)?
    private var edgeTask: Task<Void, Never>?

    /// Shows the frame at a clip's edge while it is trimmed: the first or last
    /// one the clip would show. The newest place wins; one frame at a time.
    func previewEdge(of c: Clip, _ edge: TrimClip.Edge, by: Time) {
        guard let p = project, let a = try? p.asset(c.asset), a.info.video != nil, !a.isImage else { return }
        if runtime.player.isPlaying { runtime.player.pause() }
        edgeWanted = (c, edge, by)
        guard edgeTask == nil else { return }
        edgeTask = Task { [weak self] in
            while let self, let next = self.edgeWanted {
                self.edgeWanted = nil
                if self.edgeClip?.id != next.clip.id || self.edgeClip?.source != next.clip.sourceStart {
                    let solo = await self.soloClip(next.clip)
                    if Task.isCancelled { return }
                    self.edgeClip = solo
                }
                guard let e = self.edgeClip else { continue }
                let frame = e.built.frameRate.frameDuration
                let t = next.edge == .start ? e.lead + next.by : e.lead + next.clip.duration + next.by - frame
                let width = Int(self.playerView.bounds.width * (self.window?.backingScaleFactor ?? 2))
                if let image = try? await FrameCapture.timelineFrame(e.built, at: Time.min(Time.max(.zero, t), e.built.duration - frame), maxWidth: max(320, min(width, 1280))),
                   !Task.isCancelled {
                    self.playerView.showStill(image)
                    self.previewShown = true
                }
            }
            if !Task.isCancelled { self?.edgeTask = nil }
        }
    }

    private func soloClip(_ c: Clip) async -> (id: EntityID, source: Time, built: BuiltComposition, lead: Time)? {
        guard var p = project, let (ti, _) = try? p.locate(clip: c.id), let room = try? p.room(c),
              var long = try? TrimClip.trimmed(c, .start, by: .zero - room.start, in: p) else { return nil }
        long = (try? TrimClip.trimmed(long, .end, by: room.end, in: p)) ?? long
        long.start = .zero
        long.effects = []   // fades and moves belong to the edges, which are elsewhere now
        long.opacity = 1
        long.keyframes = [:]
        var t = p.tracks[ti]
        t.clips = [long]
        t.hidden = false
        p.tracks = [t]
        guard let built = try? await runtime.media.composition(for: p, preview: runtime.player.previewMode) else { return nil }
        return (c.id, c.sourceStart, built, room.start)
    }

    /// The drag ended and its change was applied: back to the player once
    /// it has the new picture.
    func endPreview() {
        previewPending = nil
        edgeWanted = nil
        edgeTask?.cancel()
        edgeTask = nil
        edgeClip = nil
        guard previewShown else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, self.previewTask == nil else { return }
            self.previewShown = false
            self.stillFor = nil
            // On a frame the player cannot show, the preview still stays
            // until the exact still is made again; elsewhere the player shows it.
            let t = self.runtime.player.currentTime
            if let b = self.runtime.player.built, b.inOrderStart(at: t) != nil || b.prerolled(at: t) != nil {
                self.stillShownAt = t
            } else {
                self.stillShownAt = nil
                self.playerView.showStill(nil)
            }
        }
    }

    /// While paused on a frame the player cannot show exactly, shows that
    /// frame decoded in order instead (FrameCapture), until play or a move.
    private func updateStill(_ t: Time, playing: Bool) {
        if playing {
            if stillFor != nil { stillFor = nil; stillShownAt = nil; stillTask?.cancel(); playerView.showStill(nil) }
            return
        }
        guard t != stillFor, !previewShown else { return }
        stillFor = t
        stillTask?.cancel()
        let exact = runtime.player.built.map { $0.inOrderStart(at: t) != nil || $0.prerolled(at: t) != nil } ?? false
        // The same frame made again (new looks) keeps its old still until the
        // new one is ready, so the player's wrong frame never flashes.
        if !exact || t != stillShownAt { playerView.showStill(nil); stillShownAt = nil }
        guard exact, let built = runtime.player.built else { return }
        let width = Int(playerView.bounds.width * (window?.backingScaleFactor ?? 2))
        stillTask = Task { [weak self] in
            let image = try? await FrameCapture.timelineFrame(built, at: t, maxWidth: width)
            guard let self, !Task.isCancelled, self.stillFor == t, !self.runtime.player.isPlaying else { return }
            self.playerView.showStill(image)
            self.stillShownAt = image == nil ? nil : t
        }
    }

    /// mm:ss.cc, with hours in front from an hour on (h:mm:ss.cc).
    static func format(_ t: Time) -> String {
        let s = max(0, t.seconds)
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60, sec = s - Double(h * 3600 + m * 60)
        return h > 0 ? String(format: "%d:%02d:%05.2f", h, m, sec) : String(format: "%02d:%05.2f", m, sec)
    }
}

/// Shows the player's picture, letterboxed: HDR on displays that have it, an
/// SDR preview on those that do not (see PlayerController.showsSDR).
final class PlayerView: NSView {
    private let playerLayer = AVPlayerLayer()
    /// A still frame shown over the player while paused where the player
    /// itself cannot show the exact frame (leading frames of open-GOP video;
    /// see DecodeStart in MediaEngine).
    private let still = CALayer()
    /// Darkens what a crop would cut off.
    private let shade = CAShapeLayer()
    let overlay = PictureOverlay()

    var guide = Guide.none { didSet { needsLayout = true } }
    /// The size of the project's picture.
    var canvas = CGSize(width: 9, height: 16) { didSet { if canvas != oldValue { needsLayout = true } } }

    /// Where the picture is in this view.
    var pictureRect: CGRect {
        guard canvas.width > 0, canvas.height > 0, bounds.width > 0 else { return .zero }
        return AVMakeRect(aspectRatio: canvas, insideRect: bounds)
    }

    private func drawGuide() {
        let r = pictureRect
        shade.isHidden = guide.ratio == nil
        guard let ratio = guide.ratio else { return }
        let keep = AVMakeRect(aspectRatio: CGSize(width: ratio, height: 1), insideRect: r)
        let path = CGMutablePath()
        path.addRect(r)
        path.addRect(keep)
        shade.path = path
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = Theme.stage.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = Theme.stage.cgColor
        layer?.addSublayer(playerLayer)
        still.contentsGravity = .resizeAspect
        still.isHidden = true
        layer?.addSublayer(still)
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(0.55).cgColor
        shade.strokeColor = NSColor.white.withAlphaComponent(0.6).cgColor
        shade.lineWidth = 1
        shade.isHidden = true
        layer?.addSublayer(shade)
        registerForDraggedTypes([.fileURL])
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
    }

    /// Files dropped on the picture: imported and placed like File › Import.
    var onDrop: (([URL]) -> Void)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, let onDrop else { return false }
        onDrop(urls)
        return true
    }

    func showStill(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        still.contents = image
        still.isHidden = image == nil
        CATransaction.commit()
    }

    convenience init() { self.init(frame: .zero) }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        still.frame = bounds
        shade.frame = bounds
        drawGuide()
        CATransaction.commit()
        overlay.update()
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
