import EditorKit
import Foundation

/// A draft for the person's TikTok inbox: https://developers.tiktok.com/doc/content-posting-api-reference-upload-video
/// They add the caption and post it on the phone, so nothing here is "posted" until TikTok says PUBLISH_COMPLETE.
struct TikTokSender: Sender {
    private static let api = TikTokSignIn.api
    static let inInbox = "Open TikTok on your phone. The video is in your inbox there: paste the caption and post it"

    /// TikTok's rule: pieces of 5 to 64 MB, the last one up to 128 with what is left over, and a small file whole.
    static func pieces(_ bytes: Int64) -> (size: Int64, count: Int64) {
        let size: Int64 = 32_000_000
        return bytes <= 64_000_000 ? (bytes, 1) : (size, bytes / size)
    }

    private struct Draft { var state: String, bytes: Int64, why: String? }

    func look(_ job: Job) async throws -> Arrival {
        guard try job.now().remote != nil else { return .unknown("TikTok's answer was lost. Look in your TikTok inbox before you send it again") }
        for n in 1...3 {
            let d = try await ask(job)
            if d.state != "PROCESSING_UPLOAD" || d.bytes >= job.bytes { return .there(try finish(try outcome(d), job)) }
            // The last piece can still be on its way into the count.
            if n < 3 { try await job.rest(5) }
        }
        // Without its address the upload was closed after the end was sent, so a short count proves nothing.
        return try job.address() == nil ? .unknown("The end of the video was sent, but TikTok's answer was lost. Look in your TikTok inbox before you send it again") : .notThere
    }

    func status(_ job: Job) async throws -> Outcome { try outcome(try await ask(job)) }

    func send(_ job: Job) async throws -> Outcome {
        var address = try job.address(), offset: Int64 = 0
        if try job.now().remote == nil { address = nil }
        if address != nil {
            do {
                let d = try await job.patiently { try await ask(job) }
                switch d.state {
                case "PROCESSING_UPLOAD": offset = d.bytes
                case "FAILED": address = nil
                default: return try finish(try outcome(d), job)
                }
            } catch let e as PostProblem where e.kind == .refused {
                // TikTok does not know the draft any more, and it never had its end.
                address = nil
            }
        }
        let to: String
        if let address { to = address } else {
            let (id, new) = try await job.patiently { try await begin(job) }
            // In this order: an address without its draft could not be asked about.
            try job.keep { $0.remote = id }
            try job.keep(address: new)
            (to, offset) = (new, 0)
        }

        let (size, count) = Self.pieces(job.bytes)
        // `open`: an answer about the last piece was lost.
        var lost = 0, open = false
        while offset < job.bytes {
            let n = min(offset / size, count - 1), end = n == count - 1 ? job.bytes : (n + 1) * size
            job.progress(offset)
            do {
                let start = offset, r = try await put(to, start, end - start, job)
                switch r.status {
                case 200, 201, 206: (offset, lost) = (end, 0)
                case 416: throw PostProblem(.busy, "TikTok has another part of the file")
                case 403, 404:
                    let d = try await job.patiently { try await ask(job) }
                    if d.state != "PROCESSING_UPLOAD" || d.bytes >= job.bytes { return try finish(try outcome(d), job) }
                    try job.keep(address: nil)
                    if open { throw PostProblem(.refused, "TikTok took no more of the upload and does not say that it has the end") }
                    // It lasts an hour. Without its end the draft is worth nothing.
                    try job.keep { $0.committed = false }
                    throw PostProblem(.refused, "TikTok's hour for this upload is over. Try again to start it anew")
                case 500...: throw PostProblem(.busy, "TikTok is busy: status \(r.status)")
                default: throw PostProblem(.refused, "TikTok did not take the file: status \(r.status)")
                }
            } catch let e as PostProblem where [.network, .busy].contains(e.kind) && lost < 5 {
                (lost, open) = (lost + 1, try job.now().committed)
                try await job.rest(pow(2, Double(lost)))
                let d = try await job.patiently { try await ask(job) }
                guard d.state == "PROCESSING_UPLOAD" else { return try finish(try outcome(d), job) }
                offset = d.bytes
            }
        }
        return try finish(.processing(link: nil), job)
    }

