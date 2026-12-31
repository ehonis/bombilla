import EditorKit
import Foundation

/// YouTube's resumable upload: https://developers.google.com/youtube/v3/guides/using_resumable_upload_protocol
/// The video exists once its last byte has arrived, so that is the step to be careful about.
struct YouTubeSender: Sender {
    /// A multiple of 256 KB, as YouTube asks.
    static let chunk: Int64 = 8 << 20
    private static let api = "https://www.googleapis.com/youtube/v3"

    private enum Upload { case done(String?), at(Int64), gone }

    func look(_ job: Job) async throws -> Arrival {
        if try job.now().remote != nil { return .there(try await status(job)) }
        if let a = try job.address() {
            switch try await ask(a, job) {
            case .done(let id): if let id { return .there(try keep(id, job)) }
            // The upload is open and lacks its end, so there is no video.
            case .at: return .notThere
            case .gone: break
            }
        }
        let (id, sure) = try await lookFor(job)
        if let id, sure { return .there(try keep(id, job)) }
        return .unknown(id == nil ? "The end of the video was sent, but YouTube's answer was lost and it does not list the video. Look in YouTube Studio before you send it again"
            : "The end of the video was sent, but YouTube's answer was lost. It has a new video of this name: open it to see whether it is this one", link: id.map(Self.link))
    }

    func send(_ job: Job) async throws -> Outcome {
        var address = try job.address(), offset: Int64 = 0
        if let a = address {
            switch try await job.patiently({ try await ask(a, job) }) {
            case .done(let id): return try await finish(id, job)
            case .at(let n): offset = n
            case .gone: address = nil
            }
        }
        // YouTube makes a video public at once when the time is over, and nobody may be looking by now.
        if let at = job.part.publishAt, at <= Date() { throw PostProblem(.refused, "the time it was to go public has passed. Use it for a new post and choose another") }
        let to: String
        if let address { to = address } else {
            to = try await job.patiently { try await begin(job) }
            try job.keep(address: to)
        }

        var lost = 0
        while true {
            let count = min(Self.chunk, job.bytes - offset), start = offset
            job.progress(start)
            do {
                switch try await put(to, start, count, job) {
                case .done(let id): return try await finish(id, job)
                case .at(let n):
                    offset = n
                    if n > start, n < job.bytes { lost = 0 } else { throw PostProblem(.busy, "YouTube takes no more of the file") }
                case .gone: throw PostProblem(.refused, "YouTube dropped the upload")
                }
            } catch let e as PostProblem where [.network, .busy].contains(e.kind) && lost < 5 {
                lost += 1
                try await job.rest(pow(2, Double(lost)))
                // What arrived decides where it goes on, never what was sent.
                switch try await job.patiently({ try await ask(to, job) }) {
                case .done(let id): return try await finish(id, job)
                case .at(let n): offset = n
                case .gone: throw PostProblem(.refused, "YouTube dropped the upload")
                }
            }
        }
    }

