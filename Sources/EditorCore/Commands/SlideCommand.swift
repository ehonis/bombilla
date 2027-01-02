/// Moves clips between their neighbors: what touches them gives and takes the room.
public struct SlideClips: FollowsShots {
    public static let name = "clip.slide"
    public static let spec = CommandSpec(short: "slide clip", badge: "Slide", "Move clips along their track while what touches them makes up for it: the clip before gets longer and the one after shorter, or the other way round. The clips keep their part of the file, and nothing else moves. clip.slip keeps the place and changes the part; clip.move takes a clip out of the order.", [
        Parameter("ids", .array(.id), "Clip ids", required: true),
        Parameter("by", .seconds, "How far; negative is earlier", required: true),
        followParameter,
    ])

    public var ids: [EntityID]
    public var by: Time
    public var follow: Follow?

    public var own: Set<EntityID> { Set(ids) }
    public var lands: Bool { true }

    public init(ids: [EntityID], by: Time) {
        self.ids = ids
        self.by = by
    }

    public mutating func prepare(in p: Project) throws {
        by = by.snapped(to: p.settings.frameRate)
        try takeAlong(in: p)
    }

    public func edit(_ p: inout Project) throws {
        guard !ids.isEmpty else { throw EditorError.invalid("no clips to move", parameter: "ids") }
        let held = Set(ids)
        // All or nothing: work on a copy.
        var q = p
        for ti in Set(try held.map { try p.locate(clip: $0).track }) {
            try p.tracks[ti].ensureUnlocked()
            let old = p.tracks[ti].clips
            for (i, c) in old.enumerated() {
                var n = c
                if held.contains(c.id) {
                    n.start = c.start + by
                    guard n.start >= .zero else { throw EditorError.invalid("\(Landing.name(c, in: p)) would start before 0 s", parameter: "by") }
                } else {
                    // The end first when it grows, so the clip never runs out on the way.
                    let end = i + 1 < old.count && held.contains(old[i + 1].id) && old[i + 1].start == c.end
                    let start = i > 0 && held.contains(old[i - 1].id) && old[i - 1].end == c.start
                    if end, by > .zero { n = try TrimClip.trimmed(n, .end, by: by, in: p) }
                    if start { n = try TrimClip.trimmed(n, .start, by: by, in: p) }
                    if end, by < .zero { n = try TrimClip.trimmed(n, .end, by: by, in: p) }
                }
                q.tracks[ti].clips[i] = n
            }
            let now = q.tracks[ti].clips
            for (a, b) in zip(now, now.dropFirst()) where a.end > b.start {
                let (mover, other) = held.contains(a.id) ? (a, b) : (b, a)
                throw EditorError(.conflict, "\(Landing.name(mover, in: p)) would run into \(Landing.name(other, in: p))")
            }
        }
        p = q
    }
}
