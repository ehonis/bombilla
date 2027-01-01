import EditorCore
import Foundation

/// Reading the plan, holding the cut against it, and comments. The changes
/// are commands (PlanCommands.swift, CommentCommands.swift).
extension ToolCatalog {
    static let planTools: [Tool] = [
        Tool("plan.get", .read, "The plan: its cards in order with what each has (missing: still to shoot; filmed: checked off, waiting for footage; footage: attached but not in the cut; inCut; suggested: an agent proposed it), their clips and takes. number is the shot number, absent on suggestions. index is the zero-based place for plan_move.") { editor, _ in
            let p = await (try await editor.requireSession()).project
            let r = p.comparePlan()
            return .object([
                "target": r.target.map { .number($0.seconds) } ?? .null,
                "cards": .array(r.rows.enumerated().map { i, row in
                    var o = card(row, i)
                    let c = row.card
                    for (k, v) in [("shot", c.shot), ("camera", c.camera), ("feel", c.feel), ("notes", c.notes)] where !v.isEmpty { o[k] = .string(v) }
                    if c.mustHave { o["mustHave"] = .bool(true) }
                    if let s = c.suggested { o["suggested"] = .string(s); o["by"] = .string(c.by ?? "person") }
                    if !row.clips.isEmpty { o["clips"] = .array(row.clips.map { .string($0.raw) }) }
                    if !c.takes.isEmpty { o["takes"] = .array(c.takes.map { take($0, p) }) }
                    return .object(o)
                }),
                "missing": .array(r.missing.map { .string($0.card.id.raw) }),
                "missingMustHaves": .array(r.missing.filter(\.card.mustHave).map { .string($0.card.id.raw) }),
            ])
        },
        Tool("plan.compare", .read, "Hold the cut against the plan: for each card its planned and actual place and length, cards that come at another point than planned, cards with nothing in the cut, and main-track clips no card asked for.") { editor, _ in
            let p = await (try await editor.requireSession()).project
            let r = p.comparePlan()
            return .object([
                "summary": .string(r.summary),
                "target": r.target.map { .number($0.seconds) } ?? .null,
                "estimatedLength": .number(r.estimatedLength.seconds),
                "plannedLength": .number(r.plannedLength.seconds), "cutLength": .number(r.cutLength.seconds),
                "cards": .array(r.rows.enumerated().filter { $1.state != .suggested }.map { i, row in
                    var o = card(row, i)
                    o["plannedStart"] = .number(row.plannedStart.seconds)
                    if let s = row.start { o["start"] = .number(s.seconds); o["length"] = .number(row.length.seconds) }
                    if let d = row.difference { o["difference"] = .number(d.seconds) }
                    if row.moved { o["outOfOrder"] = .bool(true) }
                    return .object(o)
                }),
                "missing": .array(r.missing.map { .string($0.card.id.raw) }),
                "notInCut": .array(r.rows.filter { $0.state == .footage }.map { .string($0.card.id.raw) }),
                "unplannedClips": .array(r.unplanned.map { .string($0.raw) }),
            ])
        },
        Tool("plan.match", .read, "Footage that might fit the cards without any: for each, the free media files whose name or spoken words share the most with the card, and the files no card uses. Words are only a hint: look at the pictures (frame_captureSource), then plan_attach with suggest and a reason. A good file nobody planned: plan_add with suggest, then plan_attach.", [
            Parameter("card", .id, "Only this card; default every card without footage"),
        ]) { editor, args in
            let p = await (try await editor.requireSession()).project
            let only = try args.string("card").map { EntityID($0) }
            if let only { _ = try p.cardIndex(only) }
            let used = Set(p.plan.flatMap(\.takes).filter { $0.suggested == nil }.map(\.asset))
            let free = p.media.filter { $0.layer == nil && $0.info.video != nil && !used.contains($0.id) }
            var said: [EntityID: Set<String>] = [:]
            for t in p.transcripts { said[t.asset, default: []].formUnion(t.words.flatMap { words($0.text) }) }
            return .object([
                "cards": .array(p.comparePlan().rows.filter { row in only == nil ? [.missing, .filmed].contains(row.state) : row.card.id == only }.map { row in
                    let c = row.card, wanted = words([c.what, c.shot, c.camera, c.notes].joined(separator: " "))
                    let hits = free.map { a in (a, words(a.name).union(said[a.id] ?? []).intersection(wanted)) }.filter { !$1.isEmpty }
                        .sorted { $0.1.count > $1.1.count }
                    return .object(["id": .string(c.id.raw), "what": .string(c.what), "candidates": .array(hits.prefix(5).map { a, shared in
                        .object(["media": .string(a.id.raw), "name": .string(a.name), "duration": .number(a.info.duration.seconds),
                                 "sharedWords": .array(shared.sorted().map { .string($0) })])
                    })])
                }),
                "unusedMedia": .array(free.map { .object(["media": .string($0.id.raw), "name": .string($0.name), "duration": .number($0.info.duration.seconds)]) }),
            ])
        },
        Tool("plan.checklist", .manage, "The plan as a plain checklist for the day of the shoot. With a path it is written as a web page (.html, opens on a phone, no connection needed) or as text (.txt or .md); without one the text is returned.", [
            Parameter("path", .string, "File to write, ending in .html, .txt or .md"),
            Parameter("open", .boolean, "Only the cards still to shoot; default every card"),
        ]) { editor, args in
            let p = await (try await editor.requireSession()).project
            let rows = p.comparePlan().rows.filter { $0.state != .suggested }
            guard !rows.isEmpty else { throw EditorError.invalid("the plan has no cards yet; plan_add makes them") }
            let onlyOpen = try args.bool("open") ?? false
            let list = Checklist(name: p.name, id: p.id.raw, rows: rows.filter { !onlyOpen || $0.toShoot })
            guard let path = try args.string("path") else { return .object(["text": .string(list.text)]) }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let page = ["html", "htm"].contains(url.pathExtension.lowercased())
            guard page || ["txt", "md"].contains(url.pathExtension.lowercased()) else {
                throw EditorError.invalid("the file ends in .html, .txt or .md", parameter: "path")
            }
            do { try Data((page ? list.html : list.text).utf8).write(to: url, options: .atomic) }
            catch { throw EditorError(.io, "could not write \(url.path): \(error.localizedDescription)", parameter: "path") }
            return .object(["path": .string(url.path), "cards": .number(Double(list.rows.count))])
        },
        Tool("comment.list", .read, "Comments pinned to the cut in timeline order, then comments on plan cards in story order. Open ones are requests or questions: deal with them, answer (comment_reply), and resolve what is done.", [
            Parameter("resolved", .boolean, "Also the resolved ones"),
        ]) { editor, args in
            let p = await (try await editor.requireSession()).project
            let all = try args.bool("resolved") ?? false
            let placed = p.comments.filter { all || !$0.resolved }.map { ($0, p.place(of: $0)) }.sorted { $0.1.range.start < $1.1.range.start }
            var comments: [JSONValue] = placed.map { c, at in
                var o: [String: JSONValue] = ["id": .string(c.id.raw), "text": .string(c.text), "by": .string(c.by ?? "person"),
                                              "time": .number(at.range.start.seconds), "resolved": .bool(c.resolved)]
                if !at.range.isEmpty { o["to"] = .number(at.range.end.seconds) }
                if let clip = c.pin?.clip, at.there { o["clip"] = .string(clip.raw) }
                if !at.there { o["cutOut"] = .string("what it was about is no longer in the cut; time is where it was put") }
                if !c.replies.isEmpty { o["replies"] = .array(c.replies.map { .object(["by": .string($0.by ?? "person"), "text": .string($0.text)]) }) }
                return .object(o)
            }
            for card in p.plan {
                for c in card.comments where all || !c.resolved {
                    comments.append(.object(["id": .string(c.id.raw), "card": .string(card.id.raw), "text": .string(c.text),
                                             "by": .string(c.by ?? "person"), "resolved": .bool(c.resolved),
                                             "replies": .array(c.replies.map { .object(["by": .string($0.by ?? "person"), "text": .string($0.text)]) })]))
                }
            }
            return .object(["comments": .array(comments)])
        },
    ]

