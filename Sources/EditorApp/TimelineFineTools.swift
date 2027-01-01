import AppKit
import EditorCore
import EditorKit

/// The marks and the nudge keys, as tools.
extension MainWindowController {
    func fineTools() -> [Tool] {
        let w = AppBox(value: self)
        return [
            Tool("ui.mark", .manage, "Set the in and out marks on the timeline's ruler (I and O), or clear them (⌥X). An in mark alone reaches to the end of the film, an out mark alone from its start. Loop, ui.deleteRange and a comment at the playhead work on the marked range. Returns it.", [
                Parameter("in", .seconds, "Where the range starts"),
                Parameter("out", .seconds, "Where it ends"),
                Parameter("clear", .boolean, "Take both marks away"),
            ]) { _, args in
                let a = try args.time("in"), b = try args.time("out"), clear = try args.bool("clear") ?? false
                return try await MainActor.run {
                    let t = w.value.timeline
                    if clear { t.markedRange = nil } else if a != nil || b != nil { try t.mark(in: a, out: b) } else {
                        throw EditorError.invalid("give in, out or clear")
                    }
                    return .object(["markedRange": t.markedRange.map { .object(["start": .number($0.start.seconds), "end": .number($0.end.seconds)]) } ?? .null])
                }
            },
            Tool("ui.nudge", .write, "Move the selected clips, or the given ones, by whole frames as , and . do: on the main track a clip that touches others slides between them, other clips move by themselves.", [
                Parameter("frames", .integer, "Negative is earlier", required: true),
                Parameter("ids", .array(.id), "Clip ids; default the selection"),
            ]) { _, args in
                let n = try args.int("frames") ?? 0, ids = (try args.strings("ids")).map { Set($0.map { EntityID($0) }) }
                return try await w.value.nudge(ids, n)
            },
        ]
    }

    private func nudge(_ given: Set<EntityID>?, _ frames: Int) async throws -> JSONValue {
        guard let session = openSession else { throw EditorError.invalid("Open or create a project first") }
        let held = given ?? timeline.selection
        guard !held.isEmpty else { throw EditorError.invalid("Select clips first") }
        guard frames != 0 else { throw EditorError.invalid("frames must not be 0", parameter: "frames") }
        try await edit(in: session) { p in
            let plan = try HandEdit.nudge(held, frames: frames, in: p)
            if let why = plan.why { throw EditorError.invalid(why) }
            return plan.commands
        }
        return .object(["moved": .bool(true)])
    }

    // MARK: what a key takes away

    /// Delete with nothing selected: the marked range, where the person sees all of it.
    func cutMarked() {
        guard let m = timeline.markedRange else { return show("No range is marked: press I and O") }
        guard timeline.sees(m) else {
            show("Nothing was cut: \(Self.span(m.start, m.end)) is marked, and not in view", button: ("Show it", { [weak self] in
                guard let self, let m = timeline.markedRange else { return }
                timeline.bring(m)
            }))
            return NSSound.beep()
        }
        Task {
            do { _ = try await deleteRange(m.start, m.end) } catch {
                show((error as? EditorError)?.message ?? "\(error)")
                NSSound.beep()
            }
        }
    }

    /// Cuts the marked range, or the given one, out of every open track in one step and says so.
    func deleteRange(_ a: Time?, _ b: Time?) async throws -> JSONValue {
        guard let session = openSession, let version = project?.version ?? project?.id else { throw EditorError.invalid("Open or create a project first") }
        let marks = timeline.markedRange
        guard let from = a ?? marks?.start, let until = b ?? marks?.end, from < until else {
            throw EditorError.invalid("No range is marked: press I and O, or give start and end")
        }
        var to = until, closed = false
        try await edit(in: session) { p in
            guard p.version ?? p.id == version else { throw EditorError.invalid("Another version is open now, so nothing was cut") }
            to = Time.min(until, p.duration)
            guard from < to else { throw EditorError.invalid("The film ends before \(Self.short(from)), so nothing was cut") }
            closed = p.tracks.contains(where: \.locked)
            guard p.tracks.contains(where: { !$0.locked }) else { throw EditorError.invalid("Every track is locked, so nothing was cut") }
            return [DeleteRange(start: from, end: to, allTracks: true)]
        }
        // What was marked is gone, or lies elsewhere now.
        timeline.markedRange = nil
        show("Cut \(Self.span(from, to)) from every track\(closed ? " that is not locked" : "")")
        return .object(["start": .number(from.seconds), "end": .number(to.seconds)])
    }

    /// Keys that cut at the playhead or take clips away: what they do is in view when they do it.
    func showWhatIsCut(_ tool: String, _ args: JSONValue?) {
        switch tool {
        case "clip.remove": if !timeline.selection.isEmpty { timeline.reveal(timeline.selection) }
        case "ui.split", "timeline.split", "timeline.deleteToEdge": timeline.reveal([], upTo: timeline.playhead)
        default: break
        }
    }

    /// "5.00", "1:05.00"
    private static func short(_ t: Time) -> String {
        let s = (t.seconds * 100).rounded() / 100, m = Int(s) / 60
        return m == 0 ? String(format: "%.2f", s) : String(format: "%d:%05.2f", m, s - Double(m * 60))
    }

    private static func span(_ a: Time, _ b: Time) -> String { "\(short(a)) to \(short(b))" }
}
