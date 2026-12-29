import Foundation

/// A rectangle in a picture, as fractions of the picture as it is shown:
/// upright, before the clip's crop, zoom and place on the canvas.
public struct Box: Codable, Equatable, Sendable {
    /// The centre.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        (self.x, self.y, self.width, self.height) = (x, y, width, height)
    }

    public var left: Double { x - width / 2 }
    public var top: Double { y - height / 2 }
    public var right: Double { x + width / 2 }
    public var bottom: Double { y + height / 2 }

    public func contains(_ px: Double, _ py: Double) -> Bool { px >= left && px <= right && py >= top && py <= bottom }
}

/// Where a person put a cover at one moment. Its difference from the path
/// fades out on both sides, so the frames around it follow.
public struct CoverPin: Codable, Equatable, Sendable {
    /// Source time.
    public var time: Time
    public var box: Box
    /// How far the change reaches before and after; nil holds it until the
    /// next pin, or to the end.
    public var blend: Time?

    public init(time: Time, box: Box, blend: Time?) {
        (self.time, self.box, self.blend) = (time, box, blend)
    }
}

/// A solid box over part of a picture, such as a face. It is drawn after the
/// clip's grade, so its colour is exact, and before the clip's effects, so
/// nothing under it can leak into them.
///
/// It belongs to a media file and follows its source time: cutting, moving
/// or slowing a clip leaves it on what it covers. Every clip of the file shows
/// it unless the clip leaves covers out (`Clip.uncovered`).
public struct Cover: Codable, Equatable, Sendable, Identifiable {
    public static let defaultColor = "#000000"
    public static let limit = 16

    public var id: EntityID
    public var name: String
    public var asset: EntityID
    /// Source time of the first box in `path`, and the time from one to the next.
    public var start: Time
    public var step: Time
    /// Where the box is, frame by frame: what the tracker found, or one box
    /// for a cover placed by hand. Before and after it, the nearest one holds.
    public var path: [Box]
    /// Changes made by hand, sorted by time.
    public var pins: [CoverPin] = []
    /// Source range in which it shows; nil is without an end.
    public var from: Time?
    public var to: Time?
    /// "#RRGGBB"
    public var color: String = Cover.defaultColor

    public init(id: EntityID, name: String, asset: EntityID, start: Time = .zero, step: Time = .zero, path: [Box]) {
        (self.id, self.name, self.asset, self.start, self.step, self.path) = (id, name, asset, start, step, path)
    }

    public var isTracked: Bool { path.count > 1 }

    private enum CodingKeys: String, CodingKey { case id, name, asset, start, step, path, pins, from, to, color }

