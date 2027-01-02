import AppKit
import EditorCore
import EditorKit

/// What a button of the Clip panel answers, told right under it.
struct ClipAnswer: Equatable {
    enum About: Equatable { case clips(Set<EntityID>), track(EntityID?), film }
    let token = UUID()
    /// The identifier of the button: the panel is built again under it while it works.
    var button: String
    /// The project it is about, as it was opened.
    var session: UUID?
    var about: About
    var picked: Set<EntityID>
    var text: String
    var isBusy = true
    var failed = false
    /// What a program wrote, for who wants to read it.
    var details = ""
}

/// A quiet line of text, with a small spinner while the answer is on its way
/// and Details beside it when there is more to read.
@MainActor
final class AnswerLine: NSStackView {
    let label = NSTextField(wrappingLabelWithString: "")
    let spinner = NSProgressIndicator()
    let more = SoftButton(title: "Details", target: nil, action: nil)
    private var details = ""
    /// Details opens beside the panel, not at its button: the rows are taken out
    /// and put back with every change of the film, the panel stays.
    weak var panel: NSView?
    private(set) lazy var popup = Popup("Details") { [unowned self] in Self.page(details) }

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.widthAnchor.constraint(equalToConstant: 12).isActive = true
        spinner.heightAnchor.constraint(equalToConstant: 12).isActive = true
        label.font = Theme.small
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        more.look = .bare
        more.target = self
        more.action = #selector(showDetails)
        more.setAccessibilityHelp("Shows what the checker wrote about this page")
        more.heightAnchor.constraint(equalToConstant: 18).isActive = true
        more.setContentCompressionResistancePriority(.required, for: .horizontal)
        setViews([spinner, label, more], in: .leading)
        spacing = 6
        alignment = .top
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ a: ClipAnswer) {
        label.stringValue = a.text
        label.textColor = a.failed ? Theme.wrong : Theme.quiet
        spinner.isHidden = !a.isBusy
        if a.isBusy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        details = a.details
        more.isHidden = details.isEmpty
        if details.isEmpty { popup.close() }
    }

    /// To the left: the panel is at the window's right edge.
    @objc private func showDetails() { if let panel { popup.toggle(at: panel, .minX, height(in: panel)) } }

    /// Details stays at the line's height when the line moves.
    func follow() { if popup.isShown, let panel, isDescendant(of: panel) { popup.point(at: height(in: panel)) } }

    /// The line from edge to edge of the panel, or the panel's own edge where it is scrolled out.
    private func height(in panel: NSView) -> NSRect {
        let line = panel.convert(bounds, from: self)
        return NSRect(x: 0, y: max(0, min(line.minY, panel.bounds.height - line.height)), width: panel.bounds.width, height: line.height)
    }

    /// Text as a program wrote it, to read, select and copy.
    private static func page(_ words: String) -> NSView {
        let scroll = NSTextView.scrollableTextView(), width: CGFloat = 360, font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        scroll.drawsBackground = false
        if let text = scroll.documentView as? NSTextView {
            text.string = words
            (text.isEditable, text.drawsBackground, text.textColor, text.font) = (false, false, Theme.text, font)
            text.textContainerInset = NSSize(width: 10, height: 12)
        }
        // As high as the words, up to where they scroll: 10 points and the text's own 5 at each side.
        let needs = (words as NSString).boundingRect(with: NSSize(width: width - 30, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: font]).height
        scroll.widthAnchor.constraint(equalToConstant: width).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: min(220, ceil(needs) + 26)).isActive = true
        return scroll
    }
}

/// Which job a tool started, as soon as it has.
private final class StartedJob: @unchecked Sendable {
    private let lock = NSLock()
    private var first: String?
    var id: String? { lock.withLock { first } }
    func note(_ id: String) { lock.withLock { first = first ?? id } }
}

extension ClipInspectorView {
    enum Scope { case clip, track, film }

    /// The track the buttons of Track sound act on: the one of the sound
    /// selected, else the main one.
    var soundTrack: EntityID? { track.flatMap { $0.kind == .audio ? $0.id : nil } ?? project?.tracks.first { $0.kind == .main }?.id }

    private func about(_ scope: Scope) -> ClipAnswer.About {
        switch scope {
        case .clip: .clips(Set(selection))
        case .track: .track(soundTrack)
        case .film: .film
        }
    }

