/// A filmed plan goes into the cut as a whole: what each card was given, in the order of the plan.

extension PlanCard.Take {
    /// The part of the file a clip of it shows. The full range of a still is a day long,
    /// so a whole one is placed like a still from the library: nil.
    public func range(of asset: MediaAsset) -> TimeRange? {
        if asset.isImage, from == .zero, to == asset.info.duration { return nil }
        return TimeRange(start: from, duration: to - from)
    }
}

extension Project {
    /// A card that waits for the cut, with the take it goes in with.
    public struct WaitingShot: Equatable, Sendable {
        public var card: PlanCard
        /// Its place among the shots, from 1.
        public var number: Int
        public var take: PlanCard.Take
        public var asset: MediaAsset
    }

    /// The cards with footage and no clip in the cut, in plan order. Each goes in with its first
    /// accepted take that has a picture, at least a frame of it.
    public func shotsToAdd() -> [WaitingShot] {
        comparePlan().rows.compactMap { row in
            guard row.state == .footage, let number = row.number else { return nil }
            for take in row.card.takes where take.suggested == nil {
                guard let a = try? asset(take.asset), a.info.video != nil, !a.isHyperFrames,
                      Landing.Item(a, range: take.range(of: a)).length(in: self) > .zero else { continue }
                return WaitingShot(card: row.card, number: number, take: take, asset: a)
            }
            return nil
        }
    }
}

public struct AddShotsToCut: EditorCommand {
    public static let name = "plan.addShots"
    /// `plan.addToCut` makes it, after looking which files are here.
    public static let spec = CommandSpec(short: "add shots to the cut", badge: "Place", "Put the first accepted take of each given card at the end of the main track, in plan order.", [
        Parameter("cards", .array(.id), "Cards with footage and no clip in the cut; default all of them"),
    ], exposedAsTool: false)

    public var cards: [EntityID]?
    public var idSeed: String?

    public init(cards: [EntityID]? = nil) { self.cards = cards }

    public mutating func prepare(in p: Project) throws {
        cards = cards ?? p.shotsToAdd().map(\.card.id)
        idSeed = idSeed ?? IDGenerator.newSeed()
    }

    public func apply(to p: inout Project) throws {
        let wanted = cards ?? [], waiting = p.shotsToAdd()
        for id in wanted {
            _ = try p.cardIndex(id)
            guard waiting.contains(where: { $0.card.id == id }) else {
                throw EditorError.invalid("card \(id) has a clip in the cut already, or no accepted take with a picture; see plan.compare and plan.attach", parameter: "cards")
            }
        }
        let shots = waiting.filter { wanted.contains($0.card.id) }
        guard !shots.isEmpty else { throw EditorError.invalid("no shot waits for the cut: attach footage to a card first (plan.attach)", parameter: "cards") }
        guard let main = p.tracks.firstIndex(where: { $0.kind == .main }) else { throw EditorError.invalid("there is no main track; track.add makes one") }
        var ids = IDGenerator(seed: idSeed!)
        for shot in shots {
            let range = shot.take.range(of: shot.asset), id = ids.next("clip")
            // At the end nothing can be in its way, so nothing moves and nothing is covered.
            var add = AddClip(track: p.tracks[main].id, asset: shot.asset.id, start: try p.snap(p.tracks[main].end, "start"),
                              sourceStart: range?.start, sourceDuration: range?.duration, mode: .place, id: id)
            add.idSeed = idSeed! + "p"
            try add.apply(to: &p)
            guard let (t, c) = try? p.locate(clip: id) else { continue }
            p.tracks[t].clips[c].card = shot.card.id
        }
    }
}
