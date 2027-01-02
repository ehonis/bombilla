import EditorCore
import EditorKit

/// Files dropped into the plan that are still on their way. A disk can take its time, and the next
/// drop may be read first. Their shots still go in one drop after the other, in the order of the hands.
@MainActor
final class ShotDrops {
    /// The drops before one, in the same project.
    struct Earlier {
        fileprivate var last: Task<[EntityID], Never>?
        /// Those into the same gap. That gap was shown without their shots.
        fileprivate var same: [Task<[EntityID], Never>] = []

        /// Until each of them is in, or was refused. The shots that came into the same gap.
        @MainActor func wait() async -> Set<EntityID> {
            _ = await last?.value
            var cards: Set<EntityID> = []
            for drop in same { cards.formUnion(await drop.value) }
            return cards
        }
    }

    private var session: EditorSession?
    private var waiting: [(number: Int, gap: PlanBoard.Gap, work: Task<[EntityID], Never>)] = []
    private var count = 0

    /// `work` makes the shots and returns them, or none when it was refused.
    func add(at gap: PlanBoard.Gap, in session: EditorSession, _ work: @escaping @MainActor (Earlier) async -> [EntityID]) -> Task<Void, Never> {
        // Another project has an order of its own.
        if self.session !== session { (self.session, waiting) = (session, []) }
        let earlier = Earlier(last: waiting.last?.work, same: waiting.filter { $0.gap.isSame(as: gap) }.map(\.work))
        count += 1
        let number = count
        let task = Task { await work(earlier) }
        waiting.append((number, gap, task))
        return Task {
            _ = await task.value
            waiting.removeAll { $0.number == number }
            if waiting.isEmpty { self.session = nil }
        }
    }
}
