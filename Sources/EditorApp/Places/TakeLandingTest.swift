import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func testTakeAtPlayhead(_ check: (String, Bool, String) -> Void) async throws {
        guard let p = project, let main = p.tracks.first(where: { $0.kind == .main }), let first = main.clips.first,
              let shot = p.plan.last, let take = shot.takes.first, var file = try? p.asset(take.asset) else {
            return check("a take for Make room", false, "")
        }
        let mode = timelineSettings.landing, head = timeline.playhead
        defer {
            try? runtime.editor.settings.update { $0.timeline.landing = mode }
            timeline.go(to: head)
            go(to: .plan, tab: "Board")
        }
        try runtime.editor.settings.update { $0.timeline.landing = .makeRoom }
        file.marks = TimeRange(start: take.from, duration: take.to - take.from)
        let middle = first.start + Time(seconds: first.duration.seconds / 2).snapped(to: p.settings.frameRate)
        func spans() -> [[Time]] {
            project?.tracks.first { $0.id == main.id }?.clips.map { [$0.start, $0.duration, $0.sourceStart, $0.sourceDuration] } ?? []
        }
        for (whereAt, at) in [("inside a clip", middle), ("past the end", p.duration + Time(seconds: 2))] {
            go(to: .edit)
            timeline.go(to: at)
            if let session = openSession { await addAtPlayhead([file], in: session) }
            let library = spans()
            guard project != p else { return check("library placement \(whereAt)", false, "") }
            _ = try await call("history.undo", [:])
            _ = await until { self.project == p }
            go(to: .plan, tab: "Board")
            let before = revision
            timeline.go(to: at)
            if let session = openSession { await addTake(take.id, of: shot.id, in: session) }
            let added = timeline.selection.first.flatMap { clip(project, $0) }
            check("Make room places the shot like the library \(whereAt)",
                  added?.start == at && added?.card == shot.id && spans() == library && revision == before + 1,
                  "\(at.seconds) vs \(String(describing: added?.start.seconds))")
            if project != p { _ = try await call("history.undo", [:]) }
            check("one undo restores the shot and cut \(whereAt)", await until { self.project == p }, "")
        }
    }
}
