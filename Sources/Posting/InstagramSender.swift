import EditorKit
import Foundation

/// A Reel, uploaded from this Mac: https://developers.facebook.com/documentation/instagram-platform/content-publishing
/// The video goes into a container that nobody sees. A second request publishes it, and that is the step to be careful about.
struct InstagramSender: Sender {
    private static let graph = InstagramSignIn.graph

    private struct Container {
        /// Such as FINISHED: ready, and not out yet. nil: Meta does not know the container (any more).
        var state: String?
        /// How much of the file is there.
        var bytes: Int64 = 0
        var why = ""
    }

    func look(_ job: Job) async throws -> Arrival {
        if let id = try job.now().remote {
            try job.keep { $0.message = "Asking Instagram what became of it. That can take a few minutes" }
            switch try await settled(id, job).state {
            case "PUBLISHED": return .there(await finish(nil, job))
            // Expired: Meta drops a container that was not published within a day.
            case "FINISHED", "ERROR", "EXPIRED": return .notThere
            case nil: break
            default: return .unknown("Instagram is still publishing it. Check again in a few minutes")
            }
        }
        let link = try await lookFor(job).first
        return .unknown(link == nil ? "Instagram's answer was lost, and it does not list the video. Look in the Instagram app before you send it again"
            : "Instagram's answer was lost. It has a new video with this caption: open it to see whether it is this one", link: link)
    }

    func send(_ job: Job) async throws -> Outcome {
        if let id = try job.now().remote {
            switch try await job.patiently({ try await ask(id, job) }).state {
            case "PUBLISHED": return await finish(nil, job)
            case nil: try gone(job); try job.keep { $0.remote = nil }
            case "ERROR", "EXPIRED": try job.keep { ($0.remote, $0.published) = (nil, nil) }
            default: break
            }
        }
        if try job.now().remote == nil {
            let id = try await job.patiently { try await create(job) }
            try job.keep { $0.remote = id }
        }
        guard let id = try job.now().remote else { throw PostProblem(.refused, "Instagram gave no place for the video") }
        try await upload(id, job)
        try job.keep { ($0.progress, $0.message) = (1, "Instagram is preparing the video. It is not out yet") }
        // An earlier try can turn out to have worked after all.
        if try await ready(id, job) == "PUBLISHED" { return await finish(nil, job) }
        return try await publish(id, job)
    }

    /// Meta does not know the container any more. If it was ever asked to publish it, nobody can say whether it did.
    private func gone(_ job: Job) throws {
        guard try job.now().published != nil else { return }
        try job.keep { $0.committed = true }
        throw PostProblem(.refused, "Instagram was asked to post it and has forgotten the upload since")
    }

    /// What became of a container after Meta was asked to publish it. IN_PROGRESS is then
    /// on its way out, and FINISHED is a no only when it stays that way for a while.
    private func settled(_ id: String, _ job: Job) async throws -> Container {
        var still = 0, now = Container()
        for n in 1...8 {
            now = try await job.patiently { try await ask(id, job) }
            guard ["FINISHED", "IN_PROGRESS"].contains(now.state) else { return now }
            still = now.state == "FINISHED" ? still + 1 : 0
            if still == 5 { return now }
            try await job.rest(Double(n) * 5)
        }
        // Too short a while to say no.
        return now.state == "FINISHED" ? Container(state: "IN_PROGRESS") : now
    }

    /// Reads only: a video that is ready is not published from here.
    func status(_ job: Job) async throws -> Outcome {
        guard let id = try job.now().remote else { throw PostProblem(.refused, "Instagram has no such video") }
        return try await ask(id, job).state == "PUBLISHED" ? await finish(nil, job) : .processing(link: nil)
    }

    private func create(_ job: Job) async throws -> String {
        _ = try job.piece(0, 1)
        let r = try await job.web.post("\(Self.graph)/\(try job.remote())/media", form: ["media_type": "REELS", "upload_type": "resumable", "caption": job.post.caption(job.part), "share_to_feed": "true"], bearer: try await job.token())
        guard r.ok, let id = r.json["id"]?.stringValue, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { throw InstagramSignIn.problem(r) }
        return id
    }

    private func ask(_ id: String, _ job: Job) async throws -> Container {
        let r = try await job.web.get("\(Self.graph)/\(id)", ["fields": "status_code,status,video_status"], bearer: try await job.token())
        guard r.ok else {
            // 24: gone or expired. 100: no such object.
            if [24, 100].contains(r.json["error"]?["code"]?.intValue) { return Container(state: nil) }
            throw InstagramSignIn.problem(r)
        }
        let up = r.json["video_status"]?["uploading_phase"]
        return Container(state: r.json["status_code"]?.stringValue ?? "IN_PROGRESS", bytes: up?["status"]?.stringValue == "complete" ? job.bytes : Int64(up?["bytes_transferred"]?.doubleValue ?? 0), why: r.json["status"]?.stringValue ?? "")
    }

