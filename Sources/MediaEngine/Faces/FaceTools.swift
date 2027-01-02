import EditorCore
import EditorKit
import Foundation

/// Following faces, covering them, and checking that no face shows.
public enum FaceTools {
    /// Seconds of the file looked at past each end of a clip, so it can be
    /// extended a little without tracking again.
    static let spare = 2.0

    /// A stretch of the timeline where a face shows.
    public struct Uncovered: Codable, Sendable {
        public var clip: EntityID
        /// Timeline seconds.
        public var from: Double
        public var to: Double
        public var frames: Int
        /// The face where it shows most, in fractions of the clip's picture.
        public var time: Double
        public var face: Box
        public var fromBody: Bool
    }

    /// The faces in the parts of a media file the timeline shows, on one even
    /// grid of frames.
    struct Seen {
        var start: Double
        var step: Double
        var frames: [[FoundFace]]
        var aspect: Double
    }

    static func seen(_ a: MediaAsset, in p: Project, finder: FaceFinder,
                     progress: @escaping @Sendable (Double) async throws -> Void) async throws -> Seen {
        let clips = p.tracks.filter { $0.kind != .audio }.flatMap(\.clips).filter { $0.asset == a.id }
        guard !clips.isEmpty else { throw EditorError.invalid("media \(a.id) is on no picture track") }
        let aspect = p.pictureAspect(a.id)
        if a.isImage {
            return Seen(start: 0, step: 0, frames: try await finder.frames(a, from: 0, to: 0).faces, aspect: aspect)
        }
        let step = 1 / max(1, a.info.video?.frameRate ?? 30), length = a.info.duration.seconds
        // Overlapping parts are looked at once.
        var parts: [(Double, Double)] = []
        for c in clips.sorted(by: { $0.sourceStart < $1.sourceStart }) {
            let from = max(0, c.sourceStart.seconds - spare), to = min(length, c.sourceEnd.seconds + spare)
            if let l = parts.last, from <= l.1 { parts[parts.count - 1].1 = max(l.1, to) } else { parts.append((from, to)) }
        }
        let start = (parts[0].0 / step).rounded(.down) * step
        var frames = [[FoundFace]](repeating: [], count: max(1, Int(((parts.last!.1 - start) / step).rounded(.up)) + 1))
        for (k, part) in parts.enumerated() {
            let n = Double(parts.count)
            let f = try await finder.frames(a, from: part.0, to: part.1) { done, total in
                try await progress((Double(k) + Double(done) / Double(total)) / n)
            }
            for (t, faces) in zip(f.times, f.faces) where t >= part.0 - step && t <= part.1 {
                let i = Int(((t - start) / step).rounded())
                if frames.indices.contains(i), !faces.isEmpty { frames[i] = faces }
            }
        }
        return Seen(start: start, step: step, frames: frames, aspect: aspect)
    }

    static func people(_ s: Seen) -> [FaceTracker.Person] {
        // A face in one or two frames of a video is most often not one.
        FaceTracker.people(s.frames, aspect: s.aspect, fps: s.step > 0 ? 1 / s.step : 1).filter { $0.found >= min(3, s.frames.count) }
    }

    /// Every stretch in which a face shows past the covers, over the whole timeline.
    public static func uncovered(_ p: Project, finder: FaceFinder, only: Set<EntityID>? = nil,
                                 progress: @escaping @Sendable (Double, String) async throws -> Void = { _, _ in }) async throws -> [Uncovered] {
        let frame = p.settings.frameRate.frameDuration
        let clips = p.tracks.filter { $0.kind != .audio && !$0.hidden }.flatMap(\.clips).filter { only?.contains($0.id) ?? true }
        var out: [Uncovered] = []
        for (n, c) in clips.enumerated() {
            guard let a = p.media.first(where: { $0.id == c.asset }), a.kind == .file || a.kind == .image, let video = a.info.video else { continue }
            let share = Double(clips.count)
            let found = try await finder.frames(a, from: c.sourceStart.seconds, to: c.sourceEnd.seconds) { done, total in
                try await progress((Double(n) + Double(done) / Double(total)) / share, "looking for faces in \(a.name)")
            }
            let covers = p.covers(on: c)
            var open: Uncovered?, most = 0.0
            var t = c.start
            while t < c.end {
                defer { t = t + frame }
                let (place, opacity) = c.animated(at: t)
                let source = c.sourceTime(at: t)
                guard opacity > 0.01, let i = found.index(at: source.seconds) else { continue }
                let boxes = covers.compactMap { $0.box(at: source) }
                let map = PicturePlace(place, aspect: Double(video.width) / Double(max(1, video.height)), canvas: p.settings)
                var worst: (FoundFace, Double)?
                for f in found.faces[i] {
                    let part = FaceTracker.uncovered(f.box, by: boxes) { map.isOnCanvas($0, $1) }
                    if part > 0.03, part > worst?.1 ?? 0 { worst = (f, part) }
                }
                guard let (face, part) = worst else { continue }
                if open != nil, abs(open!.to - t.seconds) < 0.001 {
                    open!.to = (t + frame).seconds
                    open!.frames += 1
                    if part > most { (open!.time, open!.face, open!.fromBody, most) = (t.seconds, face.box, face.fromBody, part) }
                } else {
                    if let open { out.append(open) }
                    open = Uncovered(clip: c.id, from: t.seconds, to: (t + frame).seconds, frames: 1, time: t.seconds, face: face.box, fromBody: face.fromBody)
                    most = part
                }
            }
            if let open { out.append(open) }
        }
        return out.sorted { $0.from < $1.from }
    }

