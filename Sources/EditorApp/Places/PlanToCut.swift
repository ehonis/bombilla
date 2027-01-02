import AppKit
import EditorCore
import EditorKit

/// The way from a filmed plan to the cut: one button in Plan's top row. It says how many shots
/// go in, and once all with footage are in it leads on to Edit.
@MainActor
final class PlanToCut: NSObject {
    enum State: Equatable {
        /// So many go in now.
        case add(Int)
        /// Every shot with footage is in.
        case edit
        /// Nothing can go in, and why.
        case off(String)
    }

    let button = SoftButton(title: "", target: nil, action: nil)
    private(set) var state = State.off("")
    private unowned let owner: MainWindowController
    private(set) var adding = false
    /// It is what Plan is for now, so "Add shot" beside it steps back.
    var leads: Bool { if case .off = state { return false }; return !button.isHidden }

    init(_ owner: MainWindowController) {
        self.owner = owner
        super.init()
        button.look = .main
        button.imagePosition = .imageTrailing
        (button.target, button.action) = (self, #selector(press))
    }

    static func shots(_ n: Int) -> String { "\(n) shot\(n == 1 ? "" : "s")" }

    /// Who waits for the cut: the same as long as the project is, while files come and go.
    private var filmed = FilmedShots(), inCut = false
    private weak var session: EditorSession?

    /// The project changed. `plan` is what its plan looks like now.
    func update(_ plan: PlanComparison) {
        session = owner.openSession
        filmed = owner.project?.filmedShots(in: plan) ?? FilmedShots()
        inCut = plan.rows.contains { $0.state == .inCut }
        update()
    }

    func update() {
        let places = owner.mediaPanel.places
        var here = 0, away: [String] = []
        for shot in filmed.waiting { if places[shot.asset.id] == .missing { away.append(shot.asset.name) } else { here += 1 } }
        let missing = away.isEmpty ? [] : ["\(Self.names(away)) missing"], unfit = Self.unfit(filmed.unfit)
        if here > 0 { state = .add(here) }
        else if inCut { state = .edit }
        else if !away.isEmpty { state = .off(Self.sentences(missing + ["Locate \(away.count == 1 ? "it" : "them") in Footage first"] + unfit)) }
        else if !unfit.isEmpty { state = .off(Self.sentences(unfit + ["Attach footage with a picture first"])) }
        else { state = .off("Attach footage to a shot first") }
        button.isHidden = owner.project?.plan.contains { $0.suggested == nil } != true
        button.image = nil
        switch state {
        case .add(let n):
            button.title = "Add \(Self.shots(n)) to the cut"
            button.toolTip = "Puts the first take of each at the end of the film, in the order of the plan"
                + (missing + unfit).enumerated().map { $0 == 0 ? ". Left out: \($1)" : ". \($1)" }.joined()
        case .edit:
            button.title = "Go to Edit"
            button.image = Theme.symbol("arrow.right", 12)
            button.toolTip = missing.isEmpty && unfit.isEmpty ? "Every shot with footage is in the cut"
                : Self.sentences(missing + unfit + ["The other shots with footage are in the cut"])
        case .off(let why):
            button.title = "Add shots to the cut"
            button.toolTip = why
        }
        if case .off = state { button.isEnabled = false } else { button.isEnabled = !adding }
        button.setAccessibilityLabel(button.title)
        button.invalidateIntrinsicContentSize()
    }

    private static func sentences(_ all: [String]) -> String { all.joined(separator: ". ") }

    /// "Shot 3 has footage without a picture", or how many there are.
    static func unfit(_ all: [FilmedShots.Unfit]) -> [String] {
        switch all.count {
        case 0: []
        case 1: ["Shot \(all[0].number) \(all[0].words)"]
        default: ["\(all.count) shots have no picture, or less than a frame"]
        }
    }

    /// "Summit.mov is", "Summit.mov and Ridge.mov are", "Summit.mov and 3 more are".
    static func names(_ all: [String]) -> String {
        var seen = Set<String>()
        let all = all.filter { seen.insert($0).inserted }
        switch all.count {
        case 0: return ""
        case 1: return "\(all[0]) is"
        case 2: return "\(all[0]) and \(all[1]) are"
        default: return "\(all[0]) and \(all.count - 1) more are"
        }
    }

    @objc func press() {
        guard !adding else { return }
        switch state {
        case .edit: owner.go(to: .edit)
        case .off: break
        case .add:
            // What the button said, in the project it said it of: another one may be open when its turn comes.
            guard let session else { return }
            let cards = filmed.waiting.map(\.card.id)
            adding = true
            update()
            owner.start { [self] in
                await owner.addShotsToCut(cards, in: session)
                adding = false
                update()
            }
        }
    }
}

extension PlanToCut {
    /// Why none went in, for a person. `p` is the project the shots were meant for. The message of an
    /// error is for agents and names tools, so it is never shown.
    static func words(for error: any Error, in p: Project) -> String {
        if let none = error as? ShotsToCut.NoneWait {
            let unfit = unfit(none.unfit)
            return unfit.isEmpty ? "The plan changed. None of those shots still needs adding." : sentences(["The plan changed"] + unfit) + "."
        }
        if error is CancellationError { return "Stopped. No shots were added." }
        guard let e = error as? EditorError else { return "Couldn’t add the shots. \(error.localizedDescription)" }
        if e == .otherProject { return "Another project is open now, so no shots were added." }
        return switch e.code {
        case .locked: "Main is locked. Unlock it, then add the shots."
        case .notFound: "The files of these shots are missing. Locate them in Footage."
        case .conflict, .staleRevision: "The plan kept changing, so no shots were added. Try again in a moment."
        case .io: "The project couldn’t be saved, so no shots were added. Check its disk, then try again."
        // Only an agent can take Main away, and the window has no way to add one.
        case .invalid where !p.tracks.contains { $0.kind == .main }:
            "This film has no main track, so no shots were added. Undo its removal, or ask an agent to add one."
        case .invalid: "These shots couldn’t be added, so nothing was changed. Check them in Plan, then try again."
        }
    }
}

extension MainWindowController {
    /// Plan's whole way into the cut, as `plan.addToCut` does it, then Edit with what came in.
    /// The disks are asked before its turn, so no paste waits for one.
    func addShotsToCut(_ cards: [EntityID], in session: EditorSession) async {
        do {
            _ = try await ShotsToCut.adding(in: session, cards: cards, orFewer: true) { shots in
                try await inTurn { [self] in try await put(shots, in: session) }
            }
        } catch {
            let meant = await session.project
            show(PlanToCut.words(for: session === openSession ? error : EditorError.otherProject, in: meant))
            NSSound.beep()
        }
    }

    /// Nil when other pictures would go in by now than were looked for.
    private func put(_ shots: ShotsToCut, in session: EditorSession) async throws -> ShotsToCut.Added? {
        let from = playhead
        guard let added = try await shots.add(in: runtime.editor) else { return nil }
        await load(session)
        guard session === openSession, let p = project else { return added }
        let ids = Set(added.shots.map(\.clip)), clips = p.tracks.flatMap(\.clips).filter { ids.contains($0.id) }
        if here == .plan, go(to: .edit) { reveal(added: clips) }
        goOn(after: ids, to: endOnMain(of: ids), from: from, seed: added.result.applied.first?.args["idSeed"]?.stringValue ?? "")
        let open = p.comparePlan().missing.compactMap(\.number)
        var says = ["Added \(PlanToCut.shots(added.shots.count))."]
        if !added.away.isEmpty { says.append("\(PlanToCut.names(added.away.map(\.asset.name))) missing.") }
        says += PlanToCut.unfit(added.unfit).map { $0 + "." }
        if open.count == 1 { says.append("Shot \(open[0]) is still to shoot.") } else if open.count > 1 { says.append("\(PlanToCut.shots(open.count)) are still to shoot.") }
        show(says.joined(separator: " "))
        return added
    }
}