    /// Everything that is not there yet, in one request, as Meta describes it.
    private func upload(_ id: String, _ job: Job) async throws {
        var lost = 0, had: Int64 = 0
        while true {
            let there = try await job.patiently { try await ask(id, job) }
            guard there.state == "IN_PROGRESS" else { return }
            let start = there.bytes
            if start >= job.bytes { return }
            if start > had { (had, lost) = (start, 0) }
            job.progress(start)
            // Built here, not taken from an answer: the token goes along.
            var r = URLRequest(url: URL(string: "https://rupload.facebook.com/ig-api-upload/\(InstagramSignIn.version)/\(id)")!)
            r.httpMethod = "POST"
            r.timeoutInterval = 300
            r.setValue("OAuth \(try await job.token())", forHTTPHeaderField: "Authorization")
            r.setValue("\(start)", forHTTPHeaderField: "offset")
            r.setValue("\(job.bytes)", forHTTPHeaderField: "file_size")
            do {
                let reply = try await job.web.send(r, body: try job.piece(start, job.bytes - start)) { job.progress(start + $0) }
                if reply.ok, reply.json["success"]?.boolValue != false { return }
                throw Self.problem(reply)
            } catch let e as PostProblem where [.network, .busy].contains(e.kind) && lost < 5 {
                lost += 1
                try await job.rest(pow(2, Double(lost)))
            }
        }
    }

    /// The upload host has errors of its own shape.
    private static func problem(_ r: Reply) -> PostProblem {
        guard let d = r.json["debug_info"] else { return InstagramSignIn.problem(r) }
        let why = d["message"]?.stringValue ?? "status \(r.status)"
        if why.contains("unauthorized") { return PostProblem(.signIn, "Meta did not accept the sign-in for the upload. Connect again") }
        return PostProblem(d["retriable"]?.boolValue == true || r.status >= 500 ? .busy : .refused, "Instagram did not take the file: \(why)")
    }

    private func ready(_ id: String, _ job: Job) async throws -> String {
        for n in 1...16 {
            let now = try await job.patiently { try await ask(id, job) }
            switch now.state {
            case "FINISHED"?, "PUBLISHED"?: return now.state!
            case nil:
                try gone(job)
                throw TurnedDown(message: "Instagram dropped the upload. Try again to start it over")
            case "IN_PROGRESS": try await job.rest(min(60, Double(n) * 5))
            default:
                throw TurnedDown(message: "Instagram could not use the file" + (now.why.isEmpty ? "" : " (\(now.why))"))
            }
        }
        throw PostProblem(.busy, "Instagram is still preparing the video. It is not out. Try again in a few minutes, and it goes on from here")
    }

    private func publish(_ id: String, _ job: Job) async throws -> Outcome {
        let who = try job.remote(), token = try await job.token(), before = try job.now().published
        try job.keep { ($0.committed, $0.published) = (true, Date()) }
        do {
            for n in 1... {
                let r = try await job.web.post("\(Self.graph)/\(who)/media_publish", form: ["creation_id": id], bearer: token)
                if r.ok {
                    let bare = r.json["config_issue"]?.stringValue == "CAPTION_NOT_ATTACHED"
                    return await finish(r.json["id"]?.stringValue, job, note: bare ? "Instagram posted it without the caption. Add it in the Instagram app" : nil)
                }
                // "Not ready", which Meta can say for a moment after it was.
                guard r.json["error"]?["error_subcode"]?.intValue == 2_207_027, n < 4 else { throw InstagramSignIn.problem(r) }
                try await job.rest(Double(n) * 5)
            }
            fatalError("not reached")
        } catch let e as PostProblem {
            // A clear no, unless an earlier request can have put it out.
            if before == nil, ![.network, .busy].contains(e.kind) {
                try job.keep { ($0.committed, $0.published) = (false, nil) }
                throw e
            }
            let now = try? await settled(id, job)
            if now?.state == "PUBLISHED" { return await finish(nil, job) }
            guard now?.state == "FINISHED" else { throw e }
            try job.keep { $0.committed = false }
            throw PostProblem(e.kind, "Instagram did not post it: \(e.message). It has the video, so try again")
        }
    }

    /// It is out. Its address is nice to have, so nothing here fails.
    private func finish(_ media: String?, _ job: Job, note: String? = nil) async -> Outcome {
        var link: String?
        if let media, let token = try? await job.token() {
            link = try? await job.patiently { try await job.web.get("\(Self.graph)/\(media)", ["fields": "permalink"], bearer: token) }.json["permalink"]?.stringValue
        }
        // Two with the same caption: no link is better than the wrong one.
        if link == nil, let all = try? await lookFor(job), all.count == 1 { link = all[0] }
        return .posted(link: link, note: note)
    }

    /// Addresses of the account's latest videos with this caption since it was sent.
    private func lookFor(_ job: Job) async throws -> [String] {
        let r = try await job.web.get("\(Self.graph)/\(try job.remote())/media", ["fields": "permalink,caption,timestamp", "limit": "10"], bearer: try await job.token())
        guard r.ok else { throw InstagramSignIn.problem(r) }
        let since = (try job.now().sent ?? .distantPast).addingTimeInterval(-60), caption = job.post.caption(job.part).trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.json["data"]?.arrayValue ?? []).filter {
            let at = $0["timestamp"]?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0.replacingOccurrences(of: "+0000", with: "Z")) } ?? .distantPast
            return at >= since && ($0["caption"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == caption
        }.compactMap { $0["permalink"]?.stringValue }.filter { [others = job.others()] in !others.contains($0) }
    }
}
