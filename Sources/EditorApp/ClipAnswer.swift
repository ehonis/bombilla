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
}

/// A quiet line of text, with a small spinner while the answer is on its way.
@MainActor
final class AnswerLine: NSStackView {
    let label = NSTextField(wrappingLabelWithString: "")
    let spinner = NSProgressIndicator()

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.widthAnchor.constraint(equalToConstant: 12).isActive = true
        spinner.heightAnchor.constraint(equalToConstant: 12).isActive = true
        label.font = Theme.small
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setViews([spinner, label], in: .leading)
        spacing = 6
        alignment = .top
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ a: ClipAnswer) {
        label.stringValue = a.text
        label.textColor = a.failed ? Theme.wrong : Theme.quiet
        spinner.isHidden = !a.isBusy
        if a.isBusy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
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
             _ words: @escaping @MainActor (JSONValue) -> String) {
        guard let owner else { return }
        let mine = ClipAnswer(button: button, session: owner.openSession?.instanceID, about: about(scope), picked: owner.timeline.selection, text: doing + "…")
        answer = mine
        placeAnswer()
        // The line of the newest press is the only one, and only in its own project.
        func isMine() -> Bool { answer?.token == mine.token && owner.openSession?.instanceID == mine.session }
        func tell(_ text: String, busy: Bool = false, failed: Bool = false) {
            guard isMine() else { return }
            (answer!.text, answer!.isBusy, answer!.failed) = (text, busy, failed)
            answerLine.show(answer!)
            if !busy { NSAccessibility.post(element: answerLine, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        Task {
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
                var r = try await JobCenter.$onStart.withValue({ started.note($0) }) { try await run.call(owner.runtime.editor, arguments: .object(args)) }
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
                tell(words(r))
            } catch {
                watch.cancel()
                let stopped = error is CancellationError || (error as? EditorError)?.message == "cancelled"
                let beeps = isMine() && !stopped
                tell(stopped ? "Stopped." : Self.trouble(tool, error), failed: !stopped)
                if beeps { NSSound.beep() }
            }
        }
    }

    /// Why it did not work and what to do about it, in the words of the panel. A
    /// tool explains itself to agents, with the names of other tools, ids and
    /// lines of programs: none of that is for here.
    static func trouble(_ tool: String, _ error: any Error) -> String {
        let code = (error as? EditorError)?.code, again = "Check that its file is there, then try again."
        switch (tool, code) {
        case (_, .locked): return EditorError.words(of: error) + ". Unlock it first."
        case (_, .staleRevision): return "The film changed in the meantime. Try again."
        case ("face.track", .notFound): return "No face found. Use Box by hand."
        case ("face.track", .conflict): return "Every face found here is covered already. Use Box by hand for more."
        case ("face.track", .invalid): return "Faces are only looked for in footage. Use Box by hand."
        case ("face.track", _): return "The footage cannot be read. " + again
        case ("face.check", _): return "The film cannot be read. Check that its files are there, then try again."
        case ("matte.generate", .conflict): return "This cut-out is being made already."
        case ("matte.generate", .notFound), ("matte.status", .notFound): return noMasks
        case ("matte.generate", _): return "The person could not be cut out. " + again
        case ("matte.status", _): return "The cut-out cannot be read. Press Make."
        // Code that came with the project, or a render going on.
        case ("hf.render", .conflict): return "The page is rendering already, or it may not run on this Mac yet."
        case ("hf.render", _): return "The page did not render. Press Check, or ask your agent to fix it."
        case ("hf.check", .conflict): return "The page may not run on this Mac yet. Allow the project’s code first."
        case ("hf.check", _), ("hf.status", _): return "The page cannot be read. Ask your agent to look at it."
        case (_, .invalid) where tool.hasPrefix("audio."): return "There is no sound to work on. Add a clip first."
        case _ where tool.hasPrefix("audio."): return "The sound cannot be read. Check that the files are there, then try again."
        default: return "That did not work. Try again."
        }
    }

    static let noMasks = "There are no masks yet. Choose On Mac, or ask your agent to import them."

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

    /// Puts the line under the row of its button. Called after every building.
    func placeAnswer() {
        answerLine.removeFromSuperview()
        guard let a = answer, var row: NSView = content.allSubviews.first(where: { $0 is NSButton && $0.identifier?.rawValue == a.button }) else { return }
        while let s = row.superview, s !== content {
            if let column = s as? NSStackView, column.orientation == .vertical, let i = column.arrangedSubviews.firstIndex(of: row) {
                column.insertArrangedSubview(answerLine, at: i + 1)
                answerLine.show(a)
                answerLine.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
                return
            }
            row = s
        }
    }
}
