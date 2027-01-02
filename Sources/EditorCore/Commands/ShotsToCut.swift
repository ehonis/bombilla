/// A filmed plan goes into the cut as a whole: what each card was given, in the order of the plan.

extension PlanCard.Take {
    /// The part of the file a clip of it shows. The full range of a still is a day long,
    /// so a whole one is placed like a still from the library: nil.
    public func range(of asset: MediaAsset) -> TimeRange? {
        if asset.isImage, from == .zero, to == asset.info.duration { return nil }
        return TimeRange(start: from, duration: to - from)
    }
}

/// The cards with footage and no clip in the cut, in plan order.
public struct FilmedShots: Equatable, Sendable {
    /// A card that waits for the cut, with the take it goes in with.
    public struct Waiting: Equatable, Sendable {
        public var card: PlanCard
        /// Its place among the shots, from 1.
        public var number: Int
        public var take: PlanCard.Take
        public var asset: MediaAsset

        /// Whether the same pictures go in: this take with this range, of this very file. What the
        /// card says and its place in the plan don't matter.
        public func shows(theSameAs other: Waiting) -> Bool {
            card.id == other.card.id && take.id == other.take.id && take.asset == other.take.asset
                && take.from == other.take.from && take.to == other.take.to && asset.isFile(of: other.asset)
        }
    }

    /// A card whose footage can't go in as a shot.
    public struct Unfit: Equatable, Sendable {
        public enum Reason: Equatable, Sendable { case noPicture, tooShort }
        public var card: PlanCard
        public var number: Int
        /// The file of its first accepted take.
        public var asset: MediaAsset?
        public var reason: Reason

        /// What follows "Shot 3".
        public var words: String {
            switch reason {
            case .noPicture: "has footage without a picture"
            case .tooShort: "has less than a frame of footage"
            }
        }
    }

    public var waiting: [Waiting] = []
    public var unfit: [Unfit] = []

    public init() {}
}

extension Project {
    /// Each card goes in with its first accepted take that has a picture, at least a frame of it.
    /// `plan` is the comparison, when the caller has it already.
    public func filmedShots(in plan: PlanComparison? = nil) -> FilmedShots {
        var out = FilmedShots()
        let rows = (plan ?? comparePlan()).rows.filter { $0.state == .footage }
        guard !rows.isEmpty else { return out }
        let media = Dictionary(media.map { ($0.id, $0) }) { first, _ in first }
        rows: for row in rows {
            guard let number = row.number else { continue }
            var reason = FilmedShots.Unfit.Reason.noPicture
            for take in row.card.takes where take.suggested == nil {
                guard let a = media[take.asset], a.info.video != nil, !a.isHyperFrames else { continue }
                guard hasFrame(of: a, take.range(of: a)) else { reason = .tooShort; continue }
                out.waiting.append(.init(card: row.card, number: number, take: take, asset: a))
                continue rows
            }
            out.unfit.append(.init(card: row.card, number: number, asset: row.card.takes.first { $0.suggested == nil }.flatMap { media[$0.asset] }, reason: reason))
        }
        return out
    }
}

public struct AddShotsToCut: EditorCommand {
    public static let name = "plan.addShots"
    /// `plan.addToCut` makes it, after looking which files are here.
    public static let spec = CommandSpec(short: "add shots to the cut", badge: "Place", "Put the first accepted take of each given card at the end of the main track, in plan order.", [
        Parameter("cards", .array(.id), "Cards with footage and no clip in the cut; default all of them"),
        Parameter("takes", .array(.id), "The take of each of `cards` that was looked at; refused when the card goes in with another one by now. Default the one it goes in with"),
        Parameter("start", .seconds, "Where the first one begins; default the end of the main track"),
    ], exposedAsTool: false)

    public var cards: [EntityID]?
    public var takes: [EntityID]?
    public var start: Time?
    public var idSeed: String?

    public init(cards: [EntityID]? = nil, takes: [EntityID]? = nil) { (self.cards, self.takes) = (cards, takes) }

    /// The ids its clips get, in the order of `cards`.
    public var clips: [EntityID] {
        guard let idSeed else { return [] }
        var ids = IDGenerator(seed: idSeed)
        return (cards ?? []).map { _ in ids.next("clip") }
    }

    /// Which cards, in what order, with which takes and from where on is all settled here.
    public mutating func prepare(in p: Project) throws {
        let waiting = p.filmedShots().waiting, asked = cards ?? waiting.map(\.card.id)
        guard !asked.isEmpty else { throw EditorError.invalid("no shot waits for the cut: attach footage to a card first (plan.attach)", parameter: "cards") }
        guard takes == nil || takes!.count == asked.count else { throw EditorError.invalid("takes needs one take for each of cards", parameter: "takes") }
        var chosen: [EntityID: EntityID] = [:]
        for (i, id) in asked.enumerated() {
            let shot = try p.waits(id, in: waiting)
            if let take = takes?[i], take != shot.take.id {
                throw EditorError(.conflict, "card \(id) goes in with take \(shot.take.id) now, not \(take); look at plan.compare again")
            }
            chosen[id] = shot.take.id
        }
        let order = p.plan.map(\.id).filter { chosen[$0] != nil }
        (cards, takes) = (order, order.map { chosen[$0]! })
        start = try p.snap(start ?? p.main().end, "start")
        idSeed = idSeed ?? IDGenerator.newSeed()
    }

    public func apply(to p: inout Project) throws {
        guard let cards, let takes, cards.count == takes.count, var at = start, let idSeed else { throw EditorError.invalid("\(Self.name) was not prepared") }
        let track = try p.main().id
        for ((card, take), id) in zip(zip(cards, takes), clips) {
            guard let take = p.plan[try p.cardIndex(card)].takes.first(where: { $0.id == take }) else { throw EditorError.notFound("take", take) }
            let asset = try p.asset(take.asset), range = take.range(of: asset)
            // At the end nothing can be in its way, so nothing moves and nothing is covered.
            var add = AddClip(track: track, asset: asset.id, start: at, sourceStart: range?.start, sourceDuration: range?.duration, mode: .place, id: id)
            add.idSeed = idSeed + "p"
            try add.apply(to: &p)
            let (t, c) = try p.locate(clip: id)
            p.tracks[t].clips[c].card = card
            at = p.tracks[t].clips[c].end
        }
    }
}

private extension Project {
    func main() throws -> Track {
        guard let main = tracks.first(where: { $0.kind == .main }) else { throw EditorError.invalid("there is no main track; track.add makes one") }
        return main
    }

    func waits(_ id: EntityID, in waiting: [FilmedShots.Waiting]) throws -> FilmedShots.Waiting {
        _ = try cardIndex(id)
        guard let shot = waiting.first(where: { $0.card.id == id }) else {
            throw EditorError.invalid("card \(id) has a clip in the cut already, or no accepted take with a picture; see plan.compare and plan.attach", parameter: "cards")
        }
        return shot
    }
}
