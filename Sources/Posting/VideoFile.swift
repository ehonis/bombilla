import AVFoundation
import EditorCore
import EditorKit
import Foundation

/// What the platforms' rules look at in a video file.
public struct VideoFile: Equatable, Sendable {
    public var path: String
    public var bytes: Int64
    public var seconds: Double
    /// As it is shown, turned the right way up.
    public var width: Int, height: Int
    public var fps: Double
    /// Such as `hvc1`, `avc1` or `apch`.
    public var codec: String
    public var megabitsPerSecond: Double
    public var audio: (codec: String, rate: Double, channels: Int)?
    /// The index is at the front, so a platform can read it while it arrives.
    public var indexFirst: Bool
    public var fingerprint: String

    public var name: String { (path as NSString).lastPathComponent }
    public var isTall: Bool { height > width }
    /// YouTube makes a Short of a tall or square video of up to three minutes.
    public var isShort: Bool { height >= width && seconds <= 180 }

    public static func == (a: Self, b: Self) -> Bool { a.path == b.path && a.fingerprint == b.fingerprint }

    /// Size, time and the file itself: another one put in its place is another file, even as large and as old.
    public static func mark(_ url: URL) throws -> String {
        let n = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        return "\(try Editor.fingerprint(url))-\(n?.uint64Value ?? 0)"
    }

    public static func read(_ path: String) async throws -> VideoFile {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw EditorError(.notFound, "no file at \(url.path)") }
        let print = try mark(url)
        let asset = AVURLAsset(url: url)
        guard let v = try? await asset.loadTracks(withMediaType: .video).first else { throw EditorError(.invalid, "\(url.lastPathComponent) is not a video this Mac can read") }
        let (size, turn, fps, rate, kinds) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions)
        let shown = size.applying(turn), seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite else { throw EditorError(.invalid, "\(url.lastPathComponent) does not say how long it is") }
        var audio: (String, Double, Int)?
        if let a = try await asset.loadTracks(withMediaType: .audio).first, let f = try await a.load(.formatDescriptions).first, let d = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
            audio = (four(d.mFormatID), d.mSampleRate, Int(d.mChannelsPerFrame))
        }
        return VideoFile(path: url.path, bytes: (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0,
                         seconds: seconds, width: Int(abs(shown.width).rounded()), height: Int(abs(shown.height).rounded()), fps: Double(fps),
                         codec: kinds.first.map { four(CMFormatDescriptionGetMediaSubType($0)) } ?? "?", megabitsPerSecond: Double(rate) / 1e6, audio: audio,
                         indexFirst: indexFirst(url), fingerprint: print)
    }

    private static func four(_ c: FourCharCode) -> String { String(decoding: [24, 16, 8, 0].map { UInt8(c >> $0 & 255) }, as: UTF8.self).trimmingCharacters(in: .whitespaces) }

    /// Walks the file's top-level boxes until the index (`moov`) or the pictures (`mdat`).
    private static func indexFirst(_ url: URL) -> Bool {
        guard let f = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? f.close() }
        var at: UInt64 = 0
        for _ in 0..<64 {
            guard (try? f.seek(toOffset: at)) != nil, let h = try? f.read(upToCount: 16), h.count >= 8 else { return false }
            let b = [UInt8](h), kind = String(decoding: b[4..<8], as: UTF8.self)
            if kind == "moov" { return true }
            if kind == "mdat" { return false }
            var size = b[0..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if size == 1, b.count == 16 { size = b[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
            // A broken file can claim any size.
            guard size >= 8, size < 1 << 56 else { return false }
            at += size
        }
        return false
    }
}

/// Something to know about a part before it is sent.
public struct Check: Codable, Equatable, Sendable {
    /// It cannot be sent like this.
    public var stops: Bool
    public var text: String

    public init(stops: Bool, text: String) { (self.stops, self.text) = (stops, text) }
}

/// A caption as it is shown before it is sent, so that nothing in it goes unseen.
public enum LastLook {
    /// Empty lines that would push the rest out of sight are counted instead.
    public static func shown(_ caption: String) -> String {
        var out: [String] = [], empty = 0
        func close() { if empty > 2 { out.append("(\(empty) empty lines)") } else { out += Array(repeating: "", count: empty) }; empty = 0 }
        for line in caption.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.allSatisfy({ $0.isWhitespace || $0.unicodeScalars.allSatisfy { $0.properties.isDefaultIgnorableCodePoint } }) { empty += 1 } else { close(); out.append(String(line)) }
        }
        close()
        return out.joined(separator: "\n")
    }

    /// Said beside the platform's name when the caption takes more than a glance.
    public static func length(_ caption: String) -> String? {
        let lines = shown(caption).split(separator: "\n", omittingEmptySubsequences: false).count
        return lines > 6 || caption.count > 400 ? "Long caption: \(caption.count) characters, \(lines) lines. Scroll to its end" : nil
    }
}

extension Platform {
    /// The file a platform most likely wants among several versions: a wide one
    /// for YouTube, a tall one for the others.
    public func pick(_ files: [VideoFile]) -> VideoFile? {
        files.first { $0.isTall == (self != .youtube) } ?? files.first
    }

    /// The same for one of several parts: only what the account does not get yet,
    /// so a Short and a long video each find their card.
    public func pick(_ files: [VideoFile], for part: Part, of post: Post) -> VideoFile? {
        let used = post.parts.filter { $0.id != part.id && $0.platform == self && $0.account == part.account && !$0.file.isEmpty }.map(\.file)
        return used.isEmpty ? pick(files) : pick(files.filter { !used.contains($0.path) })
    }

