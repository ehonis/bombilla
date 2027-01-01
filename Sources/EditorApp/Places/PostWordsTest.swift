import AppKit
import EditorKit
import Posting

#if DEBUG
extension MainWindowController {
    func typeInPostTitle(_ model: PostModel) async -> Bool {
        guard let title = model.draft?.title, let window else { return false }
        _ = await front(window)
        let ready = await until {
            self.sharePlace.posts.allSubviews.contains {
                if let f = $0 as? NSTextField { return f.isEditable && f.stringValue == title && window.makeFirstResponder(f) }
                if let v = $0 as? NSTextView { return v.isEditable && v.string == title && window.makeFirstResponder(v) }
                return false
            }
        }
        guard ready else { return false }
        (window.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
        press(7, "x", [])
        return await until { model.draft?.title == title + "x" }
    }

    func testPostWords(_ model: PostModel, _ other: String, _ check: (String, Bool, String) -> Void) async throws {
        guard let one = model.draft else { return check("a reviewed draft for the status", false, "") }
        let reviewed = "Reviewed. An agent may post this when you ask."
        var steady = await until { model.forAgents == reviewed }
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(150))
            if model.forAgents != reviewed { steady = false }
        }
        check("the reviewed draft keeps its message between file checks", steady, model.forAgents ?? "")

        // Keep the next status check waiting on the same readers as a card scan.
        let busy = (0..<3).map { _ in Task { try await MediaReads.files.run { try await Task.sleep(for: .seconds(6)) } } }
        defer { busy.forEach { $0.cancel() } }
        try await Task.sleep(for: .milliseconds(750))
        model.open(other)
        check("a different draft loses Reviewed immediately while files wait", model.inView == other && model.forAgents == nil, model.forAgents ?? "")
        model.open(one.id)
        let back = model.forAgents == reviewed
        let typed = await typeInPostTitle(model)
        check("typing in a reviewed draft clears its message while files wait", back && typed && model.forAgents == nil, model.forAgents ?? "")
        window?.makeFirstResponder(nil)
        model.draft = one
        model.flush()
    }
}
#endif
