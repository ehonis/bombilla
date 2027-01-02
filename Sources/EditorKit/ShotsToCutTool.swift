import EditorCore
import Foundation

extension MediaAsset {
    /// Whether there is anything to show of it on this Mac: the original, or its preview.
    func isHere(package: URL) -> Bool { layer != nil || original(package: package) != nil || Previews.made(self, package: package) != nil }
}

extension ToolCatalog {
    /// The command says which shots; only here is it known which files this Mac has.
    static let shotsToCutTool = Tool("plan.addToCut", .write, """
        Put the filmed plan into the cut in one step: the first accepted take of every card that has footage and no clip in the cut, in plan order, at the end of the main track, \
        with the take's in and out and its card. What is in the cut already stays where it is. Cards whose file is not on this Mac are left out and named in leftOut. dryRun tells what it would add.
        """, [
        Parameter("cards", .array(.id), "Only these cards; default every one that waits"),
    ] + writeOptions) { editor, args in
        let session = try await editor.requireSession(), p = await session.project
        var waiting = p.shotsToAdd()
        if let only = try args.strings("cards") {
            for id in only {
                _ = try p.cardIndex(EntityID(id))
                guard waiting.contains(where: { $0.card.id.raw == id }) else {
                    throw EditorError.invalid("card \(id) has a clip in the cut already, or no accepted take with a picture; see plan.compare", parameter: "cards")
                }
            }
            waiting.removeAll { !only.contains($0.card.id.raw) }
        }
        guard !waiting.isEmpty else {
            throw EditorError.invalid(p.plan.isEmpty ? "the plan has no cards yet; plan.add makes them" : "no card waits for the cut: each has a clip there or no accepted take; plan.attach gives a card footage")
        }
        let here = waiting.filter { $0.asset.isHere(package: session.url) }
        let away = waiting.filter { shot in !here.contains { $0.card.id == shot.card.id } }
        guard !here.isEmpty else {
            throw EditorError(.notFound, "none of the files is on this Mac: \(Set(away.map(\.asset.name)).sorted().joined(separator: ", ")); find them with footage.find or media.relink")
        }
        let r = try await session.apply([AddShotsToCut(cards: here.map(\.card.id))], ifRevision: try args.int("ifRevision"), dryRun: try args.bool("dryRun") ?? false)
        guard case .object(var out) = try JSONValue(encoding: r) else { return .null }
        out["added"] = .array(here.map { .object(["card": .string($0.card.id.raw), "number": .number(Double($0.number)), "media": .string($0.asset.id.raw)]) })
        out["leftOut"] = .array(away.map { .object(["card": .string($0.card.id.raw), "number": .number(Double($0.number)), "media": .string($0.asset.id.raw), "name": .string($0.asset.name), "why": .string("its file is not on this Mac")]) })
        return .object(out)
    }
}
