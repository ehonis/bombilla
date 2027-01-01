import EditorCore
import Foundation
import Testing
@testable import Posting

/// When a post on the screen counts as before the person's eyes, row by row.
@Suite struct SightTests {
    /// Nothing in the way: a window on a screen, with the posts in it.
    private func clear(_ change: (inout Sight) -> Void = { _ in }) -> Sight {
        var s = Sight()
        (s.isActive, s.isOut, s.isKey, s.showsPosts, s.question) = (true, true, true, true, .none)
        s.words = CGRect(x: 100, y: 60, width: 1000, height: 600)
        s.screens = [CGRect(x: 0, y: 40, width: 1440, height: 835)]
        s.over = []
        change(&s)
        return s
    }

    @Test func nothingToldIsNo() {
        #expect(!Sight().isClear)
        #expect(clear().isClear)
    }

    /// Each thing that has to hold, one at a time: one that is missing is enough for no.
    @Test func everythingHasToHold() {
        #expect(clear { $0.isActive = false }.hindrance == .notActive)
        #expect(clear { $0.isOut = false }.hindrance == .notOut)
        // Settings, or any other window, has the keyboard.
        #expect(clear { $0.isKey = false }.hindrance == .notKey)
        // Share is on Export or Accounts, or another place is shown.
        #expect(clear { $0.showsPosts = false }.hindrance == .elsewhere)
        #expect(clear { $0.words = .null }.hindrance == .offScreen)
        #expect(clear { $0.words.size.height = 0 }.hindrance == .offScreen)
        #expect(clear { $0.screens = [] }.hindrance == .offScreen)
    }

    /// An export warning, a question about something else: the person answers that, not the post.
    @Test func onlyThePostsOwnQuestionCounts() {
        #expect(clear { $0.question = .other }.hindrance == .question)
        #expect(clear { $0.question = .aboutThisPost }.isClear)
        #expect(clear { $0.question = .aboutThisPost; $0.isKey = false }.hindrance == .notKey)
        #expect(clear { $0.question = .aboutThisPost; $0.over = [CGRect(x: 500, y: 300, width: 300, height: 100)] }.hindrance == .covered)
    }

    @Test func allOfTheWordsAreOnOneScreen() {
        #expect(clear { $0.words.size.width = 5200 }.hindrance == .offScreen)
        #expect(clear { $0.words.size.height = 3000 }.hindrance == .offScreen)
        #expect(clear { $0.words.origin.y = -200 }.hindrance == .offScreen)
        #expect(clear { $0.words.origin.x = 3000 }.hindrance == .offScreen)
        // Half on each of two is on none.
        let two = [CGRect(x: 0, y: 0, width: 800, height: 900), CGRect(x: 800, y: 0, width: 800, height: 900)]
        #expect(clear { $0.screens = two }.hindrance == .offScreen)
        #expect(clear { $0.screens = two; $0.words = CGRect(x: 820, y: 10, width: 700, height: 600) }.isClear)
    }

    /// A popover, a message, a menu, a window of any kind.
    @Test func nothingLiesOverTheWords() {
        #expect(clear { $0.over = [CGRect(x: 60, y: 80, width: 380, height: 520)] }.hindrance == .covered)
        #expect(clear { $0.over = [.infinite] }.hindrance == .covered)
        #expect(clear { $0.over = [CGRect(x: 1090, y: 650, width: 200, height: 40)] }.hindrance == .covered)
        // Beside them, or only touching, is not over them.
        #expect(clear { $0.over = [CGRect(x: 100, y: 660, width: 1000, height: 52), CGRect(x: 1100, y: 60, width: 200, height: 600)] }.isClear)
    }
}
