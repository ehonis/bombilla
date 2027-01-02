import AppKit
import EditorCore
import EditorKit

/// Titles, sounds and markers that go with their shot, as the switch beside
/// Snapping says. The working out is `Follow`'s; here it is turned on for what
/// the person does in the window, and shown before the mouse lets go.
extension MainWindowController {
    /// Runs an edit of the person with the switch's word on it. An agent's
    /// edit says itself whether anything follows, with `follow`.
    func byHand<T>(_ work: () async throws -> T) async rethrows -> T {
        let now = EditContext.current
        guard now.author.kind == .person else { return try await work() }
        // All else that is known of the caller stays.
        var mine = now
        mine.follows = timelineSettings.follow
        return try await EditContext.$current.withValue(mine, operation: work)
    }

    /// What an edit by hand could not take along, when it says so.
    func sayStayed(_ done: JSONValue) { sayStayed(done["stayed"]?.stringValue) }
    func sayStayed(_ what: String?) { if let what { show(what) } }

    /// Several things at once, one under the other.
    func say(_ some: [String?]) {
        let all = some.compactMap { $0 }
        if !all.isEmpty { show(all.joined(separator: "\n")) }
    }

    /// The film in the window, which is not always the one that is open: that
    /// is loaded a moment later.
    var film: EditContext.Film? { shownSession.flatMap { s in project.map { .init(s, $0) } } }

    /// Starts an edit the person makes now, by a key or a click. It is for the
    /// film they see (`film`, or the one they saw when they picked something):
    /// when another is open by the time it is done, it changes nothing and says so.
    @discardableResult
    func start(for seen: EditContext.Film? = nil, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        var mine = EditContext.current
        mine.film = seen ?? film
        return EditContext.$current.withValue(mine) { Task { await work() } }
    }

    /// Whether it is on for the edit that runs now: a tool of the window can be an agent's call.
    var handFollows: Bool { EditContext.current.author.kind == .person && timelineSettings.follow }

    func followTool() -> Tool {
        let w = AppBox(value: self)
        return Tool("ui.follow", .manage, "Whether titles, sounds and markers go with the shot they lie on when the person moves, trims or deletes shots of the main track. The button beside Snapping. Your own edits ask for it with follow. To page along with playback use ui.followPlayhead.", [
            Parameter("on", .boolean, "Omit to switch it"),
        ]) { editor, args in
            let on = try args.bool("on")
            try editor.settings.update { $0.timeline.follow = on ?? !$0.timeline.follow }
            return try await MainActor.run { w.value.dragSettingsChanged(); return try JSONValue(encoding: w.value.timelineSettings) }
        }
    }
}

extension TimelineView {
    var follows: Bool { owner?.timelineSettings.follow ?? true }

    /// An edge that is trimmed stays under the mouse, and everything behind it
    /// is drawn where it was: what follows its shot too.
    func drawnLater(_ c: Clip) -> Bool { plan?.shift != nil && plan?.follow.clips[c.id.raw] != nil }

    /// The markers where they are drawn meanwhile.
    func withMarkersDrawn(_ p: Project) -> Project {
        guard let plan, let by = plan.shift?.by, !plan.follow.markers.isEmpty else { return p }
        var q = p
        for i in q.markers.indices where plan.follow.markers[q.markers[i].id.raw] != nil { q.markers[i].time = q.markers[i].time + by }
        q.markers.sort { $0.time < $1.time }
        return q
    }
}
