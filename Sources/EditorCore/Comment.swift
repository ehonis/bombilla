/// A remark on a moment or a stretch of the cut ("hold this longer"), which
/// the person and an agent can add, answer and resolve.
///
/// It is pinned to the footage shown there, so it stays on its moment when
/// clips before it change, move or are cut.
public struct Comment: Codable, Equatable, Sendable, Identifiable {
    public struct Reply: Codable, Equatable, Sendable {
        public var text: String
        /// The agent that wrote it; nil for the person at the window.
        public var by: String?

        public init(text: String, by: String? = nil) { (self.text, self.by) = (text, by) }
    }

    public struct Pin: Codable, Equatable, Sendable {
        public var clip: EntityID
        public var asset: EntityID
        /// In file time.
        public var source: Time
    }

    public var id: EntityID
    /// Where it was put on the timeline; `Project.place(of:)` says where it is now.
    public var time: Time
    /// Zero for a single moment.
    public var duration: Time
    public var text: String
    public var by: String?
    public var replies: [Reply] = []
    public var resolved = false
    public var pin: Pin?

    public init(id: EntityID, time: Time, duration: Time = .zero, text: String, by: String? = nil) {
        (self.id, self.time, self.duration, self.text, self.by) = (id, time, duration, text, by)
    }
}

extension Project {
    /// Where a comment is on the timeline now, and whether what it was put on
    /// is still in the cut.
    public func place(of c: Comment) -> (range: TimeRange, there: Bool) {
        guard let pin = c.pin else { return (TimeRange(start: c.time, duration: c.duration), true) }
        var best: (start: Time, same: Bool, far: Int64)?
        for clip in tracks.lazy.flatMap(\.clips) where clip.asset == pin.asset && clip.sourceStart <= pin.source && pin.source < clip.sourceEnd {
            let start = clip.start + Time(ticks: Int64((Double((pin.source - clip.sourceStart).ticks) / clip.speed).rounded()))
            let same = clip.id == pin.clip, far = abs((start - c.time).ticks)
            if let b = best, b.same && !same || b.same == same && b.far <= far { continue }
            best = (start, same, far)
        }
        return (TimeRange(start: best?.start ?? c.time, duration: c.duration), best != nil)
    }

    /// The clip a comment at `t` is about: the main track's, else the topmost
    /// picture, else a sound.
    func pin(at t: Time, clip id: EntityID? = nil) -> Comment.Pin? {
        func at(_ track: Track) -> Clip? { track.clips.first { $0.start <= t && t < $0.end && (id == nil || $0.id == id) } }
        let order = tracks.filter { $0.kind == .main } + tracks.reversed().filter { $0.kind == .overlay && !$0.hidden } + tracks.filter { $0.kind == .audio }
            + (id == nil ? [] : tracks)
        guard let c = order.lazy.compactMap(at).first else { return nil }
        return Comment.Pin(clip: c.id, asset: c.asset, source: c.sourceTime(at: t))
    }

    public func commentIndex(_ id: EntityID) throws -> Int {
        guard let i = comments.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("comment", id) }
        return i
    }
}