    private func finish(_ o: Outcome, _ job: Job) throws -> Outcome {
        try job.keep { ($0.committed, $0.arrived) = (true, Date()) }
        try job.keep(address: nil)
        return o
    }

    private func post(_ path: String, _ body: some Encodable, _ job: Job) async throws -> JSONValue {
        var r = URLRequest(url: URL(string: "\(Self.api)/post/publish/\(path)/")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(try await job.token())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let reply = try await job.web.send(r, body: try JSONEncoder().encode(body), sent: nil)
        guard reply.ok, reply.json["error"]?["code"]?.stringValue == "ok", let data = reply.json["data"] else { throw TikTokSignIn.problem(reply) }
        return data
    }

    private func begin(_ job: Job) async throws -> (id: String, address: String) {
        struct Ask: Encodable {
            struct Source: Encodable { var source = "FILE_UPLOAD", video_size: Int64, chunk_size: Int64, total_chunk_count: Int64 }
            var source_info: Source
        }
        // TikTok takes five drafts a day, so none for a file that is gone.
        _ = try job.piece(0, 1)
        let (size, count) = Self.pieces(job.bytes)
        let d = try await post("inbox/video/init", Ask(source_info: .init(video_size: job.bytes, chunk_size: size, total_chunk_count: count)), job)
        guard let id = d["publish_id"]?.stringValue, let to = d["upload_url"]?.stringValue else { throw PostProblem(.refused, "TikTok gave no place for the video") }
        guard let u = URL(string: to), u.scheme == "https", u.host?.hasSuffix(".tiktokapis.com") == true else { throw PostProblem(.refused, "TikTok gave an upload address that is not its own") }
        return (id, to)
    }

    /// Without the token: the address is the permission.
    private func put(_ to: String, _ start: Int64, _ count: Int64, _ job: Job) async throws -> Reply {
        var r = URLRequest(url: URL(string: to)!)
        r.httpMethod = "PUT"
        r.timeoutInterval = 300
        r.setValue(["mov": "video/quicktime", "webm": "video/webm"][(job.part.file as NSString).pathExtension.lowercased()] ?? "video/mp4", forHTTPHeaderField: "Content-Type")
        r.setValue("bytes \(start)-\(start + count - 1)/\(job.bytes)", forHTTPHeaderField: "Content-Range")
        let data = try job.piece(start, count)
        if start + count == job.bytes { try job.keep { $0.committed = true } }
        return try await job.web.send(r, body: data) { job.progress(start + $0) }
    }

    private func ask(_ job: Job) async throws -> Draft {
        let d = try await post("status/fetch", ["publish_id": try job.now().remote ?? ""], job)
        guard let state = d["status"]?.stringValue else { throw PostProblem(.busy, "TikTok gave an answer that cannot be read") }
        return Draft(state: state, bytes: Int64(d["uploaded_bytes"]?.doubleValue ?? 0), why: d["fail_reason"]?.stringValue)
    }

    private func outcome(_ d: Draft) throws -> Outcome {
        switch d.state {
        case "SEND_TO_USER_INBOX": return .waiting(Self.inInbox)
        case "PUBLISH_COMPLETE": return .posted(link: nil)
        case "FAILED": throw TurnedDown(message: Self.words(d.why))
        default: return .processing(link: nil)
        }
    }

    private static func words(_ why: String?) -> String {
        switch why {
        case "file_format_check_failed": "TikTok cannot use this kind of file. Export it with the social preset"
        case "duration_check_failed": "TikTok does not take a video of this length"
        case "frame_rate_check_failed": "TikTok does not take this frame rate. Export it with the social preset"
        case "picture_size_check_failed": "TikTok does not take this picture size. Export it with the social preset"
        case "internal": "TikTok had a problem of its own. Try again"
        case "publish_cancelled": "the draft was cancelled"
        case "auth_removed": "Bombilla was removed from your TikTok account while the video went up. Connect again"
        case "spam_risk_too_many_posts": "this account has made as many posts through apps as TikTok allows in 24 hours"
        case "spam_risk", "spam_risk_text", "spam_risk_user_banned_from_posting": "TikTok does not let this account post right now"
        default: "TikTok could not use the video (\(why ?? "no reason given"))"
        }
    }
}
