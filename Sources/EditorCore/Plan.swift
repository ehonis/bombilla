/// One shot of the plan: what should happen, how it is filmed and how long it
/// runs. A project can hold a plan before it has any footage.
public struct PlanCard: Codable, Equatable, Sendable, Identifiable {
    /// Footage that belongs to a card: part of a media file.
    public struct Take: Codable, Equatable, Sendable, Identifiable {
        public var id: EntityID
        public var asset: EntityID
        /// In file time.
        public var from: Time
        public var to: Time
        /// Why it might fit, while it is only a suggestion; nil once taken.
        public var suggested: String?
        /// The agent that suggested it.
        public var by: String?

        func coverage(of clip: Clip) -> Int64 {
            guard asset == clip.asset else { return 0 }
            return max(0, min(to, clip.sourceEnd).ticks - max(from, clip.sourceStart).ticks)
        }

        func covers(_ clip: Clip) -> Bool { coverage(of: clip) * 2 >= clip.sourceDuration.ticks }

        public init(id: EntityID, asset: EntityID, from: Time, to: Time, suggested: String? = nil, by: String? = nil) {
            (self.id, self.asset, self.from, self.to, self.suggested, self.by) = (id, asset, from, to, suggested, by)
        }
    }

    public var id: EntityID
    /// What happens in the shot.
    public var what: String
    /// Wide, close-up, detail...: any words.
    public var shot = ""
    /// Angle, movement, lens: any words.
    public var camera = ""
    /// Target length; nil when it is open.
    public var length: Time?
    public var feel = ""
    public var notes = ""
    public var mustHave = false
    public var shotOnDay = false
    /// A reference picture is independent of footage and never claims a clip.
    public var reference: String?
    public var comments: [Comment] = []
    public var takes: [Take] = []
    /// Why this card should join the plan, while an agent only proposes it.
    public var suggested: String?
    public var by: String?

    public init(id: EntityID, what: String) {
        self.id = id
        self.what = what
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(EntityID.self, forKey: .id)
        what = try c.decodeIfPresent(String.self, forKey: .what) ?? ""
        shot = try c.decodeIfPresent(String.self, forKey: .shot) ?? ""
        camera = try c.decodeIfPresent(String.self, forKey: .camera) ?? ""
        length = try c.decodeIfPresent(Time.self, forKey: .length)
        feel = try c.decodeIfPresent(String.self, forKey: .feel) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        mustHave = try c.decodeIfPresent(Bool.self, forKey: .mustHave) ?? false
        shotOnDay = try c.decodeIfPresent(Bool.self, forKey: .shotOnDay) ?? false
        reference = try c.decodeIfPresent(String.self, forKey: .reference)
        comments = try c.decodeIfPresent([Comment].self, forKey: .comments) ?? []
        takes = try c.decodeIfPresent([Take].self, forKey: .takes) ?? []
        suggested = try c.decodeIfPresent(String.self, forKey: .suggested)
        by = try c.decodeIfPresent(String.self, forKey: .by)
    }

    /// The room a card without a target length gets where cards are drawn to scale.
    public static let openLength = Time(ticks: 3 * Time.ticksPerSecond)
    public static let maxLength = Time(ticks: 24 * 3600 * Time.ticksPerSecond)

    public func validate() throws {
        if let length, length.ticks <= 0 || length > Self.maxLength {
            throw EditorError.invalid("a card's length is above 0 and up to a day", parameter: "length")
        }
        for t in takes where t.from.ticks < 0 || t.to <= t.from {
            throw EditorError.invalid("take \(t.id) of card \(id) has no length")
        }
    }
}

