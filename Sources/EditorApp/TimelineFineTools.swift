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
        let plan = try HandEdit.nudge(held, frames: frames, in: await session.project)
        if let why = plan.why { throw EditorError.invalid(why) }
        let done = await perform(plan.commands, in: session)
        return .object(["moved": .bool(done)])
    }
}
