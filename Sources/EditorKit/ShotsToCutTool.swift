import EditorCore
import Foundation

extension MediaAsset {
    /// Whether there is anything to show of it on this Mac: the original, or its preview.
    func isHere(package: URL) -> Bool { layer != nil || original(package: package) != nil || Previews.made(self, package: package) != nil }
}

/// The filmed plan on its way into the cut of one project, for the tool and for the button in Plan.
/// Looking for the files can take a slow disk a while, so it comes first and holds nothing up. What
/// goes in then is what was looked at, or nothing.
public struct ShotsToCut: Sendable {
    public struct Added: Sendable {
        public var result: ApplyResult
        /// What the cut got, in its order, with the clip of each. All three are as the project had them then.
        public var shots: [(shot: FilmedShots.Waiting, clip: EntityID)]
        /// Left out, as the file is not on this Mac.
        public var away: [FilmedShots.Waiting]
        /// Left out, as the footage can't be a shot.
        public var unfit: [FilmedShots.Unfit]
    }

    /// None of the cards that were asked for waits any more. Some may have footage that can't be a shot by now.
    public struct NoneWait: Error { public var unfit: [FilmedShots.Unfit] }

    private let session: EditorSession
    fileprivate let here: [FilmedShots.Waiting], away: [FilmedShots.Waiting]
    /// Meant for every shot that waits, so one more that does is a change too.
    fileprivate let every: Bool

    /// Without `cards` it is every shot that waits. With `orFewer` those of them that no longer wait
    /// are passed over, for a list that was true when the button was pressed.
    public static func look(in session: EditorSession, cards: [EntityID]? = nil, orFewer: Bool = false) async throws -> ShotsToCut {
        let p = await session.project, filmed = p.filmedShots()
        var waiting = filmed.waiting
        if let cards {
            if !orFewer {
                for id in cards {
                    _ = try p.cardIndex(id)
                    guard waiting.contains(where: { $0.card.id == id }) else {
                        throw EditorError.invalid("card \(id) has a clip in the cut already, or no accepted take with a picture; see plan.compare", parameter: "cards")
                    }
                }
            }
            waiting.removeAll { !cards.contains($0.card.id) }
        }
        guard !waiting.isEmpty else {
            if orFewer, let cards { throw NoneWait(unfit: filmed.unfit.filter { cards.contains($0.card.id) }) }
            let unfit = filmed.unfit.map { " Shot \($0.number) \($0.words)." }.joined()
            throw EditorError.invalid(p.plan.isEmpty ? "the plan has no cards yet; plan.add makes them" : "no card waits for the cut: each has a clip there or no accepted take; plan.attach gives a card footage.\(unfit)")
        }
        let package = session.url, files = waiting.map(\.asset)
        let there = await Task.detached { files.map { $0.isHere(package: package) } }.value
        let here = zip(waiting, there).filter(\.1).map(\.0), away = zip(waiting, there).filter { !$0.1 }.map(\.0)
        guard !here.isEmpty else {
            throw EditorError(.notFound, "none of the files is on this Mac: \(Set(away.map(\.asset.name)).sorted().joined(separator: ", ")); find them with footage.find or media.relink")
        }
        return ShotsToCut(session: session, here: here, away: away, every: cards == nil)
    }

    /// Puts them in, in one step. Nil when other pictures would go in by now than were looked for:
    /// look again. With another project open nothing is changed in either.
    public func add(in editor: Editor, ifRevision: Int? = nil, dryRun: Bool = false) async throws -> Added? {
        try Task.checkCancellation()
        guard await editor.session === session else { throw EditorError.otherProject }
        return try await session.add(self, ifRevision: ifRevision, dryRun: dryRun)
    }

    /// How often it looks before it gives up on a plan that keeps changing.
    static let looks = 3

