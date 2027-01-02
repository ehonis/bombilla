/// Which of several clips the panels are about.
extension Project {
    /// The clips picked, the active one first and the others in the order of
    /// the film. The active one is the one whose values show, that is copied
    /// from and that an edit of one clip's own thing goes to: the one under the
    /// playhead, else the first in the film. Never the first by id, which
    /// nobody sees. One with a picture comes before sound, and one that can be
    /// seen before one on a hidden track. Of several under the playhead it is
    /// footage before a title over it, else the topmost.
    public func activeFirst(_ picked: Set<EntityID>, at playhead: Time) -> [EntityID] {
        typealias Found = (clip: Clip, track: Int)
        var found: [Found] = []
        for (i, t) in tracks.enumerated() { for c in t.clips where picked.contains(c.id) { found.append((c, i)) } }
        guard found.count > 1 else { return found.map(\.clip.id) }
        found.sort { ($0.clip.start, $0.track) < ($1.clip.start, $1.track) }
        let files = Dictionary(media.map { ($0.id, $0) }) { $1 }
        func isUnder(_ f: Found) -> Bool { f.clip.range.contains(playhead) }
        func rank(_ f: Found) -> [Int] {
            let a = files[f.clip.asset]
            return [a?.info.video != nil && tracks[f.track].kind != .audio ? 1 : 0, tracks[f.track].hidden ? 0 : 1,
                    isUnder(f) ? 1 : 0, a?.isGraphic == true ? 0 : 1]
        }
        let ranks = found.map(rank)
        var best = 0
        for i in found.indices.dropFirst() where ranks[best].lexicographicallyPrecedes(ranks[i])
            // Of equals under the playhead the topmost, elsewhere the first.
            || (ranks[i] == ranks[best] && isUnder(found[i]) && found[i].track > found[best].track) { best = i }
        let active = found.remove(at: best)
        return [active.clip.id] + found.map(\.clip.id)
    }

    /// Those of the clips that have a picture, in the order given.
    public func withPicture(_ ids: [EntityID]) -> [EntityID] {
        let seen = Set(media.filter { $0.info.video != nil }.map(\.id))
        let shown = Set(tracks.filter { $0.kind != .audio }.flatMap(\.clips).filter { seen.contains($0.asset) }.map(\.id))
        return ids.filter(shown.contains)
    }

    /// The look a clip shows with, its track's included.
    public func wornLook(_ clip: EntityID) -> Look? {
        guard let (t, c) = try? locate(clip: clip), let id = tracks[t].clips[c].look ?? tracks[t].look else { return nil }
        return looks.first { $0.id == id }
    }

    /// Whether the clips picked do not all wear the same look.
    public func haveDifferentGrades(_ picked: [EntityID]) -> Bool {
        let worn = withPicture(picked).map { wornLook($0)?.id }
        return worn.contains { $0 != worn[0] }
    }

    /// Whether the panel has to say whose grade it shows. Not for titles and
    /// graphics without one that lie over graded footage: nobody grades those.
    /// What gets a new look is another question (`takingNewGrade`).
    public func needsWordsOnGrades(_ picked: [EntityID]) -> Bool {
        func isGraphic(_ id: EntityID) -> Bool {
            guard let (t, c) = try? locate(clip: id) else { return false }
            return (try? asset(tracks[t].clips[c].asset))?.isGraphic == true
        }
        let clips = withPicture(picked)
        guard let active = clips.first, !isGraphic(active) else { return haveDifferentGrades(clips) }
        return haveDifferentGrades(clips.filter { !isGraphic($0) || wornLook($0) != nil })
    }

    /// The clips that get a look made for the active one, which has none: all of
    /// them when none has one, else it alone, so that nobody's own grade goes.
    public func takingNewGrade(_ picked: [EntityID]) -> [EntityID] {
        let clips = withPicture(picked)
        return haveDifferentGrades(clips) ? Array(clips.prefix(1)) : clips
    }

    /// The name of a locked track one of the clips is on.
    public func lockedTrack(of clips: [EntityID]) -> String? {
        let asked = Set(clips)
        return tracks.first { $0.locked && $0.clips.contains { asked.contains($0.id) } }.map { $0.name.isEmpty ? "The track" : $0.name }
    }

    /// Refuses a change of something that is on a locked track.
    func ensureUnlocked(clips: [EntityID] = [], tracks named: [EntityID] = []) throws {
        for id in named { try tracks[try trackIndex(id)].ensureUnlocked() }
        for id in clips { try tracks[try locate(clip: id).track].ensureUnlocked() }
    }
}

extension MediaAsset {
    /// Drawn by code: a title, a shape, a page. Not a recording or a picture.
    var isGraphic: Bool { layer != nil || isHyperFrames }
}
