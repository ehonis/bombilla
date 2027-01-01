/// What is heard, and the order tracks are shown in.
extension Project {
    /// Whether the track's sound is part of the film now.
    public func hears(_ t: Track) -> Bool { !t.muted && (t.solo || !tracks.contains(where: \.solo)) }

    /// What to say about an export that leaves tracks out because of a solo; nil when none is soloed.
    public var soloed: String? {
        let on = tracks.filter(\.solo).map(\.name)
        return on.isEmpty ? nil : "only \(on.joined(separator: " and ")) can be heard: \(on.count == 1 ? "it is" : "they are") soloed"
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
}
