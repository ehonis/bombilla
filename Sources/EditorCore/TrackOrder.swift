/// What is heard, and the order tracks are shown in.
extension Project {
    /// Whether the track's sound is part of the film now.
    public func hears(_ t: Track) -> Bool { !t.muted && (t.solo || !tracks.contains(where: \.solo)) }

    /// What to say about an export that leaves tracks out because of a solo; nil when none is
    /// soloed. It names what is heard: a soloed track can be muted, or have nothing to hear.
    public var soloed: String? {
        let on = tracks.filter(\.solo)
        guard !on.isEmpty else { return nil }
        func list(_ t: [Track]) -> String { t.map(\.name).joined(separator: " and ") }
        let heard = tracks.filter { t in hears(t) && t.clips.contains { c in !c.muted && (try? asset(c.asset))?.info.audio != nil } }
        guard heard.isEmpty else { return "only \(list(heard)) can be heard: \(heard.count == 1 ? "it is" : "they are") soloed" }
        let (be, have) = on.count == 1 ? ("is", "has") : ("are", "have")
        let why = on.allSatisfy(\.muted) ? "muted" : on.contains(where: \.muted) ? "muted or without sound" : "\(have) no sound"
        return "nothing can be heard: \(list(on)) \(be) soloed and \(why)"
    }

    /// The tracks as the timeline lists them: pictures with the top one first, then sound.
    public var tracksShown: [Track] { tracks.filter { $0.kind != .audio }.reversed() + tracks.filter { $0.kind == .audio } }

    /// The index `track.reorder` needs so that a track is listed in `place`
    /// among its own: pictures among pictures, sound among sound.
    public func trackIndex(_ id: EntityID, listed place: Int) throws -> Int {
        let sound = tracks[try trackIndex(id)].kind == .audio, rest = tracks.filter { $0.id != id }
        var own = tracksShown.filter { ($0.kind == .audio) == sound && $0.id != id }
        if !sound { own.reverse() }   // as they are kept: from the bottom
        let k = Swift.max(0, Swift.min(own.count, sound ? place : own.count - place))
        guard !own.isEmpty else { return try trackIndex(id) }
        // Right beside a neighbor, so tracks of the other kind stay where they are.
        return k > 0 ? rest.firstIndex { $0.id == own[k - 1].id }! + 1 : rest.firstIndex { $0.id == own[0].id }!
    }

    /// The same for one row up or down; nil where its kind has no more rows.
    public func trackIndex(_ id: EntityID, up: Bool) -> Int? {
        guard let t = tracks.first(where: { $0.id == id }) else { return nil }
        let own = tracksShown.filter { ($0.kind == .audio) == (t.kind == .audio) }, to = own.firstIndex { $0.id == id }! + (up ? -1 : 1)
        return own.indices.contains(to) ? try? trackIndex(id, listed: to) : nil
    }
}