    private static func card(_ row: PlanComparison.Row, _ i: Int) -> [String: JSONValue] {
        var o: [String: JSONValue] = ["id": .string(row.card.id.raw), "index": .number(Double(i)), "what": .string(row.card.what), "state": .string(row.state.rawValue)]
        if let n = row.number { o["number"] = .number(Double(n)) }
        o["shotOnDay"] = .bool(row.card.shotOnDay)
        if let ref = row.card.reference { o["reference"] = .string(ref) }
        if let l = row.card.length { o["target"] = .number(l.seconds) }
        return o
    }

    private static func take(_ t: PlanCard.Take, _ p: Project) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(t.id.raw), "media": .string(t.asset.raw), "from": .number(t.from.seconds), "to": .number(t.to.seconds)]
        if let a = try? p.asset(t.asset) { o["name"] = .string(a.name) }
        if let s = t.suggested { o["suggested"] = .string(s); o["by"] = .string(t.by ?? "person") }
        return .object(o)
    }

    /// The words worth comparing: lower case, four letters or more.
    static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 && !["with", "from", "that", "this", "then", "into", "over", "shot"].contains($0) })
    }
}

extension PlanComparison {
    /// "5 cards, 2 missing (1 must-have) · planned 0:24, cut 0:31"
    public var summary: String {
        let own = rows.filter { $0.state != .suggested }
        guard !own.isEmpty || target != nil else { return "No plan yet" }
        var parts = ["\(own.count) card\(own.count == 1 ? "" : "s")"]
        if !missing.isEmpty {
            let must = missing.filter(\.card.mustHave).count
            parts.append("\(missing.count) missing" + (must > 0 ? " (\(must) must-have)" : ""))
        }
        let filmed = own.filter { $0.state == .filmed }.count
        if filmed > 0 { parts.append("\(filmed) filmed") }
        let waiting = own.filter { $0.state == .footage }.count, moved = own.filter(\.moved).count
        if waiting > 0 { parts.append("\(waiting) not in the cut") }
        if moved > 0 { parts.append("\(moved) out of order") }
        if !unplanned.isEmpty { parts.append("\(unplanned.count) unplanned clip\(unplanned.count == 1 ? "" : "s")") }
        func short(_ t: Time) -> String {
            let s = Int(t.seconds.rounded())
            return "\(s / 60):" + (s % 60 < 10 ? "0" : "") + "\(s % 60)"
        }
        var lengths = estimatedLength == plannedLength ? "planned " : "estimated "
        lengths += short(estimatedLength)
        if let target { lengths += " of " + short(target) }
        lengths += ", cut " + short(cutLength)
        if let target, cutLength > target { lengths += " (+" + short(cutLength - target) + ")" }
        return parts.joined(separator: ", ") + " · " + lengths
    }
}

