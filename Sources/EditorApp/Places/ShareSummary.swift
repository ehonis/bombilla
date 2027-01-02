import Posting

extension PostModel {
    var showsList: Bool {
        switch page {
        case .post: draft != nil || posts.contains { $0.isDraft && !$0.isQueued }
        case .sent: posts.contains { !$0.isDraft }
        case .queue: false
        }
    }
}

extension SharePlace {
    /// Count a post just once, by the same destination that sets its icon.
    static func summary(_ posts: [Post]) -> String {
        var drafts = 0, queued = 0, attention = 0, sending = 0, waiting = 0, sent = 0
        for post in posts {
            switch post.worst {
            case .failed, .unsure, .stopped: attention += 1
            case .sending, .processing: sending += 1
            case .waiting: waiting += 1
            case .posted: sent += 1
            case .draft, nil:
                if post.isQueued { queued += 1 } else { drafts += 1 }
            }
        }
        var parts: [String] = []
        if attention > 0 { parts.append("\(attention) need\(attention == 1 ? "s" : "") attention") }
        if sending > 0 { parts.append("\(sending) sending") }
        if waiting > 0 { parts.append("\(waiting) waiting") }
        if drafts > 0 { parts.append("\(drafts) draft\(drafts == 1 ? "" : "s")") }
        if queued > 0 { parts.append("\(queued) in the queue") }
        if sent > 0 { parts.append("\(sent) sent") }
        // With nothing at all the page says so itself.
        return parts.joined(separator: " · ")
    }
}