    static func summary(_ list: [Uncovered]) -> String {
        let frames = list.map(\.frames).reduce(0, +)
        let places = list.prefix(3).map { String(format: "%.2f–%.2f s", $0.from, $0.to) }.joined(separator: ", ")
        return "a face shows in \(frames) frame\(frames == 1 ? "" : "s") (\(places)\(list.count > 3 ? " and \(list.count - 3) more" : "")); face_check lists them"
    }

    public static func make(_ media: MediaContext, jobs: JobCenter) -> [Tool] {
        /// Runs as a job; the answer comes at once when it takes under 45 s.
        @Sendable func run(_ kind: String, _ work: @escaping @Sendable (JobCenter.Context) async throws -> JSONValue) async throws -> JSONValue {
            let id = await jobs.start(kind, work)
            let j = try await jobs.wait(id, timeout: 45)
            switch j.state {
            case .running: return .object(["jobId": .string(id), "note": .string("still looking at the frames; job_wait returns the result")])
            case .done: return j.result ?? .null
            default: throw EditorError(j.code ?? .io, j.error ?? "stopped")
            }
        }
        @Sendable func clip(_ args: Args, _ p: Project) throws -> (Clip, MediaAsset) {
            let id = EntityID(try args.requiredString("clip"))
            let (ti, ci) = try p.locate(clip: id)
            let c = p.tracks[ti].clips[ci]
            let a = try p.asset(c.asset)
            guard a.kind == .file || a.kind == .image, a.info.video != nil else { throw EditorError.invalid("clip \(id) is not footage or a picture; cover_add puts a box on it by hand", parameter: "clip") }
            return (c, a)
        }
        return [
            Tool("face.find", .read, "The people whose faces show in a clip's footage: when, where and how large, the one seen most first. Runs on this Mac. The number of a person is what face_track takes.", [
                Parameter("clip", .id, "Clip id", required: true),
            ]) { editor, args in
                let p = await (try await editor.requireSession()).local
                let (c, a) = try clip(args, p)
                return try await run("face.find") { ctx in
                    let s = try await seen(a, in: p, finder: media.faces) { try ctx.checkCancelled(); await ctx.progress($0, "looking for faces") }
                    let list = people(s).enumerated().map { n, who -> JSONValue in
                        let i = who.first, f = who.frames[i]!
                        func at(_ i: Int) -> JSONValue {
                            let source = s.start + Double(i) * s.step
                            let t = c.start.seconds + (source - c.sourceStart.seconds) / c.speed
                            return t >= c.start.seconds - 1e-6 && t <= c.end.seconds ? .number((t * 1000).rounded() / 1000) : .null
                        }
                        return .object(["person": .number(Double(n + 1)), "frames": .number(Double(who.found)), "of": .number(Double(s.frames.count)),
                                        "sourceFrom": .number(s.start + Double(i) * s.step), "sourceTo": .number(s.start + Double(who.last) * s.step),
                                        "timelineFrom": at(i), "timelineTo": at(who.last), "firstFace": (try? JSONValue(encoding: f.box)) ?? .null])
                    }
                    return .object(["people": .array(list)])
                }
            },
            Tool("face.track", .write, "Cover a face with a solid black box that follows it through a clip's footage, also where it turns away, and stays after it leaves. Without a person it is the one seen most who is not covered yet. The box is ordinary data: cover_pin moves it at a moment, cover_update changes when it shows. Finish with face_check.", [
                Parameter("clip", .id, "Clip id", required: true),
                Parameter("person", .integer, "Who, as numbered by face_find"),
                Parameter("everyone", .boolean, "A box for each person"),
                Parameter("cover", .id, "Track this cover again instead of making one; changes made by hand stay"),
                Parameter("scale", .number, "Side of the square, in faces; default 1.6"),
                Parameter("raise", .number, "How far its center sits above the face's, in faces; default 0.12"),
                Parameter("color", .string, "#RRGGBB; default black"),
                Parameter("name", .string, "Name"),
            ]) { editor, args in
                let session = try await editor.requireSession()
                let p = await session.local
                let (_, a) = try clip(args, p)
                let who = try args.int("person"), everyone = try args.bool("everyone") ?? false
                let again = try args.string("cover").map { EntityID($0) }
                let old = try again.map { id in
                    guard let c = p.covers.first(where: { $0.id == id }) else { throw EditorError.notFound("cover", id) }
                    guard c.asset == a.id else { throw EditorError.invalid("cover \(id) belongs to other footage", parameter: "cover") }
                    return c
                }
                let scale = try args.double("scale") ?? 1.6, raise = try args.double("raise") ?? 0.12
                guard scale >= 1, scale <= 6 else { throw EditorError.invalid("scale is 1 to 6", parameter: "scale") }
                let color = try args.string("color"), name = try args.string("name")
                return try await run("face.track") { ctx in
                    let s = try await seen(a, in: p, finder: media.faces) { try ctx.checkCancelled(); await ctx.progress($0, "looking for faces") }
                    let all = people(s)
                    guard !all.isEmpty else { throw EditorError(.notFound, "no face found in \(a.name); cover_add puts a box by hand") }
                    var chosen: [FaceTracker.Person]
                    if everyone { chosen = all }
                    else if let who {
                        guard all.indices.contains(who - 1) else { throw EditorError.invalid("person is 1 to \(all.count)", parameter: "person") }
                        chosen = [all[who - 1]]
                    } else {
                        // The one seen most; a second call takes the next.
                        let covers = p.covers.filter { $0.asset == a.id && $0.id != old?.id }
                        let open = all.filter { who in
                            let shows = who.frames.indices.filter { i in
                                guard let f = who.frames[i] else { return false }
                                let t = Time(seconds: s.start + Double(i) * s.step)
                                return FaceTracker.uncovered(f.box, by: covers.compactMap { $0.box(at: t) }) > 0.5
                            }
                            return shows.count * 2 > who.found
                        }
                        guard let first = open.first else { throw EditorError(.conflict, "every face found in \(a.name) is covered already; pass person to cover one again") }
                        chosen = [FaceTracker.rejoined(first, from: Array(open.dropFirst()))]
                    }
                    if old != nil { chosen = [chosen[0]] }
                    var made: [Cover] = []
                    for (n, person) in chosen.enumerated() {
                        var c = Cover(id: old?.id ?? .random("cover"), name: name ?? old?.name ?? "Face \(p.covers.count + n + 1)", asset: a.id,
                                      start: Time(seconds: s.start), step: Time(seconds: s.step),
                                      path: FaceTracker.path(person, aspect: s.aspect, scale: scale, raise: raise))
                        c.color = color ?? old?.color ?? Cover.defaultColor
                        (c.pins, c.from, c.to) = (old?.pins ?? [], old?.from, old?.to)
                        made.append(c)
                    }
                    try ctx.checkCancelled()
                    let steps = made
                    _ = try await EditContext.recording { try await session.apply(steps.map { PutCover(cover: $0) }) }
                    let q = await session.local
                    let left = try await uncovered(q, finder: media.faces, only: Set(q.tracks.flatMap(\.clips).filter { $0.asset == a.id }.map(\.id)))
                    return .object(["covers": .array(zip(made, chosen).map { c, who in
                        .object(["id": .string(c.id.raw), "name": .string(c.name), "foundIn": .number(Double(who.found)), "of": .number(Double(who.frames.count))])
                    }), "otherPeople": .number(Double(all.count - chosen.count)), "uncovered": try JSONValue(encoding: left)])
                }
            },
            Tool("face.check", .read, "Every stretch of the timeline where a face shows and is not covered, with the clip, the time and where the face is. An empty list means none was found; look at the picture too, a face can be missed.", [
                Parameter("clips", .array(.id), "Only these clips; default all"),
            ]) { editor, args in
                let p = await (try await editor.requireSession()).local
                let only = try args.strings("clips").map { Set($0.map { EntityID($0) }) }
                return try await run("face.check") { ctx in
                    let list = try await uncovered(p, finder: media.faces, only: only) { try ctx.checkCancelled(); await ctx.progress($0, $1) }
                    return .object(["uncovered": try JSONValue(encoding: list), "frames": .number(Double(list.map(\.frames).reduce(0, +))),
                                    "covers": .number(Double(p.covers.count))])
                }
            },
            Tool("cover.list", .read, "The covers in the project: what they are on, when they show, the changes made by hand, and where each box is at a time.", [
                Parameter("time", .seconds, "Timeline time to give each box for; default the start of each clip"),
            ]) { editor, args in
                let p = try await editor.requireSession().project
                let time = try args.double("time").map { Time(seconds: $0) }
                let clips = p.tracks.filter { $0.kind != .audio }.flatMap(\.clips)
                return .object(["covers": .array(try p.covers.map { c in
                    var o: [String: JSONValue] = ["id": .string(c.id.raw), "name": .string(c.name), "media": .string(c.asset.raw), "color": .string(c.color),
                                                  "tracked": .bool(c.isTracked), "pins": try JSONValue(encoding: c.pins)]
                    if let f = c.from { o["sourceFrom"] = .number(f.seconds) }
                    if let t = c.to { o["sourceTo"] = .number(t.seconds) }
                    o["clips"] = .array(try clips.filter { $0.asset == c.asset && !$0.uncovered }.map { k in
                        var e: [String: JSONValue] = ["clip": .string(k.id.raw)]
                        let t = time ?? k.start
                        if t >= k.start, t < k.end { e["box"] = try c.box(at: k.sourceTime(at: t)).map { try JSONValue(encoding: $0) } ?? .null }
                        return .object(e)
                    })
                    return .object(o)
                })])
            },
        ]
    }
}

