import AppKit
import AVFoundation
import EditorCore
import EditorKit
import MediaEngine

/// The editor window: a rail with five places, one of them shown (see `Places/`).
/// What every place shares is here: the project, the player, the timeline, the
/// panels and the tools.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let runtime: EditorRuntime
    let stage = Stage()
    lazy var shuttle = ShuttleKeys(runtime.player)
    var fullPicture: FullPicture?
    var playerView: PlayerView { stage.player }
    let timeline = TimelineView()
    let inspector = InspectorView()
    let effectsPanel = EffectsInspectorView()
    let accentPanel = AccentPanel()
    private(set) lazy var accentTab = AccentTab(native: accentPanel)
    let clipPanel = ClipInspectorView()
    let mediaPanel = MediaPoolPanel()
    let wordsPanel = TranscriptPanel()
    let planPanel = PlanPanel(.cards)
    let commentsPanel = PlanPanel(.comments)
    let planStrip = PlanStrip()
    let timelineBar = TimelineBar()
    /// The project in the window; what is dropped goes to the one that was open then.
    private(set) var openSession: EditorSession?
    /// The one the window shows: the same, once it is loaded.
    private(set) var shownSession: EditorSession?
    /// The settings of a drag as the timeline last showed them.
    private var seenTimelineSettings: UserSettings.TimelineSettings?
    #if DEBUG
    /// What `ui.dragTest` holds over the timeline.
    var held: HandDrag?
    #endif
    let rail = Rail()
    private(set) lazy var topRow = TopRow(versions: versionTabs, agent: agentPill)
    let exportButton = SoftButton(title: "Export", target: nil, action: nil)
    /// Where the place that is shown is.
    let host = NSView()
    let toast = Toast()
    var toastPlace: [NSLayoutConstraint] = []
    let welcome = Welcome()
    var palette: Palette?
    var paletteHistory: [String] = []

    private(set) lazy var planPlace = PlanPlace(self)
    private(set) lazy var footagePlace = FootagePlace(self)
    private(set) lazy var editPlace = EditPlace(self)
    private(set) lazy var colorPlace = ColorPlace(self)
    private(set) lazy var sharePlace = SharePlace(self)
    /// The place that is shown; `go(to:)` changes it.
    var here = PlaceName.edit

    private(set) lazy var historyList = HistoryList(self)
    private(set) lazy var historyPopup: Popup = Popup("History") { [unowned self] in historyList.open() }
    private(set) lazy var projectPopup: Popup = Popup("Project") { [unowned self] in ProjectPanel(self) { [weak self] in self?.projectPopup.close() } }
    private(set) lazy var agentPopup: Popup = Popup("Agent") { [unowned self] in AgentPanel(self, state: rail.foot.agent.state) { [weak self] in self?.agentPopup.close() } }
    let agents = AgentWatch()

    /// How the window was left, written a moment after it changes.
    var memory: WindowMemory { didSet { if memory != oldValue { keepSoon() } } }
    private var keeping: Timer?
    var fullScreen = false
    /// On its way to the whole screen or back.
    var filling = false
    var isWithoutLooks = false

    /// What an agent just did, with a button that takes it back.
    let agentPill = AgentPill()
    private(set) var agentRun: AgentRun?
    /// Where that agent is working while its run is in flight.
    private(set) lazy var presence = AgentPresence(owner: self)
    /// The run whose marks were closed by hand.
    private var closedRun: Int?
    /// For the self-test: what happens between a gesture and the tool it calls.
    var beforeTool: (() async -> Void)?
    /// For the self-test: each message as it is shown. Another may take its place before anyone looks.
    var onMessage: ((String) -> Void)?
    let versionTabs = VersionTabs()
    let allowBar = AllowBar()
    var loopButton: SoftButton { stage.loop }
    /// How far each layer's render is.
    var layerStates: [EntityID: LayerHost.State] = [:]
    /// Code of the project this Mac may not run yet.
    var foreignCode: [ForeignCode] = []
    var codeWindows: [EntityID: CodeWindow] = [:]
    var compareWindow: PictureWindow?
    private var projectWatch: Task<Void, Never>?
    private var focusObserver: NSKeyValueObservation?
    private var displayObserver: NSObjectProtocol?
    private(set) var canUndo = false, canRedo = false
    private(set) var undoMenuTitle = "Undo", redoMenuTitle = "Redo"
    var isExporting: Bool { exportJob != nil }
    private var keyMonitor: Any?, keyUpMonitor: Any?
    private(set) var message: (String, Date)?
    /// Something that stays wrong until it is put right, like an agent port that is taken.
    var trouble: String? { didSet { if let trouble { show(trouble) } } }

    private(set) var project: Project?
    private(set) var revision = 0

    init(runtime: EditorRuntime) {
        self.runtime = runtime
        memory = WindowMemory.read(runtime.editor.settings)
        let w = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Bombilla"
        w.minSize = Self.least
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.backgroundColor = Theme.ground
        w.appearance = NSAppearance(named: .darkAqua)
        w.collectionBehavior.insert(.fullScreenPrimary)
        if let f = memory.frame, f.count == 4, case let r = NSRect(x: f[0], y: f[1], width: f[2], height: f[3]), Self.fits(r, on: NSScreen.screens.map(\.visibleFrame)) {
            w.setFrame(r, display: false)
        } else if let screen = NSScreen.main?.visibleFrame {
            w.setFrame(Self.firstFrame(on: screen), display: false)
        }
        super.init(window: w)
        if WindowState.isIsolated(directory: runtime.editor.settings.directory) { w.isRestorable = false }
        w.delegate = self
        focusObserver = FocusRing.observe(w)
        displayObserver = Accessibility.observeDisplayOptions {
            for win in NSApp.windows { win.contentView?.needsDisplay = true; win.contentView?.allSubviews.forEach { $0.needsDisplay = true } }
        }
        layout()
        followOtherExports()
        Task { await pulse() }
        playerView.player = runtime.player.player
        playerView.overlay.owner = self
        playerView.onMenu = { [weak self] in self?.pictureMenu() }
        playerView.onDrop = { [weak self] board in
            guard let self, let project, let files = MediaPoolPanel.drop(board, in: project) else { return false }
            guard let session = openSession else { return false }
            Task { await importAndAppend(files, in: session) }
            return true
        }
        timeline.owner = self
        runtime.player.onNavigate = { [weak self] in self?.timeline.revealDestination($0) }
        runtime.player.onRebuild = { [weak self] in
            // A new picture (or new look values): an exact still is made again.
            if let self, !self.previewShown { self.stillFor = nil }
            self?.filmStill.again()
            self?.refreshStatus()
            self?.mediaPanel.lookAgain()
            self?.accentTab.skill.pictureChanged()
            // Someone else's edit took what is being dragged out of the picture.
            if let self, isWithoutLooks, let project { preview(project) }
            else { self?.showHeldAgain() }
        }
        installKeys()
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: how it was left

    private func keepSoon() {
        keeping?.invalidate()
        keeping = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.keepMemory() } }
    }

    /// At once: the window closes or the app quits.
    func keepMemory() {
        rememberFrame()
        keeping?.invalidate()
        memory.write(runtime.editor.settings)
    }

    /// With no project there is nothing to cut: a way in instead.
    func showWelcome() {
        (NSApp.delegate as? AppDelegate)?.refreshPlanKeys()
        rail.show(project: project != nil, selected: project == nil && place.needsProject ? nil : here)
        stage.hasFilm = project != nil
        if let places = host.subviews.first {
            let hide = project == nil && place.needsProject
            // Hidden with the keyboard in it, AppKit would hand that to the rail.
            if hide, !places.isHidden, (window?.firstResponder as? NSView)?.isDescendant(of: places) == true { window?.makeFirstResponder(nil) }
            places.isHidden = hide
        }
        topRow.offers = project != nil || !place.needsProject
        guard project == nil, place.needsProject else { welcome.isHidden = true; return }
        Task { [weak self] in
            // At launch the last project is on its way; do not flash.
            if self?.settled == false { try? await Task.sleep(nanoseconds: 350_000_000) }
            guard let self else { return }
            settled = true
            guard project == nil, place.needsProject else { return }
            welcome.isHidden = false
            welcome.show(runtime.editor.settings.current.recentProjects.filter { FileManager.default.fileExists(atPath: $0) })
        }
    }

    private var settled = false
    private(set) var placed = false

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        guard !placed else { return }
        // Only a window on screen has its real size.
        makeRoomForWindowButtons()
        window?.contentView?.layoutSubtreeIfNeeded()
        place.resized()
        placed = true
        window?.makeFirstResponder(nil)
        showKeys()
    }

    // MARK: following the project

    /// Follows project open and close, then every change to the open project,
    /// whoever made it (the owner here or an agent over MCP).
    func followSessions() async {
        for await ref in await runtime.editor.sessions() {
            shuttle.cancel()
            palette?.dismiss()
            fullPicture?.leave()
            projectWatch?.cancel()
            presence.reset()
            showAgentRun(nil)
            closedRun = nil
            timeline.forgetVersion()
            playerView.overlay.putBack()
            clearStills()
            look(without: false)
            openSession = ref?.session
            revision = -1
            await runtime.player.follow()
            guard let session = ref?.session else {
                (project, shownSession) = (nil, nil)
                if !place.needsProject { go(to: .edit) }
                window?.representedURL = nil
                updateUndoState(undo: nil, redo: nil)
                showPlan(nil)
                timeline.setProject(nil)
                checkCode(nil, nil)
                versionTabs.update(nil)
                for w in codeWindows.values { w.update() }
                runtime.player.setLoop(nil)
                selectionChanged()
                window?.title = "Bombilla"
                topRow.show(project: nil)
                for p in places { p.update() }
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
            if project?.media.isEmpty == true, here == .edit { editPlace.tab = "Media" }
            projectWatch = Task { [weak self] in
                for await _ in changes {
                    await self?.load(session)
                }
            }
        }
    }

    func load(_ session: EditorSession) async {
        while !Task.isCancelled, (window as? EditorWindow)?.holdsPanels == true { try? await Task.sleep(for: .milliseconds(10)) }
        let state = await session.windowState(since: revision)
        guard openSession === session, !Task.isCancelled, state.revision >= revision else { return }
        let p = state.project, prior = revision
        let run = state.run?.id == closedRun ? nil : state.run
        // Marks are places in one version of one film, and so is what is held.
        if prior < 0 || p.version != project?.version { timeline.forgetVersion() }
        let codeMayDiffer = p.media != project?.media || p.versions != project?.versions || !foreignCode.isEmpty
        let restore = project == nil && !settled && here == .edit ? memory.place : nil
        (project, shownSession) = (p, session)
        revision = state.revision
        if let restore { go(to: restore) }
        window?.title = "\(p.name) — Bombilla"
        if window?.representedURL != session.url { (NSApp.delegate as? AppDelegate)?.noteOpened(session.url) }
        window?.representedURL = session.url
        // The icon beside the title is the title bar's; ours has none.
        window?.standardWindowButton(.documentIconButton)?.isHidden = true
        topRow.show(project: p.name)
        showWelcome()
        if codeMayDiffer { checkCode(p, session.url) }
        versionTabs.update(p)
        playerView.canvas = CGSize(width: p.settings.width, height: p.settings.height)
        for w in codeWindows.values { w.update() }
        showPlan(p)
        timeline.setProject(p)
        if state.revision != prior {
            let history = state.last.flatMap { state.run == nil && $0.by == .agent && $0.op != .apply ? $0 : nil }
            presence.saw(state, since: prior, run: run)
            showAgentRun(run, history: history)
        }
        updateUndoState(undo: state.undo, redo: state.redo)
        followPastes(state.news, in: session)
        selectionChanged()
        for p in places { p.update() }
        if historyPopup.isShown { await historyList.reload() }
        refreshStatus()
    }

    private func updateUndoState(undo: EditorSession.StepSummary?, redo: EditorSession.StepSummary?) {
        canUndo = undo != nil
        canRedo = redo != nil
        undoMenuTitle = HistoryWords.actionTitle(verb: "Undo", step: undo)
        redoMenuTitle = HistoryWords.actionTitle(verb: "Redo", step: redo)
        palette?.refreshHistory()
        guard let app = NSApp.delegate as? AppDelegate else { return }
        app.refreshUndoMenuItems()
        refreshUndoTooltips(app)
    }

    private func refreshUndoTooltips(_ app: AppDelegate) {
        timelineBar.refreshTooltips(resolve: { app.tooltip($0, tool: $1, args: $2) },
                                    undo: (undoMenuTitle, project != nil && canUndo), redo: (redoMenuTitle, project != nil && canRedo))
    }

    func refreshTooltips() {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        showKeys()
        rail.foot.settings.toolTip = app.tooltip("Settings", menuAction: #selector(AppDelegate.showSettings(_:)))
        rail.foot.history.toolTip = app.tooltip("History", menuAction: #selector(AppDelegate.showHistory(_:)))
        stage.refreshTooltips(app)
        mediaPanel.refreshTooltips(app)
        editPlace.libraryButton.toolTip = app.tooltip("Media, words and comments", tool: "ui.place", args: .object(["place": .string("edit"), "library": .string("toggle")]))
        editPlace.inspectorButton.toolTip = app.tooltip("The clip's controls", tool: "ui.place", args: .object(["place": .string("edit"), "inspector": .string("toggle")]))
        planPlace.refreshTooltips(app)
        if !isExporting { exportButton.toolTip = app.tooltip("Make the finished film", menuAction: #selector(AppDelegate.exportFile(_:))) }
        welcome.new.toolTip = app.tooltip("New film", menuAction: #selector(AppDelegate.newProject(_:)))
        welcome.open.toolTip = app.tooltip("Open project", menuAction: #selector(AppDelegate.openProject(_:)))
        topRow.search.toolTip = app.tooltip("Command palette", menuAction: #selector(AppDelegate.showPalette(_:)))
        agentPill.undo.toolTip = app.tooltip("Take back everything it did in one go", tool: "history.undo", args: .object(["whole": .bool(true)]))
        refreshUndoTooltips(app)
    }

    private func showPlan(_ p: Project?) {
        let c = p?.plan.isEmpty == false ? p!.comparePlan() : PlanComparison()
        planStrip.update(p, c)
        planStrip.isHidden = c.rows.isEmpty
        planPanel.update(project: p, plan: c)
        commentsPanel.update(project: p, plan: c)
        rail.badge(.plan, c.missing.count)
    }

    func closeAgentRun() {
        closedRun = agentRun?.id
        presence.finish()
        showAgentRun(nil)
    }

    private func showAgentRun(_ run: AgentRun?, history: HistoryRecord? = nil) {
        agentRun = run
        timeline.highlight = run?.clips ?? []
        agentPill.show(run, history: history, words: history.map { historyList.words($0) })
        topRow.needsLayout = true
    }

    /// Applies commands from the window itself as one step and shows the
    /// project as it is then. False when `session` is not the open one any
    /// more, or they cannot be done; it says so.
    @discardableResult
    func perform(_ commands: [any EditorCommand], in session: EditorSession?) async -> Bool {
        guard let session else { return false }
        do {
            guard await runtime.editor.session === session else { throw EditorError.invalid("Another project is open now, so nothing was changed") }
            let done = try await byHand { try await session.apply(commands) }
            if await runtime.editor.session === session { await load(session) }
            sayStayed(done.stayed)
            return true
        } catch {
            sayFailure(commands.first.map { type(of: $0).name } ?? "", error)
            return false
        }
    }

    /// The same for commands made from the project as it is at that moment:
    /// when someone changes it in between, they are made again.
    func perform(in session: EditorSession?, _ make: (Project) throws -> [any EditorCommand]) async -> Bool {
        guard let session else { return false }
        do {
            try await edit(in: session, make)
            return true
        } catch {
            sayFailure("", error)
            return false
        }
    }

    /// The same for a caller that says itself what went wrong.
    func edit(in session: EditorSession, _ make: (Project) throws -> [any EditorCommand]) async throws {
        while await runtime.editor.session === session {
            let (revision, p) = await (session.revision, session.project)
            try session.checkFilm(p)
            let commands = try make(p)
            guard !commands.isEmpty else { return }
            do {
                let done = try await byHand { try await session.apply(commands, ifRevision: revision) }
                if await runtime.editor.session === session { await load(session) }
                sayStayed(done.stayed)
                return
            } catch let e as EditorError where e.code == .staleRevision {
                continue
            }
        }
        throw EditorError.invalid("Another project is open now, so nothing was changed")
    }

    /// Called by the timeline when the selected clips change.
    func selectionChanged() {
        let target = inspectorTarget()
        if target != lastPanelTarget, let p = project, lastPanelTarget.allSatisfy({ (try? p.locate(clip: $0)) != nil }) {
            if let editor = window?.firstResponder as? NSTextView, (editor.delegate as AnyObject?) is ScrubNumberField {
                (window as? EditorWindow)?.focusTimeline()
            }
            for panel in [inspector, effectsPanel, clipPanel] as [NSView] { PanelFocus.settle(in: panel) }
        }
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
    var clipboard: Clipboard?
    var copiedGrade: CopiedGrade?
    /// Pastes that moved the playhead, and the edit by key that runs now: the next one waits for it.
    var pastes: [Pasted] = [], turn: Task<Void, Never>?
    /// Up to where `followPastes` has looked through the history.
    var followed: (session: UUID, revision: Int)?
    /// The app's own tools (ui.*), for shortcuts and the MCP server.
    private(set) lazy var uiTools: [Tool] = {
        var all = appTools() + timelineTools() + editTools() + gradeTools() + fineTools() + [followTool(), perfTool()]
        #if DEBUG
        all += [dragTool(), handTool(), shotsTool(), travelTool()] + debugStageTools()
        #endif
        return all.map(Self.startsLooksOver)
    }()

    /// Whatever an agent does to the window, a post that is in it has to be looked at again: what
    /// the person touched before says nothing about what they see now. Around every tool of the
    /// app, so that one that is added later cannot forget it.
    private nonisolated static func startsLooksOver(_ t: Tool) -> Tool {
        guard t.name.hasPrefix("ui."), t.access != .read else { return t }
        return Tool(t.name, t.access, t.summary, t.parameters) { editor, args in
            guard EditContext.current.author.kind != .person else { return try await t.run(editor, args) }
            func over() async { await MainActor.run { (NSApp.delegate as? AppDelegate)?.posting?.changedByTool() } }
            await over()
            do {
                let r = try await t.run(editor, args)
                await over()
                return r
            } catch { await over(); throw error }
        }
    }

    /// What the color and effects panels act on: the selected clips, the active
    /// one first (see `Project.activeFirst`), or with
    /// nothing selected the footage clip under the playhead on the topmost
    /// visible picture track, so the sliders are never dead.
    func inspectorTarget() -> [EntityID] {
        guard let p = project else { return timeline.selection.sorted() }
        guard timeline.selection.isEmpty else { return p.activeFirst(timeline.selection, at: timeline.playhead) }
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

    #if DEBUG
    /// The self-test starts a job of its own here, and ends it when it wants.
    var exportStandIn: (([String: JSONValue]) async throws -> JSONValue)?
    #endif
    private var exportShown: Task<Void, Never>?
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

    /// What became of an export.
    enum ExportEnd: Equatable { case done(Exported), stopped, failed(String) }
    /// The file as the job put it there, and the cut it shows.
    struct Exported: Equatable { var file: ShownFile, digest: String }

    /// Starts an export through the export.start tool and follows the job in
    /// the status bar. `check`: what has to be as the person saw it when the export takes the cut.
    @discardableResult
    func startExport(path: String, preset: String, overwrite: Bool, reveal: Bool = true, on mac: String? = nil, draft: Bool = false, format: [String: JSONValue] = [:],
                     check: (@Sendable (Project, ExportPreset?) throws -> Void)? = nil) async -> ExportEnd {
        guard let tool = runtime.tool("export.start") else { return .failed("There is no export") }
        ownExport = true
        defer { ownExport = false }
        do {
            var args: [String: JSONValue] = ["path": .string(path), "preset": .string(preset), "overwrite": .bool(overwrite), "draft": .bool(draft)]
            if let mac { args["on"] = .string(mac) }
            args.merge(format) { own, _ in own }
            var context = EditContext.current
            context.check = check
            #if DEBUG
            let start = exportStandIn ?? { [runtime] in try await tool.call(runtime.editor, arguments: .object($0)) }
            let r = try await EditContext.$current.withValue(context) { try await start(args) }
            #else
            let r = try await EditContext.$current.withValue(context) { try await tool.call(runtime.editor, arguments: .object(args)) }
            #endif
            guard let id = r["jobId"]?.stringValue else { return .failed("The export did not start") }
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
                    let mark = info.result?["mark"]?.stringValue ?? "", digest = info.result?["renderDigest"]?.stringValue ?? ""
                    return .done(Exported(file: ShownFile(path: info.result?["path"]?.stringValue ?? path, mark: mark), digest: digest))
                case .cancelled:
                    show("Export stopped. What was finished is kept for next time")
                    return .stopped
                default:
                    if reveal { show(ShareProblem.export(info.error ?? "").remedy) }
                    NSSound.beep()
                    return .failed(info.error ?? "The export did not finish")
                }
            }
        } catch {
            let reason = ShareProblem.text(for: error)
            if reveal { show(ShareProblem.export(reason).remedy) }
            NSSound.beep()
            return .failed(reason)
        }
    }

    /// The file is made; something in it wants a look before anyone sees it.
    func warnAfterExport(_ list: [String], _ path: String) {
        show("Exported with a warning: \(list[0])")
        exportWarnings = list
        guard let window, window.isVisible else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Look at \((path as NSString).lastPathComponent) before you share it"
        a.informativeText = list.map { $0.replacingOccurrences(of: "; face_check lists them", with: "") }.joined(separator: "\n").capitalizedFirst + "."
        Task { _ = await Sheets.run(a, on: window, about: self) }
    }

    /// From the notice: where the film is. Its project is not opened for that, which would close the other one.
    /// An open question is answered first, and a later click is the one that counts.
    func showExported(_ about: [String: String]) {
        showWindow(nil)
        exportShown?.cancel()
        if window?.attachedSheet == nil { return goToExported(about) }
        exportShown = Task {
            while window?.attachedSheet != nil { do { try await Task.sleep(for: .milliseconds(150)) } catch { return } }
            goToExported(about)
        }
    }

    private func goToExported(_ about: [String: String]) {
        guard let path = about["path"] else { return }
        let file = ShownFile(path: path, mark: about["mark"] ?? ""), done = about["mark"] != nil, known = !file.mark.isEmpty
        // Without a mark it was never put in the list.
        let lies = "It is in \(file.url.deletingLastPathComponent().lastPathComponent)" + (known ? "" : ", but it couldn’t be checked")
        if let id = about["projectId"], id == project?.id.raw {
            // A draft that cannot be saved keeps its page.
            let went = go(to: .share, tab: "Export")
            if done, !known { show("\(file.name) is exported. \(lies)") }
            else if !went { show(done ? "\(file.name) is exported. It is in Share › Export" : "\(file.name) was not exported. Share › Export has more") }
            return
        }
        guard let window else { return }
        let film = about["project"].map { "“\($0)”" } ?? "another project"
        let a = NSAlert()
        a.messageText = done ? "\(file.name) is exported" : "\(file.name) was not exported"
        a.informativeText = "It is from \(film), which is not open now. " + (done ? lies + "." : "Open it to export it again.")
        if known { a.addButton(withTitle: "Show in Finder") }
        a.addButton(withTitle: "Close").keyEquivalent = "\u{1b}"
        Task {
            guard await Sheets.run(a, on: window) == .alertFirstButtonReturn, known else { return }
            sharePlace.form.use(file) { FinishedFile.reveal(file.url) }
        }
    }

    func cancelExport() {
        guard let id = exportJob else { show("No export is running"); return }
        Task { try? await runtime.jobs.cancel(id) }
    }

    // MARK: running tools

    /// Runs a tool exactly as an agent would; errors show in the status bar.
    func runTool(_ name: String, _ args: JSONValue, byHand hand: Bool = true) async {
        guard let tool = runtime.tool(name) ?? uiTools.first(where: { $0.name == name }) else { return sayFailure(name, EditorError(.notFound, "no tool \(name)")) }
        if name == "project.open" || name == "project.create" {
            if name == "project.open", let path = args["path"]?.stringValue,
               await runtime.editor.session?.url.standardizedFileURL == Editor.packageURL(path) { return }
            guard await maySwitchFilms() else { return }
        }
        let before = name == "history.undo" || name == "history.redo" ? await currentProject() : nil
        do {
            let done = try await hand ? byHand { try await tool.call(runtime.editor, arguments: args) } : tool.call(runtime.editor, arguments: args)
            sayStayed(done)
            if let before, let now = await currentProject() { sayWhere(name, from: before, to: now) }
        } catch {
            // A post that holds the window says why itself, where it stands.
            if name != "ui.place" || (NSApp.delegate as? AppDelegate)?.posting.trouble == nil { sayFailure(name, error, args) } else { NSSound.beep() }
        }
    }

    /// Tools called in `work` are meant for this project. With another one open by then they change nothing.
    func holding<T>(_ session: EditorSession, _ work: () async throws -> T) async rethrows -> T {
        var context = EditContext.current
        context.session = session
        return try await EditContext.$current.withValue(context, operation: work)
    }

    func callTool(_ name: String, in session: EditorSession, _ args: JSONValue) async -> JSONValue? {
        await holding(session) { await callTool(name, args) }
    }

    /// Runs a tool and returns its result; errors show in the status bar and give nil.
    func callTool(_ name: String, _ args: JSONValue) async -> JSONValue? {
        guard let tool = runtime.tool(name) ?? uiTools.first(where: { $0.name == name }) else { sayFailure(name, EditorError(.notFound, "no tool \(name)")); return nil }
        await beforeTool?()
        do {
            let done = try await byHand { try await tool.call(runtime.editor, arguments: args) }
            sayStayed(done)
            return done
        } catch {
            sayFailure(name, error, args)
            return nil
        }
    }

    /// Runs a key binding: fills in the playhead and the selection first.
    func runBinding(tool: String, args: JSONValue?) {
        if startFromWelcome(tool, args) { return }
        showWhatIsCut(tool, args)
        if timelineBinding(tool, args) { return }
        let filled = filled(tool, args)
        // Delete closes the gap that was clicked. A key that says more about it means the clips.
        let plain = args == .object(["ids": .string("$selection")])
        if tool == "clip.remove", plain, timeline.pickedGap != nil { return timeline.closeGap() }
        // Delete with a marked range and no clips selected removes the range.
        if tool == "clip.remove", plain, filled["ids"]?.arrayValue?.isEmpty ?? true, timeline.markedRange != nil { return cutMarked() }
        // Nothing to act on: a key that needs clips does nothing without them.
        if ["clip.remove", "clip.duplicate", "clip.nudge", "clip.copyTo", "clip.detachAudio"].contains(tool), filled["ids"]?.arrayValue?.isEmpty ?? true {
            show("Click a clip in the timeline first")
            return
        }
        if tool == "clip.remove" { return removeClips(filled, Set((filled["ids"]?.arrayValue ?? []).compactMap { $0.stringValue.map { EntityID($0) } })) }
        // A batch on a key is what the same batch is from an agent: its commands
        // follow where they say so, each by itself. Only what the app does in
        // one go is one gesture.
        start { [self] in await runTool(tool, filled, byHand: tool != "batch.apply") }
    }

    func filled(_ tool: String, _ args: JSONValue?) -> JSONValue {
        let b = Keymap.Binding("", tool, args)
        // While a seek from scrubbing is on its way, the playhead as shown;
        // otherwise the player's own time (it can move without the timeline,
        // for example by an agent's player.seek).
        let playhead = timeline.pendingSeek ?? runtime.player.currentTime
        let filled = runtime.keymap.current.arguments(for: b, playhead: playhead, selection: timeline.selection.sorted(),
                                                       selectedTracks: timeline.selectedTracks)
        // What only the window knows: the copied clips and every clip.
        func fill(_ v: JSONValue) -> JSONValue {
            switch v {
            case .string("$copied"): .array(copiedClips.map { .string($0.raw) })
            case .string("$all"): .array((project?.tracks.flatMap(\.clips).map(\.id) ?? []).map { .string($0.raw) })
            case .string("$later"): .array((project.map { Blade.later(playhead, in: $0) } ?? []).map { .string($0.raw) })
            case .object(let o): .object(o.mapValues(fill))
            default: v
            }
        }
        return fill(filled)
    }

    // MARK: keys

    /// Only these app shortcuts may reach the menus behind a covered window.
    static let appShortcuts: Set<String> = ["cmd+q", "cmd+h", "alt+cmd+h", "cmd+m"]

    private func installKeys() {
        keyUpMonitor = watchHeldKeys()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let down = event.type == .keyDown
            let key = down ? Keymap.normalize(MainWindowController.keyString(event)) : ""
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                return self.pressed(key, event)
            }
            return handled ? nil : event
        }
    }

    /// Escape: gives up the control the mouse holds. False when it holds none.
    func cancelHeld() -> Bool {
        guard let held = window?.contentView.flatMap({ PanelFocus.held(in: $0) }) else { return false }
        held.cancelDrag()
        return true
    }

    /// Runs the binding of a normalized key string; false when none.
    @discardableResult
    func handleKey(_ key: String) -> Bool {
        if here == .edit, timeline.takeOverwriteKey(key) { return true }
        guard let b = binding(key) else { return false }
        guard let tool = keyTool(b.tool)?.name else { runKey(b); return true }
        guard keyCounts(tool), tool != "ui.place" || placeAvailable(b.args) else { return false }
        // Escape: the selection first, then the marks, where they can be seen.
        if here == .edit, tool == "ui.select", b.args?["ids"] == .array([]), timeline.selection.isEmpty, timeline.pickedGap == nil { timeline.markedRange = nil }
        runKey(b)
        return true
    }

    func binding(_ key: String) -> Keymap.Binding? {
        runtime.keymap.current.binding(key: key)
    }

    /// Going to another place works while something is being typed, too.
    func isPlaceKey(_ key: String) -> Bool {
        key.contains("cmd") && binding(key)?.tool == "ui.place"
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
        parts.append(special[e.keyCode] ?? (e.characters(byApplyingModifiers: []) ?? e.charactersIgnoringModifiers ?? "").lowercased())
        return parts.joined(separator: "+")
    }

    // MARK: status

    // MARK: standard edit actions (the Edit menu, when no text field takes them)

    @objc func copy(_ sender: Any?) { edit("ui.copy", nil) }
    /// Cutting takes the clips out, so it counts only where taking out does. Held down it cuts once.
    @objc func cut(_ sender: Any?) {
        if let e = NSApp.currentEvent, e.type == .keyDown, e.isARepeat { return }
        if takesCommands(), keyCounts("clip.remove") { cutClips() }
    }
    @objc func paste(_ sender: Any?) { edit("ui.paste", nil) }
    override func selectAll(_ sender: Any?) { edit("ui.select", .object(["ids": .string("$all")])) }
    private func edit(_ tool: String, _ args: JSONValue?) { if takesCommands(), keyCounts(tool) { runBinding(tool: tool, args: args) } }

    /// Says something for a few seconds, with a button when there is something to do about it.
    func show(_ text: String, button: (String, () -> Void)? = nil) {
        message = (text, Date())
        onMessage?(text)
        toast.button = button
        refreshStatus()
    }

    func clearAttachmentHint() {
        guard message?.0 == "Attach footage first" else { return }
        message = nil
        refreshStatus()
    }

    func refreshStatus() {
        var parts: [String] = []
        if let m = message, Date().timeIntervalSince(m.1) < 6 { parts.append(m.0) }
        if project != nil, let error = runtime.player.playbackError {
            if case let BuildError.missingFile(_, path) = error {
                parts.append("Can’t find \((path as NSString).lastPathComponent). Connect its drive or choose File › Footage › Find Missing Files.")
            } else {
                parts.append("Couldn’t play this film. Check that its files open and try again.")
            }
        }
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
        stage.show(time: Self.format(t), of: "of " + Self.format(p.duration), rate: p.player.rate)
        fullPicture?.updatePicture()
        timeline.playing = p.isPlaying
        timelineBar.show(timeline.pixelsPerSecond)
        // An agent may have changed them through settings.set, also while something is held still.
        dragSettingsChanged(updating: seenTimelineSettings != timelineSettings)
        seenTimelineSettings = timelineSettings
        stage.play.playing = p.isPlaying
        // While a seek from scrubbing is on its way the player is behind.
        if timeline.pendingSeek == nil || p.isPlaying { timeline.playhead = t }
        if !p.isPlaying { accentPanel.playheadMoved(t); inspector.playheadMoved(t) }
        wordsPanel.playheadMoved(t)
        if here == .color { colorPlace.strip.moved() }
        // With nothing selected, or several, the panels follow the clip under the
        // playhead; during a scrub only where it ends.
        if !p.isPlaying, !timeline.isScrubbing, timeline.selection.count != 1, inspectorTarget() != lastPanelTarget { selectionChanged() }
        updateStill(t, playing: p.isPlaying)
        updateTransformFrame()
        timelineBar.showFollow(timelineSettings.followPlayhead)
        (timeline.scrollView as? TimelineScroll)?.follow(timeline, enabled: timelineSettings.followPlayhead)
        if let m = message, Date().timeIntervalSince(m.1) >= 6 { message = nil; refreshStatus() }
    }

    /// The row and the picture must agree even between a seek and the next player tick.
    func updateTransformFrame() {
        let t = timeline.playhead, playing = runtime.player.isPlaying
        if !playing { effectsPanel.playheadMoved(t) }
        if outlined?.0 != t || outlined?.1 != playing {
            outlined = (t, playing)
            playerView.overlay.update()
        }
    }

    /// The moment the outlines on the picture are for.
    private var outlined: (Time, Bool)?
    private var stillFor: Time?
    /// The time of the exact still on screen, if one is.
    private var stillShownAt: Time?
    private var stillTask: Task<Void, Never>?

    // MARK: live preview of a slider being dragged

    private var previewTask: Task<Void, Never>?
    private var previewPending: (project: Project, fast: Bool)?
    /// A preview lies over the player.
    var previewShown = false
    /// Counts the previews, so the end of one does not take away the next.
    private(set) var previewCount = 0
    /// Whether the player's own table may hold values the project does not have.
    private var previewedLive = false
    private var previewEnds: Task<Void, Never>?
    /// The film under the blade.
    private(set) lazy var filmStill = FilmStill(self)
    private(set) lazy var twoUp = TwoUp(self)

    enum Preview { case edge, pair }

    /// What is in the hand now shows its own picture: the end of the last one
    /// does not take it away, and what was still being made for that comes too late.
    private var pairActive = false

    func previewBegins(_ what: Preview) {
        previewEnds?.cancel()
        dropPreview()
        filmStill.stop()
        pairActive = what == .pair
        if pairActive { stopEdge() } else { twoUp.stop() }
    }

    private func stopPair() {
        pairActive = false
        twoUp.stop()
    }

    /// Shows the frame under the playhead as `p` would draw it, without
    /// changing the project: a slider being dragged. The newest change wins
    /// and only one frame is made at a time.
    ///
    /// When only slider values of existing looks, or covers, differ, they go straight
    /// into the player's table: playback picks them up at the next
    /// frame and a paused frame is drawn again. No composition is built.
    func preview(_ wanted: Project) {
        var p = playerView.overlay.staged(wanted)
        if isWithoutLooks {
            for i in p.looks.indices { p.looks[i].enabled = false }
        }
        previewCount += 1
        previewEnds?.cancel()
        filmStill.stop()
        stopEdge()
        stopPair()
        playerView.hidePair()
        var fast = false
        if let project, runtime.player.built != nil { fast = project.differsOnlyLive(from: p) }
        if fast {
            runtime.player.previewLive(p)
            previewedLive = true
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
            while let self, !Task.isCancelled, let next = self.previewPending {
                self.previewPending = nil
                let count = self.previewCount
                let t = self.runtime.player.currentTime
                let width = Int(self.playerView.bounds.width * (self.window?.backingScaleFactor ?? 2))
                let built = next.fast ? self.runtime.player.built : try? await self.runtime.media.composition(for: next.project, preview: self.runtime.player.previewMode)
                let image = if let built { try? await FrameCapture.timelineFrame(built, at: t, maxWidth: max(320, width)) } else { CGImage?.none }
                // What is wanted by now is for the one that came after it.
                if Task.isCancelled { return }
                if let image, self.previewPending != nil || self.previewCount == count {
                    self.playerView.showStill(image)
                    self.previewShown = true
                }
            }
            if !Task.isCancelled { self?.previewTask = nil }
        }
    }

    func previewThrough() async { await previewTask?.value }

    /// The clip whose edge is being trimmed, by itself and as long as its file
    /// allows, so every place its edge can go is a frame of one composition.
    private var edgeClip: Solo?
    typealias Solo = (id: EntityID, source: Time, built: BuiltComposition, lead: Time)
    private var edgeWanted: (clip: Clip, edge: TrimClip.Edge, by: Time)?
    private var edgeTask: Task<Void, Never>?

    /// Shows the frame at a clip's edge while it is trimmed: the first or last
    /// one the clip would show. The newest place wins; one frame at a time.
    func previewEdge(of c: Clip, _ edge: TrimClip.Edge, by: Time,
                     capture: @escaping @MainActor (BuiltComposition, Time, Int?) async throws -> CGImage = FrameCapture.timelineFrame) {
        guard !runtime.player.isPlaying else { return }
        guard let p = project, let a = try? p.asset(c.asset), a.info.video != nil, !a.isImage else {
            // Nothing of its own to show, so neither what the same drag showed before.
            stopPair()
            return dropPair()
        }
        previewBegins(.edge)
        edgeWanted = (c, edge, by)
        previewCount += 1
        guard edgeTask == nil else { return }
        edgeTask = Task { [weak self] in
            while !Task.isCancelled, let self, let next = self.edgeWanted {
                self.edgeWanted = nil
                if self.edgeClip?.id != next.clip.id || self.edgeClip?.source != next.clip.sourceStart {
                    let solo = await self.soloClip(next.clip)
                    if Task.isCancelled { return }
                    self.edgeClip = solo
                }
                guard let e = self.edgeClip else { self.playerView.hidePair(); continue }
                let frame = e.built.frameRate.frameDuration
                let t = next.edge == .start ? e.lead + next.by : e.lead + next.clip.duration + next.by - frame
                let width = Int(self.playerView.bounds.width * (self.window?.backingScaleFactor ?? 2))
                let image = try? await capture(e.built, Time.min(Time.max(.zero, t), e.built.duration - frame), max(320, min(width, 1280)))
                // The next request now belongs to the new drag.
                if Task.isCancelled { return }
                if let image {
                    self.playerView.showStill(image)
                    self.previewShown = true
                }
            }
            if !Task.isCancelled { self?.edgeTask = nil }
        }
    }

    func soloClip(_ c: Clip) async -> Solo? {
        guard var p = project, let (ti, _) = try? p.locate(clip: c.id), let a = try? p.asset(c.asset),
              // A still picture is the same everywhere.
              let room = a.isImage ? (start: Time.zero, end: Time.zero) : try? p.room(c),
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

    /// The drag ended, and its change was applied, refused or given up: back to
    /// the player once it has the picture of the project as it is stored.
    func endPreview() {
        // Crop mode shows its own picture until it is left.
        guard !playerView.overlay.isCropping, !isWithoutLooks else { return }
        endLivePreview()
        // The mouse is on the timeline by now: its frame stays until that ends.
        guard !showsTimelineFrame else { return }
        guard previewShown || previewTask != nil else { return }
        let count = previewCount
        previewEnds?.cancel()
        previewEnds = Task { [weak self] in
            // A frame still being made would come after this and stay.
            await self?.previewThrough()
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled, self.previewCount == count, self.previewTask == nil, !self.showsTimelineFrame else { return }
            self.uncover()
        }
    }

    /// Whether the picture is the timeline's: an edge being trimmed, or what is under the blade.
    private var showsTimelineFrame: Bool { pairActive || edgeTask != nil || edgeClip != nil || filmStill.time != nil }

    /// The edge was let go or the blade is elsewhere: the picture is the player's again, or crop mode's.
    func endTimelineFrame() {
        let was = showsTimelineFrame
        stopEdge()
        filmStill.stop()
        stopPair()
        if was, playerView.overlay.isCropping, let project { preview(project) }
        endPreview()
    }

    /// The blade shows its frame now: one asked for before must not come over it.
    func dropPreview() {
        previewTask?.cancel()
        (previewPending, previewTask) = (nil, nil)
    }

    /// Takes a preview away from over the player.
    func uncover() {
        guard previewShown else { return }
        previewShown = false
        playerView.hidePair()
        stillFor = nil
        // On a frame the player cannot show, the preview still stays
        // until the exact still is made again; elsewhere the player shows it.
        let t = runtime.player.currentTime
        if let b = runtime.player.built, b.inOrderStart(at: t) != nil || b.prerolled(at: t) != nil {
            stillShownAt = t
        } else {
            stillShownAt = nil
            playerView.showStill(nil)
        }
    }

    private func stopEdge() {
        edgeTask?.cancel()
        (edgeWanted, edgeTask, edgeClip) = (nil, nil, nil)
    }

    /// The film runs: nothing lies over it, nor comes to later, whatever was
    /// shown or on its way when it started.
    func clearStills() {
        for t in [previewEnds, stillTask] { t?.cancel() }
        dropPreview()
        stopEdge()
        filmStill.stop()
        stopPair()
        guard previewShown || stillFor != nil else { return }
        (previewShown, stillFor, stillShownAt) = (false, nil, nil)
        playerView.hidePair()
        playerView.showStill(nil)
    }

    /// Puts the project's values back into the player's table: a drag that
    /// changed nothing leaves its last ones there, and no rebuild follows to
    /// replace them. They come from the session: right after a change this
    /// window still has the project before it, which would flash.
    private func endLivePreview() {
        guard previewedLive else { return }
        let count = previewCount
        Task { [weak self] in
            guard let p = await self?.runtime.editor.session?.project, let self, self.previewCount == count else { return }
            self.previewedLive = false
            self.runtime.player.previewLive(p)
        }
    }

    /// What was held went back: the picture under the pair never changed.
    func dropPair() {
        guard playerView.showsPair else { return }
        clearStills()
        if playerView.overlay.isCropping, let project { preview(project) }
    }

    /// While paused on a frame the player cannot show exactly, shows that
    /// frame decoded in order instead (FrameCapture), until play or a move.
    private func updateStill(_ t: Time, playing: Bool) {
        if playing { return clearStills() }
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
            guard let self, !Task.isCancelled, self.stillFor == t, !self.previewShown, !self.runtime.player.isPlaying else { return }
            self.playerView.showStill(image)
            self.stillShownAt = image == nil ? nil : t
        }
    }

    /// A length to read, not to cut by: "42 s", "3 min 5 s", "1 h 12 min".
    static func short(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded())
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" + (s % 60 > 0 ? " \(s % 60) s" : "") }
        return "\(s / 3600) h" + (s / 60 % 60 > 0 ? " \(s / 60 % 60) min" : "")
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
    /// Two frames in place of the picture, over everything here.
    let pair = PairView()
    var showsPair: Bool { !pair.isHidden }

    var guide = Guide.none { didSet { needsLayout = true } }
    var showsGuide = true { didSet { if showsGuide != oldValue { needsLayout = true } } }
    /// Told when the picture may be somewhere else in this view.
    var onLayout: (() -> Void)?
    /// The size of the project's picture.
    var canvas = CGSize(width: 9, height: 16) { didSet { if canvas != oldValue { needsLayout = true; pair.canvas = canvas } } }

    /// Where the picture is in this view.
    var pictureRect: CGRect {
        guard canvas.width > 0, canvas.height > 0, bounds.width > 0 else { return .zero }
        return AVMakeRect(aspectRatio: canvas, insideRect: bounds)
    }

    private func drawGuide() {
        let r = pictureRect
        shade.isHidden = guide.ratio == nil || !showsGuide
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
        registerForDraggedTypes([.fileURL, MediaPoolPanel.fileType, MediaPoolPanel.layerType])
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        pair.frame = bounds
        pair.autoresizingMask = [.width, .height]
        addSubview(pair)
    }

    /// Asked for a right-click anywhere on the picture, its handles included.
    var onMenu: (() -> NSMenu?)?
    override func menu(for e: NSEvent) -> NSMenu? { onMenu?() }

    var onDrop: ((NSPasteboard) -> Bool)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.availableType(from: [.fileURL, MediaPoolPanel.fileType, MediaPoolPanel.layerType]) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { onDrop?(sender.draggingPasteboard) ?? false }

    /// What covers the player's own picture, if anything does.
    private(set) var stillImage: CGImage?

    func showStill(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stillImage = image
        still.contents = image
        still.isHidden = image == nil
        if image != nil { hidePair() }
        CATransaction.commit()
    }

    /// The outline of what is selected has no picture to lie on meanwhile.
    func show(pair left: (CGImage?, TwoUp.Side), _ right: (CGImage?, TwoUp.Side)) {
        pair.show([(left.0, left.1), (right.0, right.1)])
        overlay.covered = true
    }

    func hidePair() {
        pair.isHidden = true
        overlay.covered = false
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
        onLayout?()
    }
}

extension String {
    /// With a capital at the start, unless it starts with a name that has a spelling of its own: iMovie.mov, holiday.mov.
    var capitalizedFirst: String {
        let name = prefix { !$0.isWhitespace }.dropFirst()
        return name.contains(where: \.isUppercase) || name.dropLast().contains(".") ? self : prefix(1).uppercased() + dropFirst()
    }
}