    // The path is written as one list of numbers: x, y, width, height, x, ...
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(EntityID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        asset = try c.decode(EntityID.self, forKey: .asset)
        start = try c.decode(Time.self, forKey: .start)
        step = try c.decode(Time.self, forKey: .step)
        let v = try c.decode([Double].self, forKey: .path)
        guard !v.isEmpty, v.count % 4 == 0 else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: c, debugDescription: "a cover's path is x, y, width, height for each frame")
        }
        path = stride(from: 0, to: v.count, by: 4).map { Box(x: v[$0], y: v[$0 + 1], width: v[$0 + 2], height: v[$0 + 3]) }
        pins = try c.decodeIfPresent([CoverPin].self, forKey: .pins) ?? []
        from = try c.decodeIfPresent(Time.self, forKey: .from)
        to = try c.decodeIfPresent(Time.self, forKey: .to)
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? Cover.defaultColor
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(asset, forKey: .asset)
        try c.encode(start, forKey: .start)
        try c.encode(step, forKey: .step)
        try c.encode(path.flatMap { [$0.x, $0.y, $0.width, $0.height] }, forKey: .path)
        try c.encode(pins, forKey: .pins)
        try c.encodeIfPresent(from, forKey: .from)
        try c.encodeIfPresent(to, forKey: .to)
        try c.encode(color, forKey: .color)
    }

    /// The box at a source time; nil when the cover does not show then.
    public func box(at t: Time) -> Box? {
        if let from, t < from { return nil }
        if let to, t >= to { return nil }
        let base = pathBox(at: t)
        guard !pins.isEmpty else { return base }
        let c = change(at: t)
        return Box(x: base.x + c.dx, y: base.y + c.dy, width: base.width * c.w, height: base.height * c.h)
    }

    /// What the path says, without the pins. A frame of the file keeps one
    /// box for as long as it is shown.
    public func pathBox(at t: Time) -> Box {
        guard path.count > 1, step.ticks > 0 else { return path[0] }
        let i = Int((Double((t - start).ticks) / Double(step.ticks) + 0.02).rounded(.down))
        return path[min(max(i, 0), path.count - 1)]
    }

    private struct Change {
        var dx = 0.0, dy = 0.0, w = 1.0, h = 1.0
        static func mix(_ a: Change, _ b: Change, _ k: Double) -> Change {
            Change(dx: a.dx + (b.dx - a.dx) * k, dy: a.dy + (b.dy - a.dy) * k, w: a.w + (b.w - a.w) * k, h: a.h + (b.h - a.h) * k)
        }
    }

    private func change(_ p: CoverPin) -> Change {
        let base = pathBox(at: p.time)
        return Change(dx: p.box.x - base.x, dy: p.box.y - base.y, w: p.box.width / max(base.width, 1e-6), h: p.box.height / max(base.height, 1e-6))
    }

    private func change(at t: Time) -> Change {
        func smooth(_ v: Double) -> Double { let k = min(1, max(0, v)); return k * k * (3 - 2 * k) }
        // A box placed by hand has no path to go back to: its pins hold.
        func reach(_ p: CoverPin) -> Double { isTracked ? p.blend?.seconds ?? .infinity : .infinity }
        func faded(_ p: CoverPin) -> Change {
            let r = reach(p), d = abs((t - p.time).seconds)
            return Change.mix(change(p), Change(), r.isInfinite || d == 0 ? 0 : smooth(d / max(r, 1e-9)))
        }
        let after = pins.firstIndex { $0.time > t } ?? pins.count
        let previous = after > 0 ? pins[after - 1] : nil, next = after < pins.count ? pins[after] : nil
        switch (previous, next) {
        case let (p?, n?):
            let gap = (n.time - p.time).seconds
            if reach(p) + reach(n) >= gap { return Change.mix(change(p), change(n), smooth((t - p.time).seconds / gap)) }
            return (t - p.time).seconds < reach(p) ? faded(p) : faded(n)
        case let (p?, nil): return faded(p)
        case let (nil, n?): return faded(n)
        default: return Change()
        }
    }
}

/// A face (or the head of a body) found in one frame.
public struct FoundFace: Codable, Equatable, Sendable {
    /// Tight around the face, in fractions of the picture as shown.
    public var box: Box
    public var confidence: Double
    /// Worked out from the head points of a body, where no face was found.
    public var fromBody: Bool

    public init(box: Box, confidence: Double, fromBody: Bool = false) {
        (self.box, self.confidence, self.fromBody) = (box, confidence, fromBody)
    }
}

/// Turns the faces found frame by frame into covers.
public enum FaceTracker {
    /// One person followed through the frames; nil where they were not found.
    public struct Person: Sendable {
        public var frames: [FoundFace?]
        public var found: Int { frames.lazy.filter { $0 != nil }.count }
        public var first: Int { frames.firstIndex { $0 != nil } ?? 0 }
        public var last: Int { frames.lastIndex { $0 != nil } ?? 0 }
        public var size: Double { frames.lazy.compactMap { $0?.box.height }.max() ?? 0 }
    }

