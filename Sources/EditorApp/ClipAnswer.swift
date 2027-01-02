import AppKit
import EditorCore
import EditorKit

/// What a button of the Clip panel answers, told right under it.
struct ClipAnswer: Equatable {
    let token = UUID()
    /// The identifier of the button: the panel is built again under it while it works.
    var button: String
    /// The clips it is about; nil for one about the whole track.
    var clips: [EntityID]?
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

extension ClipInspectorView {
    /// Runs a tool for the button named `button` and says under it what comes
    /// of it. What takes longer runs as a job; the line stays with it until the end.
    /// `track`: the answer is about the whole track, not about the clip.
    func ask(_ tool: String, _ args: [String: JSONValue], from button: String, track: Bool = false, _ doing: String,
             _ words: @escaping @MainActor (JSONValue) -> String) {
        guard let owner else { return }
        let mine = ClipAnswer(button: button, clips: track ? nil : selection, picked: owner.timeline.selection, text: doing + "…")
        answer = mine
        placeAnswer()
        // The line of the newest press is the only one.
        func tell(_ text: String, busy: Bool = false, failed: Bool = false) {
            guard answer?.token == mine.token else { return }
            (answer!.text, answer!.isBusy, answer!.failed) = (text, busy, failed)
            answerLine.show(answer!)
            if !busy { NSAccessibility.post(element: answerLine, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        func working(_ part: Double) { tell(doing + (part > 0.01 ? "… \(Int(part * 100))%" : "…"), busy: true) }
        Task {
            // A tool may wait a while for its own job before it names it: how far it is shows from the start.
            let began = Date(), watch = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let job = await owner.runtime.jobs.list().last(where: { $0.kind == tool && $0.started >= began }),
                          job.state == .running, !Task.isCancelled else { continue }
                    working(job.progress)
                }
            }
            defer { watch.cancel() }
            do {
                guard let run = owner.runtime.tool(tool) else { throw EditorError.invalid("This is not possible here") }
                var r = try await run.call(owner.runtime.editor, arguments: .object(args))
                watch.cancel()
                if let id = r["jobId"]?.stringValue {
                    while true {
                        let job = try await owner.runtime.jobs.wait(id, timeout: 0.5)
                        if job.state == .running {
                            working(job.progress)
                            continue
                        }
                        guard job.state == .done else { throw EditorError.invalid(job.state == .cancelled ? "Stopped" : job.error ?? "It did not work. Try again") }
                        r = job.result ?? r
                        break
                    }
                }
                tell(words(r))
            } catch {
                tell((((error as? EditorError)?.message ?? error.localizedDescription).capitalizedFirst), failed: true)
                NSSound.beep()
            }
        }
    }

    /// The answer goes when another clip is picked. One about the whole track
    /// stays while nothing is: its cuts give the clip under the playhead a new name.
    func dropOldAnswer() {
        guard let a = answer else { return }
        let picked = owner?.timeline.selection ?? []
        if let clips = a.clips { if clips != selection { answer = nil } } else if !picked.isEmpty, picked != a.picked { answer = nil }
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
