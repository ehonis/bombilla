import AVFoundation
import CryptoKit
import EditorCore
import Foundation
import ImageIO
import Vision

/// Finds the faces in the frames of a media file with Apple Vision: face
/// rectangles, and the heads of bodies whose face was not found (turned
/// away, far off, half hidden). Everything stays on this Mac. What was found
/// is kept in the caches folder, a chunk of source time at a time.
public actor FaceFinder {
    /// The frames looked at, in order.
    public struct Frames: Codable, Sendable {
        /// Source seconds.
        public var times: [Double] = []
        public var faces: [[FoundFace]] = []

        /// The frame of the file shown at a source time.
        public func index(at t: Double) -> Int? {
            var lo = 0, hi = times.count
            while lo < hi { let m = (lo + hi) / 2; if times[m] <= t + 0.002 { lo = m + 1 } else { hi = m } }
            return times.isEmpty ? nil : max(0, lo - 1)
        }
    }

    static let version = "faces-1"
    static let chunk = 10.0
    /// Longest side of the pictures looked at. Vision scales them down
    /// itself; larger ones only cost time.
    static let lookSize = 1600

    private var busy: [String: Task<Frames, Error>] = [:]

    public init() {}

    static func folder(_ a: MediaAsset) -> URL {
        let key = SHA256.hash(data: Data("\(version)|\(a.path)|\(a.fingerprint)".utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Bombilla/faces/\(key)", isDirectory: true)
    }

    /// The faces between two source times (whole chunks around them).
    public func frames(_ a: MediaAsset, from: Double, to: Double,
                       progress: @escaping @Sendable (Int, Int) async throws -> Void = { _, _ in }) async throws -> Frames {
        if a.isImage { return Frames(times: [0], faces: [try Self.look(atPicture: a)]) }
        let last = max(0, Int((a.info.duration.seconds - 0.001) / Self.chunk))
        let first = min(last, max(0, Int(from / Self.chunk))), end = min(last, max(first, Int(max(0, to - 0.001) / Self.chunk)))
        var out = Frames()
        for k in first...end {
            try Task.checkCancellation()
            try await progress(k - first, end - first + 1)
            let f = try await one(a, k)
            out.times += f.times
            out.faces += f.faces
        }
        return out
    }

    private func one(_ a: MediaAsset, _ k: Int) async throws -> Frames {
        let file = Self.folder(a).appendingPathComponent("\(k).json")
        if let d = try? Data(contentsOf: file), let f = try? JSONDecoder().decode(Frames.self, from: d) { return f }
        if let running = busy[file.path] { return try await running.value }
        let task = Task.detached(priority: .userInitiated) { try await Self.look(a, from: Double(k) * Self.chunk, to: Double(k + 1) * Self.chunk) }
        busy[file.path] = task
        defer { busy[file.path] = nil }
        let f = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(f).write(to: file, options: .atomic)
        return f
    }

    private static func look(_ a: MediaAsset, from: Double, to: Double) async throws -> Frames {
        let asset = AVURLAsset(url: URL(fileURLWithPath: a.path), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditorError.invalid("media \(a.id) has no picture") }
        let (size, transform, segments) = try await track.load(.naturalSize, .preferredTransform, .segments)
        let rotation = ((Int((atan2(transform.b, transform.a) * 180 / .pi).rounded()) % 360) + 360) % 360
        let window = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600_000), end: CMTime(seconds: to, preferredTimescale: 600_000))
        let sideways = rotation == 90 || rotation == 270
        let aspect = sideways ? size.height / size.width : size.width / size.height
        let start = DecodeStart.earlierStart(track, segments: segments, at: window.start) ?? window.start
        let scale = min(1, Double(lookSize) / Double(max(size.width, size.height)))
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: start, end: window.end)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey as String: max(2, Int((size.width * scale / 2).rounded()) * 2),
            kCVPixelBufferHeightKey as String: max(2, Int((size.height * scale / 2).rounded()) * 2),
        ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw EditorError(.io, "cannot read \(a.name): \(reader.error?.localizedDescription ?? "")") }
        var f = Frames()
        while let sb = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let t = CMSampleBufferGetPresentationTimeStamp(sb)
            guard let pb = CMSampleBufferGetImageBuffer(sb), t >= window.start, t < window.end, f.times.last.map({ t.seconds > $0 }) ?? true else { continue }
            f.times.append(t.seconds)
            f.faces.append(try autoreleasepool { try find(VNImageRequestHandler(cvPixelBuffer: pb, orientation: MatteStore.orientation(rotation)), aspect: aspect) })
        }
        if reader.status == .failed { throw EditorError(.io, "cannot read \(a.name): \(reader.error?.localizedDescription ?? "")") }
        return f
    }

    private static func look(atPicture a: MediaAsset) throws -> [FoundFace] {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: a.path) as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: lookSize] as CFDictionary) else { throw EditorError(.io, "cannot read \(a.name)") }
        return try find(VNImageRequestHandler(cgImage: img), aspect: Double(img.width) / Double(img.height))
    }

    private static func find(_ handler: VNImageRequestHandler, aspect: Double) throws -> [FoundFace] {
        let faces = VNDetectFaceRectanglesRequest(), bodies = VNDetectHumanBodyPoseRequest()
        try handler.perform([faces, bodies])
        // Vision counts from the bottom left.
        func short(_ v: Double) -> Double { (v * 100_000).rounded() / 100_000 }
        var out = (faces.results ?? []).filter { $0.confidence >= 0.4 }.map { o in
            let r = o.boundingBox
            return FoundFace(box: Box(x: short(r.midX), y: short(1 - r.midY), width: short(r.width), height: short(r.height)), confidence: Double(o.confidence))
        }
        for b in bodies.results ?? [] {
            guard let head = head(b, aspect: aspect), !out.contains(where: { f in
                abs(f.box.x - head.box.x) < (f.box.width + head.box.width) / 2 && abs(f.box.y - head.box.y) < (f.box.height + head.box.height) / 2
            }) else { continue }
            out.append(head)
        }
        return out
    }

    /// Where the face of a body is, from its eyes, ears, nose and neck.
    private static func head(_ b: VNHumanBodyPoseObservation, aspect: Double) -> FoundFace? {
        guard let all = try? b.recognizedPoints(.all) else { return nil }
        func at(_ n: VNHumanBodyPoseObservation.JointName) -> CGPoint? { all[n].flatMap { $0.confidence > 0.3 ? $0.location : nil } }
        let parts = [VNHumanBodyPoseObservation.JointName.nose, .leftEye, .rightEye, .leftEar, .rightEar]
        let points = parts.compactMap(at)
        guard points.count >= 2 else { return nil }
        let confidence = parts.compactMap { all[$0]?.confidence }.filter { $0 > 0.3 }.reduce(0, +) / Float(points.count)
        // Rough proportions of a head, measured in heights of the picture.
        func far(_ a: CGPoint?, _ b: CGPoint?) -> Double {
            guard let a, let b else { return 0 }
            return hypot((a.x - b.x) * aspect, a.y - b.y)
        }
        let eye = at(.leftEye) ?? at(.rightEye), ear = at(.leftEar) ?? at(.rightEar)
        let size = max(far(at(.leftEar), at(.rightEar)) * 1.1, far(at(.leftEye), at(.rightEye)) * 2.4, far(eye, ear) * 1.8, far(at(.nose), at(.neck)) * 0.9)
        guard size > 0 else { return nil }
        let x = points.map(\.x).reduce(0, +) / Double(points.count), y = points.map(\.y).reduce(0, +) / Double(points.count)
        return FoundFace(box: Box(x: x, y: 1 - y, width: size / aspect, height: size), confidence: Double(confidence), fromBody: true)
    }
}