/// The plan to take along on the day: ticks, no pictures, nothing to load.
struct Checklist {
    var name: String
    var id: String
    /// Cards with their number in the plan.
    var rows: [PlanComparison.Row]

    private var count: String {
        let open = rows.filter(\.toShoot)
        let must = open.filter(\.card.mustHave).count
        return "\(open.count) of \(rows.count) to film" + (must > 0 ? ", \(must) must-have" : "")
    }

    private func how(_ c: PlanCard) -> String {
        let length = c.length.map { "\(($0.seconds * 10).rounded() / 10)".replacingOccurrences(of: ".0", with: "") + " s" }
        return [c.shot, c.camera, length ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var text: String {
        var out = ["\(name): \(count)", ""]
        for r in rows {
            guard let n = r.number else { continue }
            let c = r.card
            out.append("- [\(r.toShoot ? " " : "x")] \(n). \(c.what)" + (c.mustHave ? " (MUST HAVE)" : ""))
            for line in [how(c), c.feel.isEmpty ? "" : "Feel: \(c.feel)", c.notes] where !line.isEmpty {
                out.append("      " + line.replacingOccurrences(of: "\n", with: "\n      "))
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    var html: String {
        func e(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "\n", with: "<br>")
        }
        let items = rows.compactMap { r -> String? in
            guard let n = r.number else { return nil }
            let c = r.card
            var s = "<li><label><input type=\"checkbox\" id=\"\(e(c.id.raw))\"\(r.toShoot ? "" : " checked")><div><b>\(n). \(e(c.what))</b>"
            if c.mustHave { s += " <em>must have</em>" }
            for (kind, line) in [("how", how(c)), ("feel", c.feel), ("notes", c.notes)] where !line.isEmpty { s += "<p class=\"\(kind)\">\(e(line))</p>" }
            return s + "</div></label></li>"
        }
        return """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(e(name))</title>
        <style>
        :root { color-scheme: light dark }
        body { font: 17px/1.4 -apple-system, system-ui, sans-serif; margin: 0 auto; max-width: 40em; padding: 16px 16px 60px }
        h1 { font-size: 22px; margin: 8px 0 2px } header p { margin: 0 0 12px; opacity: .65 }
        ul { list-style: none; margin: 0; padding: 0 } li { border-top: 1px solid #8884 }
        label { display: flex; gap: 14px; padding: 14px 0 } input { width: 26px; height: 26px; flex: none; margin: 0 }
        p { margin: 3px 0 0 } .how { opacity: .75 } .feel { font-style: italic }
        em { font: 600 12px/1 system-ui; color: #fff; background: #c2410c; border-radius: 4px; padding: 3px 6px; white-space: nowrap }
        input:checked + div { opacity: .45 } input:checked + div b { text-decoration: line-through }
        </style></head><body>
        <header><h1>\(e(name))</h1><p>\(count)</p></header>
        <ul>
        \(items.joined(separator: "\n"))
        </ul>
        <script>
        // Ticks survive closing the page, where the phone allows it.
        try { for (const b of document.querySelectorAll("input")) {
          const k = "\(e(id))/" + b.id, was = localStorage.getItem(k);
          if (was) b.checked = was == "1";
          b.onchange = () => localStorage.setItem(k, b.checked ? "1" : "0");
        } } catch {}
        </script>
        </body></html>

        """
    }
}