    private func begin(_ job: Job) async throws -> String {
        let p = job.part
        // An upload costs a good part of the day's quota, so not for a file that is gone.
        _ = try job.piece(0, 1)
        // Left out, YouTube makes the video public.
        guard let privacy = p.privacy else { throw PostProblem(.refused, "choose who can see it") }
        struct Video: Encodable {
            struct Snippet: Encodable { var title: String, description: String }
            struct Status: Encodable { var privacyStatus: String, publishAt: String?, selfDeclaredMadeForKids = false }
            var snippet: Snippet, status: Status
        }
        var r = URLRequest(url: URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(try await job.token())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.setValue("\(job.bytes)", forHTTPHeaderField: "X-Upload-Content-Length")
        r.setValue(Self.type(job), forHTTPHeaderField: "X-Upload-Content-Type")
        let body = try JSONEncoder().encode(Video(snippet: .init(title: job.post.title(p), description: job.post.caption(p)),
                                                    status: .init(privacyStatus: (p.publishAt == nil ? privacy : .private).rawValue, publishAt: p.publishAt?.ISO8601Format())))
        let reply = try await job.web.send(r, body: body, sent: nil)
        guard reply.ok, let to = reply.headers["location"] else { throw YouTubeSignIn.problem(reply) }
        // The token goes along with every piece, so only to Google.
        guard let u = URL(string: to), u.scheme == "https", u.host?.hasSuffix(".googleapis.com") == true else { throw PostProblem(.refused, "YouTube gave an upload address that is not its own") }
        return to
    }

    private static func type(_ job: Job) -> String { job.part.file.lowercased().hasSuffix(".mov") ? "video/quicktime" : "video/mp4" }

    private func put(_ to: String, _ start: Int64, _ count: Int64, _ job: Job) async throws -> Upload {
        var r = URLRequest(url: URL(string: to)!)
        r.httpMethod = "PUT"
        r.timeoutInterval = 300
        r.setValue(Self.type(job), forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer \(try await job.token())", forHTTPHeaderField: "Authorization")
        r.setValue("bytes \(start)-\(start + count - 1)/\(job.bytes)", forHTTPHeaderField: "Content-Range")
        let data = try job.piece(start, count)
        if start + count == job.bytes { try job.keep { $0.committed = true } }
        return try read(try await job.web.send(r, body: data) { job.progress(start + $0) })
    }

    /// How much of it YouTube has.
    private func ask(_ to: String, _ job: Job) async throws -> Upload {
        var r = URLRequest(url: URL(string: to)!)
        r.httpMethod = "PUT"
        r.setValue("Bearer \(try await job.token())", forHTTPHeaderField: "Authorization")
        r.setValue("bytes */\(job.bytes)", forHTTPHeaderField: "Content-Range")
        return try read(try await job.web.send(r, body: Data(), sent: nil))
    }

    private func read(_ r: Reply) throws -> Upload {
        switch r.status {
        case 200, 201: .done(r.json["id"]?.stringValue)
        // "bytes=0-999": a thousand are there. Without it, none.
        case 308: .at(r.headers["range"]?.split(separator: "-").last.flatMap { Int64($0) }.map { $0 + 1 } ?? 0)
        case 404, 410: .gone
        default: throw YouTubeSignIn.problem(r)
        }
    }

    private func finish(_ id: String?, _ job: Job) async throws -> Outcome {
        if let id { return try keep(id, job) }
        try job.keep { $0.committed = true }
        let (found, sure) = try await lookFor(job)
        guard let found, sure else { throw PostProblem(.busy, "YouTube took the video but did not say where it is") }
        return try keep(found, job)
    }

    private func keep(_ id: String, _ job: Job) throws -> Outcome {
        try job.keep { ($0.remote, $0.committed, $0.arrived) = (id, true, Date()) }
        try job.keep(address: nil)
        return .processing(link: Self.link(id))
    }

    /// Google leaves out the parts of a second or gives them, as it likes.
    static func time(_ s: String) -> Date? { ISO8601DateFormatter().date(from: s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)) }

    private static func link(_ id: String) -> String { "https://www.youtube.com/watch?v=\(id)" }

    func status(_ job: Job) async throws -> Outcome {
        guard let id = try job.now().remote else { throw TurnedDown(message: "YouTube has no such video") }
        let r = try await job.web.get("\(Self.api)/videos", ["part": "status", "id": id], bearer: try await job.token())
        guard r.ok else { throw YouTubeSignIn.problem(r) }
        guard let list = r.json["items"]?.arrayValue else { throw PostProblem(.busy, "YouTube gave an answer that cannot be read") }
        guard let video = list.first else {
            // A new video can take a moment to be listed.
            if let at = try job.now().arrived, at.timeIntervalSinceNow > -3600 { return .processing(link: Self.link(id)) }
            throw TurnedDown(message: "the video is not on YouTube any more")
        }
        let s = video["status"]
        switch s?["uploadStatus"]?.stringValue {
        case "processed":
            let now = s?["privacyStatus"]?.stringValue, asked = job.part.privacy?.rawValue
            if let at = job.part.publishAt, now == "private" {
                let kept = s?["publishAt"]?.stringValue.flatMap(Self.time)
                return .posted(link: Self.link(id), note: kept.map { abs($0.timeIntervalSince(at)) < 60 } == true ? nil : "YouTube did not keep the time it goes public. It stays private until you set one in YouTube Studio")
            }
            return .posted(link: Self.link(id), note: now == asked ? nil : "YouTube shows it as \(now ?? "?"), not \(asked ?? "?"). Change it in YouTube Studio")
        case "failed": throw TurnedDown(message: "YouTube could not use the file (\(s?["failureReason"]?.stringValue ?? "no reason given"))")
        case "rejected": throw TurnedDown(message: "YouTube turned the video down (\(s?["rejectionReason"]?.stringValue ?? "no reason given"))")
        case "deleted": throw TurnedDown(message: "the video was deleted on YouTube")
        default: return .processing(link: Self.link(id))
        }
    }

    /// The newest video of this title since it was sent. `sure`: it is the only one as long in bytes as the file.
    private func lookFor(_ job: Job) async throws -> (id: String?, sure: Bool) {
        let token = try await job.token()
        let c = try await job.web.get("\(Self.api)/channels", ["part": "contentDetails", "mine": "true"], bearer: token)
        guard c.ok, let list = c.json["items"]?.arrayValue?.first?["contentDetails"]?["relatedPlaylists"]?["uploads"]?.stringValue else { throw YouTubeSignIn.problem(c) }
        let r = try await job.web.get("\(Self.api)/playlistItems", ["part": "snippet", "playlistId": list, "maxResults": "20"], bearer: token)
        if r.status == 404 { return (nil, false) }
        guard r.ok else { throw YouTubeSignIn.problem(r) }
        let since = (try job.now().sent ?? .distantPast).addingTimeInterval(-60)
        let ids = (r.json["items"]?.arrayValue ?? []).filter {
            $0["snippet"]?["title"]?.stringValue == job.post.title(job.part) && ($0["snippet"]?["publishedAt"]?.stringValue.flatMap(Self.time) ?? .distantPast) >= since
        }.compactMap { $0["snippet"]?["resourceId"]?["videoId"]?.stringValue }.filter { [others = job.others()] in !others.contains($0) }
        guard !ids.isEmpty else { return (nil, false) }
        // Another cut can have the same title. The file's size tells them apart; only the owner sees it.
        let v = try await job.web.get("\(Self.api)/videos", ["part": "fileDetails", "id": ids.joined(separator: ",")], bearer: token)
        let sizes = (v.json["items"]?.arrayValue ?? []).compactMap { i in i["fileDetails"]?["fileSize"]?.stringValue.map { (id: i["id"]?.stringValue, size: $0) } }
        let same = sizes.filter { $0.size == "\(job.bytes)" }.compactMap(\.id)
        // One whose size is not told could be it as well.
        return (same.first ?? ids.first, same.count == 1 && sizes.count == ids.count)
    }
}
