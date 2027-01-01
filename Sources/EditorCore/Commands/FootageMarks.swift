/// Source marks belong to the file in this project. Placing a clip copies
/// them, so changing the marks later leaves the cut alone.
public struct MarkMedia: EditorCommand {
    public static let name = "media.mark"
    public static let spec = CommandSpec(short: "mark footage", badge: "Mark", "Choose the range used when placing a file from Footage or the library. Omit both ends to clear the marks.", [
        Parameter("id", .id, "Media asset id", required: true),
        Parameter("from", .seconds, "In point in file time, default 0"),
        Parameter("to", .seconds, "Out point in file time, default the end"),
    ])

    public var id: EntityID
    public var from: Time?
    public var to: Time?

    public init(id: EntityID, from: Time? = nil, to: Time? = nil) {
        (self.id, self.from, self.to) = (id, from, to)
    }

    public func apply(to p: inout Project) throws {
        guard let i = p.media.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("media asset", id) }
        let a = p.media[i]
        guard from != nil || to != nil else { p.media[i].marks = nil; return }
        guard a.kind == .file else { throw EditorError.invalid("choose a video or sound file to mark", parameter: "id") }
        let start = from ?? .zero, end = to ?? a.info.duration
        guard start >= .zero, start < end, end <= a.info.duration else {
            throw EditorError.invalid("give an in point before the out point, both between 0 and \(a.info.duration.seconds) s")
        }
        guard end - start >= p.settings.frameRate.frameDuration else { throw EditorError.invalid("mark at least one frame") }
        p.media[i].marks = TimeRange(start: start, duration: end - start)
    }
}
