import EditorKit
import Foundation

/// YouTube's resumable upload: https://developers.google.com/youtube/v3/guides/using_resumable_upload_protocol
/// The video exists once its last byte has arrived, so that is the step to be careful about.
struct YouTubeSender: Sender {
    /// A multiple of 256 KB, as YouTube asks.
    static let chunk: Int64 = 8 << 20
    private static let api = "https://www.googleapis.com/youtube/v3"

    private enum Upload { case done(String?), at(Int64), gone }

    func send(_ job: Job) async throws -> Outcome {
        if try job.now().remote != nil {
            // An earlier try got through. Only a video YouTube turned down is sent again.
            do { return try await status(job) } catch let e as PostProblem where e.kind == .refused {}
            try job.keep { ($0.remote, $0.link, $0.committed) = (nil, nil, false) }
        }
        var address = try job.address(), offset: Int64 = 0
        if let a = address {
            let there = try await job.patiently { try await ask(a, job) }
            switch there {
            case .done(let id): return try await finish(id, job)
            case .at(let n): offset = n
            case .gone: address = nil
            }
        }
        if address == nil, try job.now().committed {
            if let id = try await lookFor(job) { return try await finish(id, job) }
            throw Unsure(message: "The last part of the video was sent, but YouTube's answer was lost and it does not list the video. Look in YouTube Studio before you send it again")
        }
        let to: String
        if let address { to = address } else {
            to = try await job.patiently { try await begin(job) }
            try job.keep(address: to)
        }

        var lost = 0
        while true {
            let count = min(Self.chunk, job.bytes - offset), start = offset
            if start + count == job.bytes { try job.keep { $0.committed = true } }
            job.progress(start)
            do {
                switch try await put(to, start, count, job) {
                case .done(let id): return try await finish(id, job)
                case .at(let n):
                    if n > start { lost = 0 }
                    offset = n
                case .gone: throw PostProblem(.refused, "YouTube dropped the upload. Try again to start it over")
                }
            } catch let e as PostProblem where [.network, .busy].contains(e.kind) && lost < 5 {
                lost += 1
                try await job.rest(pow(2, Double(lost)))
                // What arrived decides where it goes on, not what was sent.
                if let now = try? await ask(to, job) {
                    switch now {
                    case .done(let id): return try await finish(id, job)
                    case .at(let n): offset = n
                    case .gone: break
                    }
                }
            }
        }
    }

    private func begin(_ job: Job) async throws -> String {
        let p = job.part
        // Left out, YouTube makes the video public.
        guard let privacy = p.privacy else { throw PostProblem(.refused, "choose who can see it") }
        struct Video: Encodable {
            struct Snippet: Encodable { var title: String, description: String }
            struct Status: Encodable { var privacyStatus: String, selfDeclaredMadeForKids = false }
            var snippet: Snippet, status: Status
        }
        var r = URLRequest(url: URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(try await job.token())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.setValue("\(job.bytes)", forHTTPHeaderField: "X-Upload-Content-Length")
        r.setValue(p.file.lowercased().hasSuffix(".mov") ? "video/quicktime" : "video/mp4", forHTTPHeaderField: "X-Upload-Content-Type")
        let body = try JSONEncoder().encode(Video(snippet: .init(title: job.post.title, description: job.post.caption(p)), status: .init(privacyStatus: privacy.rawValue)))
        let reply = try await job.web.send(r, body: body, sent: nil)
        guard reply.ok, let to = reply.headers["location"] else { throw YouTubeSignIn.problem(reply) }
        // The token goes along with every piece, so only to Google.
        guard let u = URL(string: to), u.scheme == "https", u.host?.hasSuffix(".googleapis.com") == true else { throw PostProblem(.refused, "YouTube gave an upload address that is not its own") }
        return to
    }

    private func put(_ to: String, _ start: Int64, _ count: Int64, _ job: Job) async throws -> Upload {
        var r = URLRequest(url: URL(string: to)!)
        r.httpMethod = "PUT"
        r.timeoutInterval = 300
        r.setValue("Bearer \(try await job.token())", forHTTPHeaderField: "Authorization")
        r.setValue("bytes \(start)-\(start + count - 1)/\(job.bytes)", forHTTPHeaderField: "Content-Range")
        return try read(try await job.web.send(r, body: try job.piece(start, count)) { job.progress(start + $0) })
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
        var found = id
        if found == nil { found = try await lookFor(job) }
        guard let id = found else { throw Unsure(message: "YouTube took the video but did not say where it is. Look in YouTube Studio") }
        try job.keep { ($0.remote, $0.committed) = (id, true) }
        try job.keep(address: nil)
        return .processing(link: Self.link(id))
    }

    private static func link(_ id: String) -> String { "https://www.youtube.com/watch?v=\(id)" }

    func status(_ job: Job) async throws -> Outcome {
        guard let id = try job.now().remote else { throw PostProblem(.refused, "YouTube has no such video") }
        let r = try await job.web.get("\(Self.api)/videos", ["part": "status", "id": id], bearer: try await job.token())
        guard r.ok else { throw YouTubeSignIn.problem(r) }
        guard let s = r.json["items"]?.arrayValue?.first?["status"] else {
            // A new video can take a moment to be listed.
            if let sent = try job.now().sent, sent.timeIntervalSinceNow > -3600 { return .processing(link: Self.link(id)) }
            throw PostProblem(.refused, "the video is not on YouTube any more")
        }
        switch s["uploadStatus"]?.stringValue {
        case "processed":
            let now = s["privacyStatus"]?.stringValue, asked = job.part.privacy?.rawValue
            return .posted(link: Self.link(id), note: now == asked ? nil : "YouTube shows it as \(now ?? "?"), not \(asked ?? "?"). Change it in YouTube Studio")
        case "failed": throw PostProblem(.refused, "YouTube could not use the file (\(s["failureReason"]?.stringValue ?? "no reason given"))")
        case "rejected": throw PostProblem(.refused, "YouTube turned the video down (\(s["rejectionReason"]?.stringValue ?? "no reason given"))")
        case "deleted": throw PostProblem(.refused, "the video was deleted on YouTube")
        default: return .processing(link: Self.link(id))
        }
    }

    /// The video among the channel's latest, by its title and time.
    private func lookFor(_ job: Job) async throws -> String? {
        let token = try await job.token()
        let c = try await job.web.get("\(Self.api)/channels", ["part": "contentDetails", "mine": "true"], bearer: token)
        guard c.ok, let list = c.json["items"]?.arrayValue?.first?["contentDetails"]?["relatedPlaylists"]?["uploads"]?.stringValue else { throw YouTubeSignIn.problem(c) }
        let r = try await job.web.get("\(Self.api)/playlistItems", ["part": "snippet", "playlistId": list, "maxResults": "20"], bearer: token)
        if r.status == 404 { return nil }
        guard r.ok else { throw YouTubeSignIn.problem(r) }
        let since = (try job.now().sent ?? .distantPast).addingTimeInterval(-60)
        return r.json["items"]?.arrayValue?.first {
            $0["snippet"]?["title"]?.stringValue == job.post.title && ($0["snippet"]?["publishedAt"]?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) } ?? .distantPast) >= since
        }?["snippet"]?["resourceId"]?["videoId"]?.stringValue
    }
}
