import Foundation

/// Stores a cover with its path. The tracker makes these after looking at
/// the frames, so a replay needs no tracking.
public struct PutCover: EditorCommand {
    public static let name = "cover.put"
    public static let spec = CommandSpec(short: "add face cover", badge: "Cover", "Store a tracked cover.", [
        Parameter("cover", .object, "The cover", required: true),
    ], exposedAsTool: false)

    public var cover: Cover

    public init(cover: Cover) { self.cover = cover }

    public mutating func prepare(in p: Project) throws {
        if !p.covers.contains(where: { $0.id == cover.id }) { try requireUnusedID(cover.id, in: p) }
    }

    public func apply(to p: inout Project) throws {
        try p.checkCoverable(cover.asset)
        try cover.validate()
        if let i = p.covers.firstIndex(where: { $0.id == cover.id }) { p.covers[i] = cover; return }
        guard p.covers.filter({ $0.asset == cover.asset }).count < Cover.limit else {
            throw EditorError.invalid("a media file holds up to \(Cover.limit) covers; remove one first")
        }
        p.covers.append(cover)
    }
}

public struct AddCover: EditorCommand {
    public static let name = "cover.add"
    public static let spec = CommandSpec(short: "add cover", badge: "Cover", "Cover part of a clip's picture with a solid box that stays in place, for example over a face the tracker cannot see or over an empty spot. It belongs to the media file, so every clip showing the same moment has it. To follow a face use face_track. Move it over time with cover_pin.", [
        Parameter("clip", .id, "Clip whose picture it is on", required: true),
        Parameter("x", .number, "Center, as a fraction of the clip's own picture (0.5 is the middle); default 0.5"),
        Parameter("y", .number, "Center, 0 is the top; default 0.5"),
        Parameter("width", .number, "Width as a fraction of the picture's; default a quarter of the shorter side"),
        Parameter("height", .number, "Height as a fraction of the picture's; default a square"),
        Parameter("from", .seconds, "Timeline time it appears; default always there"),
        Parameter("to", .seconds, "Timeline time it goes; default never"),
        Parameter("color", .string, "#RRGGBB; default black"),
        Parameter("name", .string, "Name"),
        Parameter("id", .id, "Id for the new cover; one is made if omitted"),
    ])

    public var clip: EntityID
    public var x: Double?
    public var y: Double?
    public var width: Double?
    public var height: Double?
    public var from: Time?
    public var to: Time?
    public var color: String?
    public var name: String?
    public var id: EntityID?

    public init(clip: EntityID, x: Double? = nil, y: Double? = nil, width: Double? = nil, height: Double? = nil,
                from: Time? = nil, to: Time? = nil, color: String? = nil, name: String? = nil, id: EntityID? = nil) {
        (self.clip, self.x, self.y, self.width, self.height) = (clip, x, y, width, height)
        (self.from, self.to, self.color, self.name, self.id) = (from, to, color, name, id)
    }

    public mutating func prepare(in p: Project) throws {
        if let id { try requireUnusedID(id, in: p) } else { id = .random("cover") }
    }

    public func apply(to p: inout Project) throws {
        let (ti, ci) = try p.locate(clip: clip)
        let c = p.tracks[ti].clips[ci]
        let aspect = p.pictureAspect(c.asset)   // width over height
        // A square as seen: the same number of pixels both ways.
        let w = width ?? height.map { $0 / aspect } ?? 0.25 * min(1, 1 / aspect)
        let h = height ?? w * aspect
        var cover = Cover(id: id!, name: name ?? "Box \(p.covers.count + 1)", asset: c.asset, path: [Box(x: x ?? 0.5, y: y ?? 0.5, width: w, height: h)])
        cover.color = color ?? Cover.defaultColor
        cover.from = from.map { c.sourceTime(at: $0) }
        cover.to = to.map { c.sourceTime(at: $0) }
        try PutCover(cover: cover).apply(to: &p)
    }
}

public struct PinCover: EditorCommand {
    public static let name = "cover.pin"
    public static let spec = CommandSpec(short: "move cover", badge: "Cover", "Put a cover somewhere at one moment. The frames around it follow: the change fades out over `blend` seconds on each side, or runs smoothly into the next pin. Values left out stay as the box is at that moment.", [
        Parameter("id", .id, "Cover id", required: true),
        Parameter("time", .seconds, "Timeline time (seconds into the file when timeBase is source)", required: true),
        Parameter("x", .number, "Center, as a fraction of the clip's own picture"),
        Parameter("y", .number, "Center, 0 is the top"),
        Parameter("width", .number, "Width as a fraction of the picture's"),
        Parameter("height", .number, "Height as a fraction of the picture's"),
        Parameter("blend", .number, "Seconds the change reaches before and after; default 0.5"),
        Parameter("hold", .boolean, "Keep the change until the next pin, or to the end, instead of fading"),
        Parameter("clip", .id, "The clip `time` is in, when the same file plays in several at once"),
        Parameter("timeBase", .oneOf(["timeline", "source"]), "What time counts; default timeline"),
    ])

