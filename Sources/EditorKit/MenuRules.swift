import EditorCore

extension Project {
    /// Whether an edit from the menus would do something: false on a locked
    /// track, for a clip of another project, with the playhead beside every
    /// clip or no room to move. Read from the project in one pass, as menus ask
    /// for every item each time they open; trying the edits on a copy took
    /// 72 ms with 500 clips selected. `MenuRulesTests` holds these rules to
    /// what the commands do.
    ///
    /// `clips` are the ids the edit is for, `playhead` the time it happens at,
    /// `on` the tracks picked for a split.
    public func takes(_ tool: String, clips ids: Set<EntityID> = [], at playhead: Time = .zero, on picked: [EntityID] = [], _ args: JSONValue? = nil) -> Bool {
        let now = playhead.snapped(to: settings.frameRate), main = tracks.first { $0.kind == .main }
        switch tool {
        case "timeline.split":
            let on = picked.isEmpty ? [main] : picked.map { id in tracks.first { $0.id == id } }
            return on.allSatisfy { $0?.locked == false } && on.contains { t in t?.clipIndex(containing: now).map { t!.clips[$0].start < now } == true }
        case "timeline.deleteToEdge":
            // At a cut, "left" means the clip that ends there.
            return main?.locked == false && main?.clipIndex(containing: args?["side"] == .string("left") ? now - Time(ticks: 1) : now) != nil
        case "clip.freezeFrame":
            guard let main, !main.locked, let i = main.clipIndex(containing: now), let a = try? asset(main.clips[i].asset) else { return false }
            return !a.isImage && (a.info.video?.frameRate ?? 0) > 0
        case "timeline.closeGaps":
            return main?.locked == false && zip(main!.clips, [.zero] + main!.clips.map(\.end)).contains { $0.start != $1 }
        case "version.add": return versions.count < 26
        case "clip.remove", "clip.duplicate", "clip.copyTo", "clip.nudge", "ui.nudge", "clip.setSpeed", "clip.detachAudio":
            return takes(tool, each: ids, at: now, args)
        default: return true
        }
    }

    private func takes(_ tool: String, each ids: Set<EntityID>, at now: Time, _ args: JSONValue?) -> Bool {
        let touched = tracks.map { t in (track: t, clips: t.clips.filter { ids.contains($0.id) }) }.filter { !$0.clips.isEmpty }
        // Every one of them is here, and none is on a locked track.
        guard !ids.isEmpty, touched.reduce(0, { $0 + $1.clips.count }) == ids.count, !touched.contains(where: \.track.locked) else { return false }
        switch tool {
        case "clip.copyTo":
            let first = touched.map { $0.clips[0].start }.min()!
            return touched.allSatisfy { t, clips in
                t.kind == .main || Self.fit(t.clips.map(\.range) + clips.map { TimeRange(start: now + ($0.start - first), duration: $0.duration) })
            }
        case "clip.nudge", "ui.nudge":
            guard let frames = args?["frames"]?.doubleValue, frames != 0 else { return false }
            let by = Time(ticks: settings.frameRate.frameDuration.ticks * Int64(frames))
            return touched.allSatisfy { t, _ in
                // The window slides touching main-track clips between their neighbors.
                if tool == "ui.nudge", t.kind == .main,
                   zip(t.clips, t.clips.dropFirst()).contains(where: { a, b in a.end == b.start && ids.contains(a.id) != ids.contains(b.id) }) {
                    let moving = ids.intersection(t.clips.map(\.id))
                    return (try? HandEdit.slide(moving, by: by, in: self).by) == by
                }
                return Self.fit(t.clips.map { ids.contains($0.id) ? TimeRange(start: $0.start + by, duration: $0.duration) : $0.range })
            }
        case "clip.setSpeed":
            guard let speed = args?["speed"]?.doubleValue, speed > 0 else { return false }
            func length(_ c: Clip) -> Time {
                let d = Time(ticks: Int64((Double(c.sourceDuration.ticks) / speed).rounded())).snapped(to: settings.frameRate)
                return d.ticks > 0 ? d : settings.frameRate.frameDuration
            }
            guard touched.contains(where: { $0.clips.contains { length($0) != $0.duration } }) else { return false }
            return touched.allSatisfy { t, _ in
                t.kind == .main || Self.fit(t.clips.map { ids.contains($0.id) ? TimeRange(start: $0.start, duration: length($0)) : $0.range })
            }
        case "clip.detachAudio":
            let heard = Set(media.filter { $0.info.audio != nil }.map(\.id))
            // Their sounds go on one track together.
            return touched.allSatisfy { t, clips in t.kind != .audio && clips.allSatisfy { heard.contains($0.asset) } } && Self.fit(touched.flatMap { $0.clips.map(\.range) })
        default: return true
        }
    }

    /// Whether the ranges can share a track: none before the start, none over another.
    private static func fit(_ ranges: [TimeRange]) -> Bool {
        let r = ranges.sorted { $0.start < $1.start }
        return r.first.map { $0.start.ticks >= 0 } ?? true && zip(r, r.dropFirst()).allSatisfy { $0.end <= $1.start }
    }
}
