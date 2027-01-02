import Posting

extension MainWindowController {
    func testPostCounts(_ check: (String, Bool, String) -> Void) {
        let states: [(Part.State, String)] = [
            (.failed, "1 needs attention"), (.unsure, "1 needs attention"), (.stopped, "1 needs attention"),
            (.sending, "1 sending"), (.processing, "1 sending"), (.waiting, "1 waiting"), (.posted, "1 sent"),
        ]
        var done = Part(platform: .youtube, file: "")
        done.state = .posted
        for (state, expected) in states {
            var part = Part(platform: .tiktok, file: "")
            part.state = state
            let words = SharePlace.summary([Post(parts: [done, part])])
            check("Share counts a post with a \(state.rawValue) destination as “\(expected)”", words == expected, words)
        }
    }
}