    public var id: EntityID
    public var time: Time
    public var x: Double?
    public var y: Double?
    public var width: Double?
    public var height: Double?
    public var blend: Double?
    public var hold: Bool?
    public var clip: EntityID?
    public var timeBase: String?

    public init(id: EntityID, time: Time, x: Double? = nil, y: Double? = nil, width: Double? = nil, height: Double? = nil,
                blend: Double? = nil, hold: Bool? = nil, clip: EntityID? = nil, timeBase: String? = nil) {
        (self.id, self.time, self.x, self.y, self.width, self.height) = (id, time, x, y, width, height)
        (self.blend, self.hold, self.clip, self.timeBase) = (blend, hold, clip, timeBase)
    }

    public mutating func prepare(in p: Project) throws {
        if timeBase != "source" {
            time = try p.coverTime(id, at: time, clip: clip)
            timeBase = "source"
        }
    }

    public func apply(to p: inout Project) throws {
        let i = try p.coverIndex(id)
        guard blend.map({ $0 > 0 && $0 <= 60 }) ?? true else { throw EditorError.invalid("blend is above 0 and at most 60 seconds", parameter: "blend") }
        var c = p.covers[i]
        var whole = c
        (whole.from, whole.to) = (nil, nil)
        var box = whole.box(at: time)!
        box = Box(x: x ?? box.x, y: y ?? box.y, width: width ?? box.width, height: height ?? box.height)
        let pin = CoverPin(time: time, box: box, blend: hold == true ? nil : Time(seconds: blend ?? 0.5))
        c.pins.removeAll { $0.time == time }
        c.pins.insert(pin, at: c.pins.firstIndex { $0.time > time } ?? c.pins.count)
        try c.validate()
        p.covers[i] = c
    }
}

public struct UnpinCover: EditorCommand {
    public static let name = "cover.unpin"
    public static let spec = CommandSpec(short: "reset cover", badge: "Cover", "Take back changes made to a cover by hand: the ones between two times, or all. It goes back to where the tracker put it.", [
        Parameter("id", .id, "Cover id", required: true),
        Parameter("from", .seconds, "Only pins at or after this time"),
        Parameter("to", .seconds, "Only pins at or before this time"),
        Parameter("clip", .id, "The clip the times are in, when the same file plays in several at once"),
        Parameter("timeBase", .oneOf(["timeline", "source"]), "What from and to count; default timeline"),
    ])

    public var id: EntityID
    public var from: Time?
    public var to: Time?
    public var clip: EntityID?
    public var timeBase: String?

    public init(id: EntityID, from: Time? = nil, to: Time? = nil, clip: EntityID? = nil, timeBase: String? = nil) {
        (self.id, self.from, self.to, self.clip, self.timeBase) = (id, from, to, clip, timeBase)
    }

    public mutating func prepare(in p: Project) throws {
        if timeBase != "source" {
            from = try from.map { try p.coverTime(id, at: $0, clip: clip) }
            to = try to.map { try p.coverTime(id, at: $0, clip: clip) }
            timeBase = "source"
        }
    }

    public func apply(to p: inout Project) throws {
        let i = try p.coverIndex(id)
        p.covers[i].pins.removeAll { $0.time >= from ?? $0.time && $0.time <= to ?? $0.time }
    }
}

public struct UpdateCover: EditorCommand {
    public static let name = "cover.update"
    public static let spec = CommandSpec(short: "update cover", badge: "Cover", "Change a cover's name, color or when it shows. By default a cover shows all the time, also after the face has left.", [
        Parameter("id", .id, "Cover id", required: true),
        Parameter("name", .string, "Name"),
        Parameter("color", .string, "#RRGGBB"),
        Parameter("from", .seconds, "Timeline time it appears"),
        Parameter("to", .seconds, "Timeline time it goes"),
        Parameter("always", .boolean, "Show it all the time again"),
        Parameter("clip", .id, "The clip the times are in, when the same file plays in several at once"),
        Parameter("timeBase", .oneOf(["timeline", "source"]), "What from and to count; default timeline"),
    ])

    public var id: EntityID
    public var name: String?
    public var color: String?
    public var from: Time?
    public var to: Time?
    public var always: Bool?
    public var clip: EntityID?
    public var timeBase: String?

    public init(id: EntityID, name: String? = nil, color: String? = nil, from: Time? = nil, to: Time? = nil, always: Bool? = nil,
                clip: EntityID? = nil, timeBase: String? = nil) {
        (self.id, self.name, self.color, self.from, self.to) = (id, name, color, from, to)
        (self.always, self.clip, self.timeBase) = (always, clip, timeBase)
    }

