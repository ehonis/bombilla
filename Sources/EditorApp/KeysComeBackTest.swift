import AppKit
import EditorCore
import EditorKit

/// The keyboard after another app or another window was in front.
extension MainWindowController {
    func testKeysComeBack(_ check: (String, Bool, String) -> Void) async throws {
        guard let window, await front(window) else { return check("the editor comes to the front for its keys", false, "active \(NSApp.isActive)") }
        let old = (here, place.tab)
        func who() -> String { window.firstResponder.map { $0 === window ? "the window" : String(describing: type(of: $0)) } ?? "nothing" }
        /// Another app comes to the front, over this one or with this one hidden, then this one again.
        func away(hidden: Bool = true) async -> Bool {
            if hidden { NSApp.hide(nil) }
            else { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate() }
            let gone = await until { !NSApp.isActive && !window.isKeyWindow }
            if hidden { NSApp.unhide(nil) }
            let back = await front(window)
            return gone && back
        }

        // Plan shows its board once it has a card.
        let card = EntityID("keys_card")
        await perform([AddCard(what: "Keys", id: card)], in: openSession)
        let wanted: [(PlaceName, NSView?)] = [
            (.edit, timeline), (.footage, footagePlace.card.browser.grid), (.plan, planPlace.board), (.color, nil), (.share, nil),
        ]
        for (name, view) in wanted {
            var said: [String] = []
            for hidden in [true, false] {
                go(to: name)
                window.makeFirstResponder(nil)
                let left = await away(hidden: hidden)
                if !left || window.firstResponder !== (view ?? window) { said.append("hidden \(hidden), was away \(left), \(who())") }
            }
            check("back from another app with nothing focused, \(name.title) has the keys and the rail does not", said.isEmpty, said.joined(separator: "; "))
        }

        _ = try await call("plan.remove", ["ids": .array([.string(card.raw)])])

        // What had it keeps it, a field with half a word in it too.
        go(to: .edit, tab: "Words")
        wordsPanel.search.selectText(nil)
        wordsPanel.search.currentEditor()?.insertText("half a")
        let left = await away()
        check("back from another app the field being typed in goes on", left && wordsPanel.search.currentEditor()?.string == "half a", who())
        wordsPanel.search.abortEditing()
        wordsPanel.search.stringValue = ""

        // Tab can still go to the rail, and then it stays there.
        window.makeFirstResponder(rail)
        let again = await away()
        check("the rail keeps the keys that Tab gave it", again && window.firstResponder === rail, who())

        // The keys as a person presses them.
        go(to: .edit)
        window.makeFirstResponder(nil)
        _ = try await call("player.seek", ["time": .number(1)])
        _ = await until { self.runtime.player.currentTime.seconds == 1 }
        let frame = project?.settings.frameRate.frameDuration.seconds ?? 1.0 / 30
        _ = await away()
        await Hands.press("right")
        let stepped = await until { abs(self.runtime.player.currentTime.seconds - 1 - frame) < frame / 2 }
        check("back from another app → steps a frame and stays in Edit", stepped && here == .edit, "\(runtime.player.currentTime.seconds) in \(here.title)")
        go(to: .footage)
        window.makeFirstResponder(nil)
        _ = await away()
        await Hands.press("right")
        check("back from another app → picks a file and stays in Footage", here == .footage && !footagePlace.card.browser.grid.picked.isEmpty, here.title)
        go(to: old.0, tab: old.1.isEmpty ? nil : old.1)
    }
}
