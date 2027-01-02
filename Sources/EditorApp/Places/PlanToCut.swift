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
    private var adding = false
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

    func update() {
        let p = owner.project, waiting = p?.shotsToAdd() ?? []
        let here = waiting.filter { owner.mediaPanel.places[$0.asset.id] != .missing }
        let inCut = p?.comparePlan().rows.contains { $0.state == .inCut } == true
        if !here.isEmpty { state = .add(here.count) }
        else if inCut { state = .edit }
        else if !waiting.isEmpty { state = .off("\(Self.names(waiting.map(\.asset.name))) missing. Locate \(waiting.count == 1 ? "it" : "them") in Footage first.") }
        else { state = .off("Attach footage to a shot first") }
        button.isHidden = p?.plan.contains { $0.suggested == nil } != true
        button.image = nil
        switch state {
        case .add(let n):
            button.title = "Add \(Self.shots(n)) to the cut"
            let away = waiting.filter { shot in !here.contains { $0.card.id == shot.card.id } }.map(\.asset.name)
            button.toolTip = "Puts the first take of each at the end of the film, in the order of the plan"
                + (away.isEmpty ? "" : ". Left out: \(Self.names(away)) missing")
        case .edit:
            button.title = "Go to Edit"
            button.image = Theme.symbol("arrow.right", 12)
            button.toolTip = waiting.isEmpty ? "Every shot with footage is in the cut"
                : "\(Self.names(waiting.map(\.asset.name))) missing. The other shots with footage are in the cut"
        case .off(let why):
            button.title = "Add shots to the cut"
            button.toolTip = why
        }
        if case .off = state { button.isEnabled = false } else { button.isEnabled = !adding }
        button.setAccessibilityLabel(button.title)
        button.invalidateIntrinsicContentSize()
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
            adding = true
            update()
            Task {
                await owner.addShotsToCut()
                adding = false
                update()
            }
        }
    }
}

extension MainWindowController {
    /// Plan's whole way into the cut, as `plan.addToCut` does it, then Edit with what came in.
    func addShotsToCut() async {
        guard let session = openSession else { return }
        _ = try? await inTurn { [self] in
            let from = playhead, before = project
            let r: JSONValue
            do { r = try await call("plan.addToCut", [:]) } catch {
                show((error as? EditorError)?.code == .notFound ? "The files of these shots are missing. Locate them in Footage." : "Couldn’t add the shots. Check that Main is unlocked and try again.")
                NSSound.beep()
                return
            }
            await load(session)
            guard session === openSession, let p = project else { return }
            let had = Set(before?.tracks.flatMap(\.clips).map(\.id) ?? [])
            let cards = Set(r["added"]?.arrayValue?.compactMap { $0["card"]?.stringValue } ?? [])
            let clips = p.tracks.flatMap(\.clips).filter { !had.contains($0.id) && $0.card.map { cards.contains($0.raw) } == true }
            if here == .plan, go(to: .edit) { reveal(added: clips) }
            goOn(after: Set(clips.map(\.id)), to: endOnMain(of: Set(clips.map(\.id))), from: from, seed: r["applied"]?.arrayValue?.first?["args"]?["idSeed"]?.stringValue ?? "")
            let away = r["leftOut"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
            let open = p.comparePlan().missing.compactMap(\.number)
            var says = ["Added \(PlanToCut.shots(cards.count))."]
            if !away.isEmpty { says.append("\(PlanToCut.names(away)) missing.") }
            if open.count == 1 { says.append("Shot \(open[0]) is still to shoot.") } else if open.count > 1 { says.append("\(PlanToCut.shots(open.count)) are still to shoot.") }
            show(says.joined(separator: " "))
        }
    }
}
