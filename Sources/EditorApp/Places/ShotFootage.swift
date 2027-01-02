import AppKit
import EditorCore
import EditorKit

/// The shot stays in sight while browsing a card or importing files.
@MainActor
final class ShotFootage: NSStackView {
    private weak var owner: MainWindowController?
    private let title = NSTextField(labelWithString: "")
    let add = SoftButton(title: "Attach", target: nil, action: nil)
    let cancel = SoftButton(title: "Cancel", target: nil, action: nil)
    private(set) var shot: EntityID?
    private(set) var number: Int?
    private weak var session: EditorSession?
    private var attaching = false

    init(_ owner: MainWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        edgeInsets = .init(top: 0, left: 24, bottom: 0, right: 20)
        title.font = Theme.heading
        title.textColor = Theme.text
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        (cancel.target, cancel.action) = (self, #selector(back))
        (add.target, add.action) = (self, #selector(attach))
        add.look = .main
        setViews([title, cancel, add], in: .leading)
        // A row that hugs its views would stretch the title, whose text then sits too high.
        heightAnchor.constraint(equalTo: cancel.heightAnchor).isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func find(_ id: EntityID) {
        guard let owner, owner.go(to: .footage) else { return }
        session = owner.openSession
        shot = id
        owner.footagePlace.card.showProject()
        owner.footagePlace.update()
        owner.footagePlace.card.browser.grid.revealPicked()
    }

    private func clear() {
        shot = nil
        number = nil
        session = nil
        isHidden = true
    }

    func update() {
        guard let owner, let shot, session === owner.openSession,
              let row = owner.planPanel.plan.rows.first(where: { $0.card.id == shot }), let number = row.number else { return clear() }
        self.number = number
        isHidden = false
        let name = row.card.what
        title.stringValue = "Shot \(number)" + (name.isEmpty ? "" : " · \(name)")
        title.toolTip = title.stringValue
        add.title = "Attach to shot \(number)"
        // On a card the button that imports attaches as well.
        add.isHidden = !owner.footagePlace.card.projectShown
        add.isEnabled = !attaching && owner.footagePlace.card.projectShown && !owner.footagePlace.card.viewer.saysLooking && !owner.footagePlace.card.browser.grid.selection.isEmpty
        cancel.isEnabled = !attaching
    }

    @objc func back() {
        guard let owner, let shot else { return }
        clear()
        if owner.here == .footage, owner.go(to: .plan, tab: "Board") { owner.planPanel.show(card: shot) }
    }

    @objc func attach() {
        guard let owner, let shot, let session, !attaching, add.isEnabled, !owner.footagePlace.card.viewer.isLooking else { return }
        let files = owner.footagePlace.card.browser.grid.selection
        attaching = true
        update()
        Task {
            defer { attaching = false; update() }
            let assets = await owner.mediaPanel.marked(files)
            guard self.shot == shot, self.session === session, assets.count == files.count else { return }
            guard await owner.perform(assets.map { $0.attach(to: shot) }, in: session),
                  self.shot == shot, self.session === session else { return }
            back()
        }
    }
}

extension ShotFootage {
    /// Files just imported for `shot`. Back to it when they are `done`. An import can take minutes:
    /// with the shot let go or another one in hand by then, the files are only in the project.
    func attach(imported files: [MediaAsset], to shot: EntityID?, in session: EditorSession, done: Bool) async {
        guard let owner, let shot, shot == self.shot, self.session === session, !files.isEmpty,
              await owner.perform(files.map { $0.attach(to: shot) }, in: session), self.shot == shot, self.session === session, done else { return }
        back()
    }
}

extension MainWindowController {
    /// The strip and Add at playhead use the take's range, independent of marks in Footage.
    func takeItem(_ take: PlanCard.Take, clip: EntityID = .random("clip"), in p: Project) throws -> Landing.Item {
        let asset = try p.asset(take.asset)
        guard !asset.isHyperFrames else { throw EditorError.invalid("Choose a rendered file for this take.") }
        guard mediaPanel.places[asset.id] != .missing else { throw EditorError.invalid("\(asset.name) is missing. Locate it in Footage, then add this take.") }
        let item = Landing.Item(asset, clip: clip, range: take.range(of: asset))
        guard p.hasFrame(of: asset, item.range) else { throw EditorError.invalid("Mark at least one frame of this take.") }
        return item
    }

    /// Whether a take can go in at all.
    func fits(_ take: PlanCard.Take) -> Bool { unfit(take) == nil }

    /// Why it can't, for a person.
    func unfit(_ take: PlanCard.Take) -> String? {
        guard let p = project else { return "No project is open." }
        do { _ = try takeItem(take, in: p) } catch { return (error as? EditorError)?.message ?? "This take can’t be added." }
        return nil
    }

    /// Naming the card resolves two overlapping takes of the same file.
    func addTake(_ take: EntityID, of card: EntityID, in session: EditorSession) async {
        _ = try? await inTurn { [self] in
            let from = playhead, mode = timelineSettings.landing
            let id = EntityID.random("clip"), ids = Landing.IDs()
            guard await perform(in: session, { p in
                guard let shot = p.plan.first(where: { $0.id == card && $0.suggested == nil }),
                      let t = shot.takes.first(where: { $0.id == take && $0.suggested == nil }) else { return [] }
                let item = try takeItem(t, clip: id, in: p)
                return Landing.addAtPlayhead([item], from, mode, ids: ids, in: p) + [AttachToCard(card: card, clips: [id])]
            }), session === openSession, let clip = clip(project, id) else { return }
            if here == .plan, go(to: .edit) { reveal(added: [clip]) }
            goOn(after: [id], to: endOnMain(of: [id]), from: from, seed: ids.seed)
        }
    }

    /// Edit with clips that came from Plan: picked, their files in the library too, and their track in view.
    func reveal(added clips: [Clip]) {
        let ids = clips.map(\.id)
        mediaPanel.select(clips.map(\.asset))
        timeline.select(ids)
        timeline.reveal(Set(ids))
        guard let first = clips.first, let track = project?.tracks.first(where: { $0.clips.contains { $0.id == first.id } }),
              let point = timeline.point(at: first.start, track: track.id) else { return }
        timeline.scrollToVisible(NSRect(x: point.x, y: point.y - 20, width: 1, height: 40))
    }
}
