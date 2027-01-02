import Foundation

/// A file as it was shown to somebody: its place, and what tells it from another one put there since.
public struct ShownFile: Equatable, Sendable {
    public var path: String, mark: String
    public init(path: String, mark: String) { (self.path, self.mark) = (path, mark) }

    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { url.lastPathComponent }
    /// Whether that file is still there. Asked right before anything is done with it.
    public var isItself: Bool { (try? Editor.mark(url)).map { Editor.fits($0, mark) } ?? false }
    /// The same without holding up whoever asks; nil when its disk doesn't answer.
    public func isThere() async -> Bool? { await PatientReads.shared.ask(file: path) { isItself } }
}