    /// Looks, and lets `add` put in what was seen. Only when that says it is something else by then does
    /// it look again. Every error goes straight to the caller, as another look would not help.
    public static func adding<T: Sendable>(in session: EditorSession, cards: [EntityID]? = nil, orFewer: Bool = false,
                                           isolation: isolated (any Actor)? = #isolation, _ add: (ShotsToCut) async throws -> T?) async throws -> T {
        for _ in 0..<looks {
            try Task.checkCancellation()
            if let done = try await add(try await look(in: session, cards: cards, orFewer: orFewer)) { return done }
        }
        throw EditorError(.conflict, "the takes of the plan changed each time their files were looked for, so nothing was added; call plan.addToCut again when nobody is changing them")
    }
}

private extension EditorSession {
    /// The comparison and the edit are one step of the session: nothing comes in between.
    func add(_ look: ShotsToCut, ifRevision: Int?, dryRun: Bool) throws -> ShotsToCut.Added? {
        // Someone with an old picture of the project is told that first.
        try checkCaller(ifRevision: ifRevision, dryRun: dryRun)
        let now = project.filmedShots(), waiting = Dictionary(now.waiting.map { ($0.card.id, $0) }) { first, _ in first }
        func still(_ seen: [FilmedShots.Waiting]) -> [FilmedShots.Waiting]? {
            let same = seen.compactMap { shot in waiting[shot.card.id].flatMap { $0.shows(theSameAs: shot) ? $0 : nil } }
            return same.count == seen.count ? same : nil
        }
        guard let here = still(look.here), let away = still(look.away), !look.every || here.count + away.count == now.waiting.count else { return nil }
        let result = try apply([AddShotsToCut(cards: here.map(\.card.id), takes: here.map(\.take.id))], ifRevision: ifRevision, dryRun: dryRun)
        guard let done = try result.applied.first?.decoded(stored: true) as? AddShotsToCut else { throw EditorError(.io, "the added shots can't be read back") }
        let shots = zip(done.cards ?? [], done.clips).compactMap { card, clip in waiting[card].map { (shot: $0, clip: clip) } }
        return ShotsToCut.Added(result: result, shots: shots, away: away.sorted { $0.number < $1.number }, unfit: now.unfit)
    }
}

extension EditorError {
    /// Someone opened another project between what the person did and its turn.
    public static let otherProject = invalid("Another project is open now, so nothing was changed")
}

extension ToolCatalog {
    /// The command says which shots; only here is it known which files this Mac has.
    static let shotsToCutTool = Tool("plan.addToCut", .write, """
        Put the filmed plan into the cut in one step: the first accepted take of every card that has footage and no clip in the cut, in plan order, at the end of the main track, \
        with the take's in and out and its card. What is in the cut already stays where it is. Cards whose file is not on this Mac, or whose footage has no picture or less than a frame, \
        are left out and named in leftOut with the reason. dryRun tells what it would add.
        """, [
        Parameter("cards", .array(.id), "Only these cards; default every one that waits"),
    ] + writeOptions) { editor, args in
        let session = try await editor.requireSession(), cards = try args.strings("cards")?.map { EntityID($0) }
        let revision = try args.int("ifRevision"), dry = try args.bool("dryRun") ?? false
        let added = try await ShotsToCut.adding(in: session, cards: cards) { try await $0.add(in: editor, ifRevision: revision, dryRun: dry) }
        guard case .object(var out) = try JSONValue(encoding: added.result) else { return .null }
        func entry(_ card: PlanCard, _ number: Int, _ file: MediaAsset?, _ more: [String: JSONValue]) -> JSONValue {
            .object(["card": .string(card.id.raw), "number": .number(Double(number)), "media": file.map { .string($0.id.raw) } ?? .null].merging(more) { $1 })
        }
        func left(_ card: PlanCard, _ number: Int, _ file: MediaAsset?, _ why: String) -> JSONValue {
            entry(card, number, file, ["name": file.map { .string($0.name) } ?? .null, "why": .string(why)])
        }
        out["added"] = .array(added.shots.map { entry($0.shot.card, $0.shot.number, $0.shot.asset, ["clip": .string($0.clip.raw)]) })
        out["leftOut"] = .array(added.away.map { left($0.card, $0.number, $0.asset, "its file is not on this Mac") }
                                + (cards != nil ? [] : added.unfit.map { left($0.card, $0.number, $0.asset, "it \($0.words)") }))
        return .object(out)
    }
}