    public mutating func prepare(in p: Project) throws {
        if timeBase != "source" {
            from = try from.map { try p.coverTime(id, at: $0, clip: clip) }
            to = try to.map { try p.coverTime(id, at: $0, clip: clip) }
            timeBase = "source"
        }
    }

    public func apply(to p: inout Project) throws {
        let i = try p.coverIndex(id)
        var c = p.covers[i]
        if always == true { (c.from, c.to) = (nil, nil) }
        if let name { c.name = name }
        if let color { c.color = color }
        if let from { c.from = from }
        if let to { c.to = to }
        try c.validate()
        p.covers[i] = c
    }
}

public struct RemoveCover: EditorCommand {
    public static let name = "cover.remove"
    public static let spec = CommandSpec(short: "remove cover", badge: "Cover", "Remove covers. What was under them shows again.", [
        Parameter("ids", .array(.id), "Cover ids", required: true),
    ])

    public var ids: [EntityID]

    public init(ids: [EntityID]) { self.ids = ids }

    public func apply(to p: inout Project) throws {
        for id in ids { _ = try p.coverIndex(id) }
        p.covers.removeAll { ids.contains($0.id) }
    }
}

public struct ShowCovers: EditorCommand {
    public static let name = "cover.show"
    public static let spec = CommandSpec(short: "show or hide covers", badge: "Cover", "Show or leave out the covers of its media file on one clip. They show on every clip unless left out here.", [
        Parameter("clip", .id, "Clip id", required: true),
        Parameter("shown", .boolean, "Whether they show", required: true),
    ])

    public var clip: EntityID
    public var shown: Bool

    public init(clip: EntityID, shown: Bool) { (self.clip, self.shown) = (clip, shown) }

    public func apply(to p: inout Project) throws { try p.editClip(clip) { $0.uncovered = !shown } }
}

extension Cover {
    public func validate() throws {
        guard Accent.rgb(color) != nil else { throw EditorError.invalid("color is #RRGGBB", parameter: "color") }
        guard !path.isEmpty, path.count == 1 || step.ticks > 0 else { throw EditorError.invalid("a cover needs a box for each step") }
        for b in path + pins.map(\.box) {
            guard [b.x, b.y, b.width, b.height].allSatisfy(\.isFinite), abs(b.x) <= 5, abs(b.y) <= 5,
                  b.width > 0, b.height > 0, b.width <= 10, b.height <= 10 else {
                throw EditorError.invalid("a cover's box is given in fractions of the picture: x and y near 0 to 1, width and height above 0")
            }
        }
        var times: [Time] = [start, step, from ?? .zero, to ?? .zero]
        for p in pins { times += [p.time, p.blend ?? .zero] }
        let longest = Int64(1) << 50
        guard times.allSatisfy({ $0.ticks >= 0 && $0.ticks <= longest }) else {
            throw EditorError.invalid("a cover's times are counted from the start of its file", parameter: "time")
        }
        for (a, b) in zip(pins, pins.dropFirst()) where a.time >= b.time { throw EditorError.invalid("a cover's pins must be in order of time") }
        if let from, let to, from >= to { throw EditorError.invalid("a cover must appear before it goes", parameter: "to") }
    }
}

extension Project {
    func coverIndex(_ id: EntityID) throws -> Int {
        guard let i = covers.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("cover", id) }
        return i
    }

    func checkCoverable(_ id: EntityID) throws {
        let a = try asset(id)
        guard a.info.video != nil || a.isHyperFrames else { throw EditorError.invalid("media \(id) has no picture to cover") }
    }

    /// Width over height of a file's picture as shown.
    public func pictureAspect(_ asset: EntityID) -> Double {
        let v = media.first { $0.id == asset }?.info.video
        return Double(v?.width ?? settings.width) / Double(max(1, v?.height ?? settings.height))
    }

    /// The covers drawn on a clip.
    public func covers(on c: Clip) -> [Cover] { c.uncovered ? [] : covers.filter { $0.asset == c.asset } }

    /// The source time a cover has at a timeline time, in the clip given or
    /// the first that shows its file then.
    func coverTime(_ id: EntityID, at t: Time, clip: EntityID?) throws -> Time {
        let asset = covers[try coverIndex(id)].asset
        if let clip {
            let (ti, ci) = try locate(clip: clip)
            guard tracks[ti].clips[ci].asset == asset else { throw EditorError.invalid("cover \(id) is not on clip \(clip)", parameter: "clip") }
            return Time.max(.zero, tracks[ti].clips[ci].sourceTime(at: t))
        }
        for track in tracks where track.kind != .audio {
            if let c = track.clips.first(where: { $0.asset == asset && $0.start <= t && t <= $0.end }) { return Time.max(.zero, c.sourceTime(at: t)) }
        }
        throw EditorError.invalid("no clip shows cover \(id) at \(t.seconds) s; give a time inside one, or timeBase source", parameter: "time")
    }
}
