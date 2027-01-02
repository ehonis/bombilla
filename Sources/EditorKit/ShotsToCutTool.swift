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
        /// What the cut got, in its order, with the clip of each.
        public var shots: [(shot: FilmedShots.Waiting, clip: EntityID)]
    }

    private let session: EditorSession
    private let filmed: FilmedShots
    private let here: [FilmedShots.Waiting]
    /// Left out, as its file is not on this Mac.
    public let away: [FilmedShots.Waiting]
    /// Left out, as its footage can't be a shot.
    public var unfit: [FilmedShots.Unfit] { filmed.unfit }

    /// Without `cards` it is every shot that waits. With `orFewer` those of them that no longer wait
    /// are passed over, for a list that was true when the button was pressed.
    public static func look(in session: EditorSession, cards: [EntityID]? = nil, orFewer: Bool = false) async throws -> ShotsToCut {
        let p = await session.project
        var filmed = p.filmedShots()
        let all = filmed
        if let cards {
            if !orFewer {
                for id in cards {
                    _ = try p.cardIndex(id)
                    guard filmed.waiting.contains(where: { $0.card.id == id }) else {
                        throw EditorError.invalid("card \(id) has a clip in the cut already, or no accepted take with a picture; see plan.compare", parameter: "cards")
                    }
                }
            }
            filmed.waiting.removeAll { !cards.contains($0.card.id) }
        }
        guard !filmed.waiting.isEmpty else {
            let unfit = filmed.unfit.map { " Shot \($0.number) \($0.words)." }.joined()
            throw EditorError.invalid(p.plan.isEmpty ? "the plan has no cards yet; plan.add makes them" : "no card waits for the cut: each has a clip there or no accepted take; plan.attach gives a card footage.\(unfit)")
        }
        let package = session.url, waiting = filmed.waiting
        let there = await Task.detached { waiting.map { $0.asset.isHere(package: package) } }.value
        let here = zip(waiting, there).filter(\.1).map(\.0), away = zip(waiting, there).filter { !$0.1 }.map(\.0)
        guard !here.isEmpty else {
            throw EditorError(.notFound, "none of the files is on this Mac: \(Set(away.map(\.asset.name)).sorted().joined(separator: ", ")); find them with footage.find or media.relink")
        }
        return ShotsToCut(session: session, filmed: all, here: here, away: away)
    }

    /// Puts them in, in one step. Nil when the plan gives these cards something else by now: look again.
    /// With another project open nothing is changed in either.
    public func add(in editor: Editor, ifRevision: Int? = nil, dryRun: Bool = false) async throws -> Added? {
        guard await editor.session === session else { throw EditorError.otherProject }
        let command = AddShotsToCut(cards: here.map(\.card.id), takes: here.map(\.take.id)), result: ApplyResult
        do { result = try await session.apply([command], ifRevision: ifRevision, dryRun: dryRun) } catch {
            if ifRevision == nil, await session.project.filmedShots() != filmed { return nil }
            throw error
        }
        guard let done = try result.applied.first?.decoded(stored: true) as? AddShotsToCut else { return Added(result: result, shots: []) }
        let shots = zip(done.cards ?? [], done.clips).compactMap { card, clip in here.first { $0.card.id == card }.map { ($0, clip) } }
        return Added(result: result, shots: shots)
    }
}

extension EditorError {
    /// Someone opened another project between what the person did and its turn.
    static let otherProject = invalid("Another project is open now, so nothing was changed")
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
        while true {
            let shots = try await ShotsToCut.look(in: session, cards: cards)
            guard let added = try await shots.add(in: editor, ifRevision: revision, dryRun: dry) else { continue }
            guard case .object(var out) = try JSONValue(encoding: added.result) else { return .null }
            func entry(_ card: PlanCard, _ number: Int, _ file: MediaAsset?, _ more: [String: JSONValue]) -> JSONValue {
                .object(["card": .string(card.id.raw), "number": .number(Double(number)), "media": file.map { .string($0.id.raw) } ?? .null].merging(more) { $1 })
            }
            func left(_ card: PlanCard, _ number: Int, _ file: MediaAsset?, _ why: String) -> JSONValue {
                entry(card, number, file, ["name": file.map { .string($0.name) } ?? .null, "why": .string(why)])
            }
            out["added"] = .array(added.shots.map { entry($0.shot.card, $0.shot.number, $0.shot.asset, ["clip": .string($0.clip.raw)]) })
            out["leftOut"] = .array(shots.away.map { left($0.card, $0.number, $0.asset, "its file is not on this Mac") }
                                    + (cards != nil ? [] : shots.unfit.map { left($0.card, $0.number, $0.asset, "it \($0.words)") }))
            return .object(out)
        }
    }
}