    /// Runs a tool for the button named `button` and says under it what comes
    /// of it. What takes longer runs as a job; the line stays with it until the end.
    func ask(_ tool: String, _ args: [String: JSONValue], from button: String, about scope: Scope = .clip, _ doing: String,
             details: @escaping @MainActor (JSONValue) -> String = { _ in "" }, _ words: @escaping @MainActor (JSONValue) -> String) {
        guard let owner else { return }
        let mine = ClipAnswer(button: button, session: owner.openSession?.instanceID, about: about(scope), picked: owner.timeline.selection, text: doing + "…")
        answer = mine
        answerLine.popup.closeAtOnce()
        placeAnswer()
        // The line of the newest press is the only one, and only in its own project.
        func isMine() -> Bool { answer?.token == mine.token && owner.openSession?.instanceID == mine.session }
        func tell(_ text: String, busy: Bool = false, failed: Bool = false, details: String = "") {
            guard isMine() else { return }
            (answer!.text, answer!.isBusy, answer!.failed, answer!.details) = (text, busy, failed, details)
            answerLine.show(answer!)
            if !busy { NSAccessibility.post(element: answerLine, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        owner.start { [self] in
            // How far it is, from the job this press started and no other: an agent
            // may run the same tool on another clip. Until it has one, the spinner.
            let started = StartedJob(), jobs = owner.runtime.jobs, watch = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let id = started.id, let job = try? await jobs.info(id), job.state == .running, !Task.isCancelled else { continue }
                    tell(doing + (job.progress > 0.01 ? "… \(Int(job.progress * 100))%" : "…"), busy: true)
                }
            }
            defer { watch.cancel() }
            do {
                guard let run = owner.runtime.tool(tool) ?? owner.uiTools.first(where: { $0.name == tool }) else { throw EditorError.invalid("This is not possible here") }
                var r = try await owner.byHand { try await JobCenter.$onStart.withValue({ started.note($0) }) { try await run.call(owner.runtime.editor, arguments: .object(args)) } }
                if let id = r["jobId"]?.stringValue {
                    started.note(id)
                    var job = try await jobs.info(id)
                    while job.state == .running {
                        try await Task.sleep(nanoseconds: 200_000_000)
                        job = try await jobs.info(id)
                    }
                    if job.state == .cancelled { throw CancellationError() }
                    guard job.state == .done else { throw EditorError(job.code ?? .io, job.error ?? "") }
                    r = job.result ?? r
                }
                watch.cancel()
                owner.sayStayed(r)
                tell(words(r), details: details(r))
            } catch {
                watch.cancel()
                let stopped = error is CancellationError || (error as? EditorError)?.message == "cancelled"
                let beeps = isMine() && !stopped, other = await otherFilm(error)
                tell(stopped ? "Stopped." : other ?? trouble(tool, error, about: scope), failed: !stopped)
                if beeps { NSSound.beep() }
            }
        }
    }

    /// What to say when it was refused because another film is open than the one the button was pressed for.
    /// Anything else that went wrong keeps its own reason, whatever is open by then.
    private func otherFilm(_ error: any Error) async -> String? {
        guard let session = await owner?.runtime.editor.session else { return nil }
        let said = PlainWords.sentence(error)
        do { try session.checkFilm(await session.project) } catch { return PlainWords.sentence(error) == said ? said : nil }
        return nil
    }

    /// What a tool of this panel works on: footage, and what is made in the film.
    private func assets(_ scope: Scope) -> [MediaAsset] {
        guard let p = project else { return [] }
        let tracks = scope == .track ? p.tracks.filter { $0.id == soundTrack } : p.tracks
        let used = Set(scope == .clip ? [asset].compactMap { $0?.id } : tracks.flatMap { $0.clips.map(\.asset) })
        return p.media.filter { used.contains($0.id) }
    }

    /// Whether the file of one of them is neither here nor has a preview that is.
    /// What is made in the film has no file to miss.
    private func lacks(_ assets: [MediaAsset]) -> Bool {
        let package = owner?.openSession?.url
        return assets.contains { Previews.fits($0) && !FileManager.default.fileExists(atPath: $0.here(package: package).path) }
    }

    /// Why it did not work and what to do about it, in the words of the panel. A
    /// tool explains itself to agents, with the names of other tools, ids and
    /// lines of programs: none of that is for here. A cause is named only when
    /// the error's code or the project shows it, never read out of its message.
    func trouble(_ tool: String, _ error: any Error, about scope: Scope) -> String {
        let code = (error as? EditorError)?.code, imported = asset?.matte == .imported, heard = assets(scope).filter { $0.info.audio != nil }
        switch (tool, code) {
        case (_, .locked): return (owner?.plain(tool, error).text ?? PlainWords.sentence(error)) + ". Unlock it first."
        case (_, .staleRevision): return "The film changed in the meantime. Try again."
        case ("face.track", .notFound): return "No face found. Use Box by hand."
        case ("face.track", .conflict): return "Every face found here is covered already. Use Box by hand for more."
        case ("face.track", .invalid): return "Faces are only looked for in footage. Use Box by hand."
        case ("face.track", _): return lacks(assets(.clip)) ? Self.lostFile : "The faces could not be looked for. Try again, or use Box by hand."
        case ("face.check", _): return lacks(assets(.film)) ? "A file of the film is missing. Locate it in Footage, then try again." : "The film could not be checked. Try again."
        case ("matte.generate", .conflict): return "This cut-out is being made already."
        case ("matte.generate", .notFound) where imported: return Self.noMasks
        case ("matte.generate", .invalid) where imported: return Self.otherMasks
        case ("matte.generate", _): return lacks(assets(.clip)) ? Self.lostFile : "The person could not be cut out. Try again, or ask your agent to look at it."
        case ("matte.status", _): return Self.unreadMatte
        case ("hf.render", _) where !hasHyperFrames, ("hf.check", _) where !hasHyperFrames: return Self.noHyperFrames
        // Code that came with the project, or a render going on.
        case ("hf.render", .conflict): return "The page is rendering already, or it may not run on this Mac yet."
        case ("hf.render", _): return "The page did not render. Press Check, or ask your agent to fix it."
        case ("hf.check", .conflict): return "The page may not run on this Mac yet. Allow the project’s code first."
        case ("hf.check", _): return "The page could not be checked. Ask your agent to look at it."
        case ("hf.status", _): return "The page cannot be read. Ask your agent to look at it."
        case _ where tool.hasPrefix("audio."):
            if heard.isEmpty { return "There is no sound to work on. Add a clip first." }
            return lacks(heard) ? "A sound file is missing. Locate it in Footage, then try again." : "That did not work with this sound. Try again, or ask your agent to look at it."
        default: return "That did not work. Try again."
        }
    }

    private var hasHyperFrames: Bool { owner?.runtime.editor.settings.current.hyperframes.hasCommand == true }

    static let lostFile = "Its file is missing. Locate it in Footage, then try again."
    static let noMasks = "There are no masks yet. Choose On Mac, or ask your agent to import them."
    static let otherMasks = "The masks do not have the shape of the picture. Ask your agent to import ones that fit."
    static let unreadMatte = "The cut-out could not be looked at. Ask your agent to look at it."
    static let noHyperFrames = "HyperFrames is not set up on this Mac. Its command is in Settings, under HyperFrames."

    /// The answer goes with what it is about: another project, clip or track.
    /// One about the whole track or film stays while nothing is picked: its cuts
    /// give the clip under the playhead a new name.
    func dropOldAnswer() {
        guard let a = answer else { return }
        let picked = owner?.timeline.selection ?? [], other = !picked.isEmpty && picked != a.picked
        let stays = switch a.about {
        case .clips(let clips): clips == Set(selection)
        case .track(let id): id == soundTrack && !other
        case .film: !other
        }
        if !stays || a.session != owner?.openSession?.instanceID { answer = nil }
    }

    /// Puts the line under the row of its button. Called after every building;
    /// without a place for it, `rebuild` closes Details.
    func placeAnswer() {
        answerLine.removeFromSuperview()
        guard let a = answer, var row: NSView = content.allSubviews.first(where: { $0 is NSButton && $0.identifier?.rawValue == a.button }) else { return }
        while row !== content, let s = row.superview {
            if let column = s as? NSStackView, column.orientation == .vertical, let i = column.arrangedSubviews.firstIndex(of: row) {
                column.insertArrangedSubview(answerLine, at: i + 1)
                answerLine.show(a)
                // A row right in the panel, outside a section, has the panel's margins.
                answerLine.widthAnchor.constraint(equalTo: column.widthAnchor, constant: column === content ? -28 : 0).isActive = true
                return
            }
            row = s
        }
    }
}