    /// Follows each face from frame to frame. A face joins the person whose
    /// last place is nearest; one that would have to jump starts a new
    /// person. `aspect` is the picture's width over its height.
    public static func people(_ frames: [[FoundFace]], aspect: Double, fps: Double) -> [Person] {
        struct Open { var person: Person; var last: Int; var box: Box }
        var open: [Open] = []
        let patience = max(1, Int(fps))   // frames a person may be missing and still be the same
        func size(_ b: Box) -> Double { max(b.width * aspect, b.height) }
        for (n, faces) in frames.enumerated() {
            var pairs: [(cost: Double, person: Int, face: Int)] = []
            for (k, o) in open.enumerated() where n - o.last <= patience {
                for (f, face) in faces.enumerated() {
                    let s = max(size(o.box), size(face.box)), small = min(size(o.box), size(face.box))
                    let d = hypot((face.box.x - o.box.x) * aspect, face.box.y - o.box.y) / max(s, 1e-6)
                    // Half a face a frame is fast; a jump of more is someone else.
                    guard d < min(2, 0.5 + 0.15 * Double(n - o.last)), small > s * 0.4 else { continue }
                    pairs.append((d + 0.01 * Double(n - o.last), k, f))
                }
            }
            var takenPeople = Set<Int>(), takenFaces = Set<Int>()
            for p in pairs.sorted(by: { ($0.cost, $0.person, $0.face) < ($1.cost, $1.person, $1.face) })
            where !takenPeople.contains(p.person) && !takenFaces.contains(p.face) {
                takenPeople.insert(p.person)
                takenFaces.insert(p.face)
                open[p.person].person.frames[n] = faces[p.face]
                open[p.person].last = n
                open[p.person].box = faces[p.face].box
            }
            for (f, face) in faces.enumerated() where !takenFaces.contains(f) {
                var person = Person(frames: Array(repeating: nil, count: frames.count))
                person.frames[n] = face
                open.append(Open(person: person, last: n, box: face.box))
            }
        }
        return open.map(\.person).sorted { ($0.found, $0.size) > ($1.found, $1.size) }
    }

    /// Adds to `who` the people never seen at the same time as them: most
    /// often the same person, back in the picture.
    public static func rejoined(_ who: Person, from people: [Person]) -> Person {
        var out = who
        for p in people where !zip(out.frames, p.frames).contains(where: { $0 != nil && $1 != nil }) {
            for i in out.frames.indices where out.frames[i] == nil { out.frames[i] = p.frames[i] }
        }
        return out
    }

    /// The boxes that cover a person: a square `scale` times the face, its
    /// centre raised by `raise` of the face's size, steady in place and size.
    /// Where the person was not found, the nearest frame's face is used.
    public static func path(_ who: Person, aspect: Double, scale: Double = 1.6, raise: Double = 0.12) -> [Box] {
        let found = who.frames.indices.filter { who.frames[$0] != nil }
        guard !found.isEmpty else { return [] }
        // Centre and size in heights of the picture.
        var x: [Double] = [], y: [Double] = [], s: [Double] = []
        var k = 0
        for i in who.frames.indices {
            while k + 1 < found.count, abs(found[k + 1] - i) < abs(found[k] - i) { k += 1 }
            let b = who.frames[found[k]]!.box
            let size = max(b.width * aspect, b.height)
            x.append(b.x * aspect)
            y.append(b.y - raise * size)
            s.append(size * scale)
        }
        x = averaged(x, 7)
        y = averaged(y, 7)
        s = averaged(widest(s, 15), 15)
        func short(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        return x.indices.map { Box(x: short(x[$0] / aspect), y: short(y[$0]), width: short(s[$0] / aspect), height: short(s[$0])) }
    }

    static func averaged(_ v: [Double], _ window: Int) -> [Double] {
        let r = window / 2
        return v.indices.map { i in
            let part = v[max(0, i - r)...min(v.count - 1, i + r)]
            return part.reduce(0, +) / Double(part.count)
        }
    }

    static func widest(_ v: [Double], _ window: Int) -> [Double] {
        let r = window / 2
        return v.indices.map { v[max(0, $0 - r)...min(v.count - 1, $0 + r)].max()! }
    }

    /// How much of a face shows past the covers, 0 to 1, among the points
    /// for which `visible` is true.
    public static func uncovered(_ face: Box, by covers: [Box], visible: (Double, Double) -> Bool = { _, _ in true }) -> Double {
        let n = 12
        var open = 0
        for i in 0..<n {
            for j in 0..<n {
                let px = face.left + (Double(i) + 0.5) / Double(n) * face.width, py = face.top + (Double(j) + 0.5) / Double(n) * face.height
                if visible(px, py), !covers.contains(where: { $0.contains(px, py) }) { open += 1 }
            }
        }
        return Double(open) / Double(n * n)
    }
}