/// Where a point of a clip's picture is on the canvas. The same math as
/// `RenderGraph.quad`, for the picture as shown.
public struct PicturePlace: Sendable {
    /// Canvas size in pixels, and the picture's drawn size before the crop.
    public let canvas: (width: Double, height: Double)
    public let size: (width: Double, height: Double)
    let t: Transform

    public init(_ t: Transform, aspect: Double, canvas s: ProjectSettings) {
        self.t = t
        canvas = (Double(s.width), Double(s.height))
        // `fit` counts what is left after the crop.
        let w = aspect * (1 - t.cropLeft - t.cropRight), h = 1 - t.cropTop - t.cropBottom
        let k = t.fit == .fit ? min(canvas.width / w, canvas.height / h) : max(canvas.width / w, canvas.height / h)
        size = (aspect * k * t.scale, k * t.scale)
    }

    /// Canvas fractions of a point given in fractions of the picture.
    public func onCanvas(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        let cx = (1 + t.cropLeft - t.cropRight) / 2, cy = (1 + t.cropTop - t.cropBottom) / 2
        let dx = (x - cx) * size.width, dy = (y - cy) * size.height
        let r = t.rotation * .pi / 180
        return (t.x + (dx * cos(r) - dy * sin(r)) / canvas.width, t.y + (dx * sin(r) + dy * cos(r)) / canvas.height)
    }

    /// The other way round.
    public func onPicture(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        let cx = (1 + t.cropLeft - t.cropRight) / 2, cy = (1 + t.cropTop - t.cropBottom) / 2
        let px = (x - t.x) * canvas.width, py = (y - t.y) * canvas.height
        let r = -t.rotation * .pi / 180
        return (cx + (px * cos(r) - py * sin(r)) / size.width, cy + (px * sin(r) + py * cos(r)) / size.height)
    }

    /// Whether a point of the picture shows: not cropped away, not outside the canvas.
    public func isOnCanvas(_ x: Double, _ y: Double) -> Bool {
        guard x >= t.cropLeft, x <= 1 - t.cropRight, y >= t.cropTop, y <= 1 - t.cropBottom else { return false }
        let p = onCanvas(x, y)
        return p.x >= 0 && p.x <= 1 && p.y >= 0 && p.y <= 1
    }
}
