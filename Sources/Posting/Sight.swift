import CoreGraphics
import Foundation

/// Whether the person can have a post in front of them now. It is decided here
/// and nowhere else, from what the window tells, and the answer is no until
/// everything says yes: a value that nobody filled in is in the way.
public struct Sight: Equatable, Sendable {
    /// The app is the one that is used.
    public var isActive = false
    /// The window with the words is on the screen: open, not minimized, in the space that is shown.
    public var isOut = false
    /// It has the keyboard.
    public var isKey = false
    /// Share is on Post, Queue or Sent.
    public var showsPosts = false
    /// What is asked over the window and holds it.
    public enum Question: Sendable, CaseIterable { case none, aboutThisPost, other }
    public var question = Question.other
    /// Everything the words are in, on the screen.
    public var words = CGRect.null
    /// The parts of the screens a window can be seen in.
    public var screens: [CGRect] = []
    /// Everything of the app that is in front of the words' own window or view:
    /// popovers, alerts, messages, menus and other windows. A new kind of thing
    /// over the window needs no line here to count.
    public var over: [CGRect] = [.infinite]

    public init() {}

    /// Why the person cannot be reading it.
    public enum Hindrance: String, Sendable { case notActive, notOut, notKey, elsewhere, question, offScreen, covered }

    public var hindrance: Hindrance? {
        if !isActive { return .notActive }
        if !isOut { return .notOut }
        if !isKey { return .notKey }
        if !showsPosts { return .elsewhere }
        if question == .other { return .question }
        // Edges that only touch do not cover, and half a point is a rounding.
        let own = words.insetBy(dx: 1, dy: 1)
        if words.isNull || own.isEmpty || !screens.contains(where: { $0.contains(own) }) { return .offScreen }
        if over.contains(where: { $0.intersects(own) }) { return .covered }
        return nil
    }

    public var isClear: Bool { hindrance == nil }
}