    /// Checks a part against the platform's published limits, as of December 2026.
    /// `file` is nil when it could not be read.
    public func checks(_ part: Part, of post: Post, file: VideoFile?, account: Account?) -> [Check] {
        var out: [Check] = []
        func stop(_ s: String) { out.append(Check(stops: true, text: s)) }
        func note(_ s: String) { out.append(Check(stops: false, text: s)) }

        if let account, account.platform == self {
            if account.state != .connected { stop("\(account.name): \(account.problem ?? "connect this account again under Accounts")") }
            let more = post.parts.filter { $0.id != part.id && $0.platform == self && $0.account == part.account }
            // A Short and a long video go to one channel in one post.
            if self == .youtube { if more.contains(where: { $0.file == part.file && !part.file.isEmpty }) { stop("\(account.name) is there twice, and would get this video twice. Choose another for one of them") } }
            else if !more.isEmpty { stop("\(account.name) is there twice, and would get the video twice") }
        } else { stop("Choose an account. Connect one under Accounts") }

        let caption = post.caption(part), title = post.title(part)
        switch self {
        case .youtube:
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { stop("YouTube needs a title") }
            if title.count > 100 { stop("The title has \(title.count) characters, and YouTube takes 100") }
            if caption.count > 5000 { stop("The caption has \(caption.count) characters, and YouTube takes 5,000") }
            if (title + caption).contains(where: { "<>".contains($0) }) { stop("YouTube takes no < or > in the title or caption") }
            if part.privacy == nil { stop("Choose who can see it") }
            if let at = part.publishAt {
                if part.privacy != .public { stop("Only a video for everyone goes public at a set time") }
                else if at.timeIntervalSinceNow < 60 { stop("The time it goes public has passed. Choose another") }
                else if at.timeIntervalSinceNow < 3600 { note("If the upload takes longer than that, it is public as soon as it is there") }
            }
            note("Goes up as not made for kids. YouTube Studio can change that")
        case .instagram:
            if caption.count > 2200 { stop("The caption has \(caption.count) characters, and Instagram takes 2,200") }
            let words = caption.split(whereSeparator: \.isWhitespace)
            let tags = caption.filter { $0 == "#" }.count, names = words.filter { $0.contains("@") }.count
            if tags > 30 { stop("\(tags) hashtags, and Instagram takes 30") }
            if names > 20 { stop("\(names) names with @, and Instagram takes 20") }
            note("Instagram posts are public to everyone who can see the account")
        case .tiktok:
            note("Goes to your TikTok inbox as a draft. You add the caption and post it on your phone")
        }

        guard let f = file else { stop("The file cannot be read. Choose another"); return out }
        if let was = part.fingerprint, was != f.fingerprint { stop("\(f.name) changed since it was checked. Look at it again") }
        let mbps = String(format: "%.0f", f.megabitsPerSecond), mb = Int((Double(f.bytes) / 1e6).rounded(.up)), time = Self.time(f.seconds)
        let again = "Export it with the social preset"
        switch self {
        case .youtube:
            if f.bytes > 256 << 30 { stop("\(f.name) is over YouTube's 256 GB") }
            if f.seconds > 12 * 3600 { stop("YouTube takes up to 12 hours") }
            else if f.seconds > 900 { note("Over 15 minutes: YouTube takes it only if your phone number is verified there") }
            note(f.isShort ? "Will be a Short: it is \(f.isTall ? "vertical" : "square") and up to 3 minutes" : "Will be a regular video")
        case .instagram:
            if !["hvc1", "hev1", "avc1", "avc3"].contains(f.codec) { stop("Instagram takes HEVC and H.264 video. \(again)") }
            if f.seconds < 3 || f.seconds > 900 { stop("It lasts \(time), and Instagram takes 3 seconds to 15 minutes") }
            if f.bytes > 300_000_000 { stop("It has \(mb) MB, and Instagram takes 300. \(again)") }
            if f.width > 1920 { stop("It is \(f.width) pixels wide, and Instagram takes 1920. \(again)") }
            if f.fps < 22.9 || f.fps > 60.1 { stop("It has \(Int(f.fps.rounded())) frames a second, and Instagram takes 23 to 60. \(again)") }
            if f.megabitsPerSecond > 25 { stop("It has \(mbps) Mbps, and Instagram takes 25. \(again)") }
            if !f.indexFirst { stop("Its index is at the end of the file, and Instagram wants it in front. Export it again") }
            if let a = f.audio, a.codec != "aac" || a.rate > 48_000 || a.channels > 2 { stop("Instagram takes AAC sound, up to 48 kHz, mono or stereo. \(again)") }
            if !f.isTall { note("Not vertical: Instagram shows it with empty space around it") }
        case .tiktok:
            if !["hvc1", "hev1", "avc1", "avc3", "vp08", "vp09"].contains(f.codec) { stop("TikTok takes H.264, HEVC, VP8 and VP9 video. \(again)") }
            if !["mp4", "mov", "webm"].contains((f.path as NSString).pathExtension.lowercased()) { stop("TikTok takes MP4, MOV and WebM files") }
            if f.fps < 22.9 || f.fps > 60.1 { stop("It has \(Int(f.fps.rounded())) frames a second, and TikTok takes 23 to 60. \(again)") }
            if min(f.width, f.height) < 360 || max(f.width, f.height) > 4096 { stop("It is \(f.width)×\(f.height), and TikTok takes sides of 360 to 4096 pixels. \(again)") }
            if f.seconds > 600 { stop("It lasts \(time), and TikTok takes 10 minutes") }
            if f.bytes > 4_000_000_000 { stop("It has \(mb) MB, and TikTok takes 4,000. \(again)") }
            if !f.isTall { note("Not vertical: TikTok shows it with empty space around it") }
        }
        return out
    }

    static func time(_ s: Double) -> String { s < 60 ? "\(Int(s.rounded())) seconds" : String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}