/// How the cut stands against the plan.
public struct PlanComparison: Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Nothing attached: still to be filmed or found.
        case missing
        /// Ticked on the day, waiting for footage.
        case filmed
        /// Footage is attached, but none of it is in the cut.
        case footage
        case inCut
        /// Proposed by an agent, not part of the plan yet.
        case suggested
    }

    public struct Row: Equatable, Sendable {
        public var card: PlanCard
        public var state: State
        /// Shot numbers skip suggestions. Move commands still use array indices.
        public var number: Int?
        public var toShoot: Bool { state == .missing }
        /// Where the card starts when every card before it has its target length.
        public var plannedStart: Time
        /// Its target length, or the room an open one gets.
        public var plannedLength: Time
        /// Its clips in the cut, in timeline order.
        public var clips: [EntityID] = []
        public var start: Time?
        /// How long its clips are on screen, counted once where they overlap.
        public var length: Time = .zero
        /// Comes at another point than the plan says, seen from the other cards.
        public var moved = false
        /// Time in the cut minus target; nil without a target or a clip.
        public var difference: Time? {
            guard state == .inCut, let target = card.length else { return nil }
            return length - target
        }
    }

    public var rows: [Row] = []
    /// Clips on the main track that belong to no card.
    public var unplanned: [EntityID] = []
    public var plannedLength: Time = .zero
    /// Includes the allowance for open cards. plannedLength only sums explicit lengths.
    public var estimatedLength: Time = .zero
    public var target: Time?
    public var cutLength: Time = .zero

    public init() {}

    public var missing: [Row] { rows.filter(\.toShoot) }
}

extension Project {
    public func cardIndex(_ id: EntityID) throws -> Int {
        guard let i = plan.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("card", id) }
        return i
    }

    /// The card each clip of the timeline belongs to: the one it was attached
    /// to, else the card that has most of what the clip shows as a take.
    public func cardsByClip() -> [EntityID: EntityID] {
        guard !plan.isEmpty else { return [:] }
        let known = Set(plan.map(\.id))
        var takes: [EntityID: [(card: EntityID, take: PlanCard.Take)]] = [:]
        for card in plan where card.suggested == nil {
            for t in card.takes where t.suggested == nil { takes[t.asset, default: []].append((card.id, t)) }
        }
        var out: [EntityID: EntityID] = [:]
        for c in tracks.lazy.flatMap(\.clips) {
            if let id = c.card, known.contains(id) { out[c.id] = id; continue }
            var best: (card: EntityID, shared: Int64)?
            for t in takes[c.asset] ?? [] {
                let shared = t.take.coverage(of: c)
                if shared > best?.shared ?? 0 { best = (t.card, shared) }
            }
            if let best, best.shared * 2 >= c.sourceDuration.ticks { out[c.id] = best.card }
        }
        return out
    }

    public func comparePlan() -> PlanComparison {
        var out = PlanComparison()
        let cards = cardsByClip()
        var clips: [EntityID: [(clip: Clip, picture: Bool)]] = [:]
        for t in tracks {
            for c in t.clips {
                if let card = cards[c.id] { clips[card, default: []].append((c, t.kind != .audio)) }
                else if t.kind == .main { out.unplanned.append(c.id) }
            }
        }
        var at = Time.zero, number = 0
        for card in plan {
            var row = PlanComparison.Row(card: card, state: .missing, plannedStart: at, plannedLength: card.length ?? PlanCard.openLength)
            if card.suggested != nil {
                row.state = .suggested
            } else {
                number += 1
                row.number = number
                if card.shotOnDay { row.state = .filmed }
                at = at + row.plannedLength
                out.plannedLength = out.plannedLength + (card.length ?? .zero)
                if card.takes.contains(where: { $0.suggested == nil }) { row.state = .footage }
            }
            if let own = clips[card.id], card.suggested == nil {
                let seen = own.contains(where: \.picture) ? own.filter(\.picture) : own
                let sorted = seen.map(\.clip).sorted { $0.start < $1.start }
                row.state = .inCut
                row.clips = sorted.map(\.id)
                row.start = sorted[0].start
                var end = Time.zero
                for c in sorted where c.end > end {
                    row.length = row.length + (c.end - max(c.start, end))
                    end = c.end
                }
            }
            out.rows.append(row)
        }
        out.target = planTarget
        out.estimatedLength = at
        out.cutLength = duration
        // The longest run of cards that are in the planned order stays; the
        // rest moved.
        let placed = out.rows.indices.filter { out.rows[$0].start != nil }
        var best = [Int](repeating: 1, count: placed.count), from = [Int](repeating: -1, count: placed.count)
        for i in placed.indices {
            for j in 0..<i where out.rows[placed[j]].start! <= out.rows[placed[i]].start! && best[j] + 1 > best[i] {
                best[i] = best[j] + 1
                from[i] = j
            }
        }
        var keep = Set<Int>()
        var i = best.indices.max { best[$0] < best[$1] } ?? -1
        while i >= 0 { keep.insert(placed[i]); i = from[i] }
        for r in placed where !keep.contains(r) { out.rows[r].moved = true }
        return out
    }
}
