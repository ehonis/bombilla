import AppKit
import EditorCore
import EditorKit
import UniformTypeIdentifiers

/// Files dropped on a shot are its footage or its reference. Beside the shots every file makes a
/// shot of its own, named after it, so a folder of takes becomes a plan in one drop.
extension PlanBoard {
    /// The mark and the drop use the same reading of the pasteboard.
    enum Drop {
        case reference(URL)
        case takes(MediaPoolPanel.Drop)

        var label: String {
            switch self {
            case .reference: "Set reference"
            case .takes: "Attach footage"
            }
        }
    }

    /// Between which shots new ones go, by what stands there and not by a number: files take a moment
    /// to read, and the plan may change meanwhile.
    struct Gap {
        /// The shots before it and after it, the nearest first.
        var before: [EntityID] = [], after: [EntityID] = []

        /// Between the same two shots.
        func isSame(as other: Gap) -> Bool { before.first == other.before.first && after.first == other.after.first }

        init() {}
        init(_ ids: [EntityID], at i: Int) { (before, after) = (ids[..<i].reversed(), Array(ids[i...])) }

        /// Where that is now. With a neighbor gone it is beside the nearest one that is left, and behind
        /// the shots that were dropped here `earlier`.
        func index(in plan: [PlanCard], behind earlier: Set<EntityID> = []) -> Int {
            // After the last shot means at the end, whatever came there meanwhile.
            guard !after.isEmpty else { return plan.count }
            for k in 0..<max(before.count, after.count) {
                if before.indices.contains(k), let i = plan.firstIndex(where: { $0.id == before[k] }) {
                    return plan[(i + 1)...].firstIndex { !earlier.contains($0.id) } ?? plan.count
                }
                if after.indices.contains(k), let i = plan.firstIndex(where: { $0.id == after[k] }) { return i }
            }
            return plan.count
        }
    }

    func read(_ board: NSPasteboard) -> Drop? {
        guard let p = owner?.project, let files = MediaPoolPanel.drop(board, in: p), files.promise(in: p) != .nothing else { return nil }
        if case .files(let urls, let layers) = files, layers.isEmpty, urls.count == 1, let url = urls.first,
           UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true { return .reference(url) }
        return .takes(files)
    }

    /// Where new shots go for a drop at `p`, and the line that shows it. On the day they go last,
    /// as that list follows the cameras and not the plan.
    func gap(at p: NSPoint) -> (index: Int, line: NSRect) {
        let end = order.last.map { frames[$0] } ?? NSRect(x: 16, y: 12, width: bounds.width - 32, height: 0)
        if day { return (rows.count, NSRect(x: end.minX, y: end.maxY + 3, width: end.width, height: 3)) }
        func line(_ x: CGFloat, _ r: NSRect) -> NSRect { NSRect(x: x - 1.5, y: r.minY, width: 3, height: r.height) }
        let near = frames.indices.filter { abs(frames[$0].midY - p.y) <= tile.height / 2 + 7 }
        if let i = near.first(where: { frames[$0].midX > p.x }) { return (i, line(frames[i].minX - 7, frames[i])) }
        if let i = near.last { return (i + 1, line(frames[i].maxX + 7, frames[i])) }
        guard let i = frames.indices.last else { return (0, .zero) }
        return (rows.count, line(frames[i].maxX + 7, frames[i]))
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        let p = convert(s.draggingLocation, from: nil)
        dropLabel = read(s.draggingPasteboard)?.label ?? ""
        drop = dropLabel.isEmpty ? nil : index(at: p)
        dropLine = dropLabel.isEmpty || drop != nil ? nil : gap(at: p).line
        return dropLabel.isEmpty ? [] : .copy
    }

    override func draggingExited(_ s: NSDraggingInfo?) { (drop, dropLine) = (nil, nil) }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        defer { (drop, dropLine) = (nil, nil) }
        guard let owner, let action = read(s.draggingPasteboard) else { return false }
        let p = convert(s.draggingLocation, from: nil)
        guard let i = index(at: p) else {
            return owner.dropShots(s.draggingPasteboard, at: Gap(rows.map(\.card.id), at: gap(at: p).index))
        }
        let id = rows[i].card.id
        owner.planPanel.show(card: id)
        switch action {
        case .reference(let url):
            owner.planPanel.run("plan.update", ["id": .string(id.raw), "reference": .string(url.path)])
        case .takes(let files):
            owner.attach(files, to: id)
        }
        return true
    }
}

extension MainWindowController {
    /// Takes the files at once, for the project and the gap the person sees.
    func dropShots(_ board: NSPasteboard, at gap: PlanBoard.Gap) -> Bool {
        guard let session = openSession, let p = project, let drop = MediaPoolPanel.drop(board, in: p), drop.promise(in: p) != .nothing else { return false }
        addShots(Incoming(drop, in: p, prober: runtime.editor.prober) {}, at: gap, in: session)
        return true
    }

    /// A shot per file, with the file as its take. New files come into the project in the same
    /// undo step. Files of several drops are read side by side, but go in in the order they were dropped.
    @discardableResult
    func addShots(_ files: Incoming, at gap: PlanBoard.Gap, in session: EditorSession) -> Task<Void, Never> {
        planPlace.board.drops.add(at: gap, in: session) { [weak self] earlier in
            await files.reading?.value
            let behind = await earlier.wait()
            return await self?.makeShots(files, at: gap, behind: behind, in: session) ?? []
        }
    }

    /// The shots that were made.
    private func makeShots(_ files: Incoming, at gap: PlanBoard.Gap, behind earlier: Set<EntityID>, in session: EditorSession) async -> [EntityID] {
        let cards = files.items.map { _ in EntityID.random("card") }
        if let first = cards.first, session === openSession { planPanel.opens(first) }
        let done = await perform(in: session) { p in
            let (items, added) = files.ready(in: p), at = gap.index(in: p.plan, behind: earlier)
            var commands: [any EditorCommand] = added.isEmpty ? [] : [AddMedia(assets: added)]
            for (k, item) in items.enumerated() {
                let name = item.asset.layer == nil ? (item.asset.name as NSString).deletingPathExtension : item.asset.name
                commands.append(AddCard(what: name, index: at + k, id: cards[k]))
                commands.append(AttachToCard(card: cards[k], media: item.asset.id, from: item.range?.start, to: item.range?.end))
            }
            return commands
        }
        let plan = done ? Set(await session.project.plan.map(\.id)) : [], made = cards.filter(plan.contains)
        if made.isEmpty, let first = cards.first { planPanel.gaveUp(first) }
        if done, session === openSession, let p = project, let trouble = files.trouble(in: p) { show(trouble) }
        return made
    }
}
