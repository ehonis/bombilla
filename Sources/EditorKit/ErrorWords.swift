import EditorCore
import Foundation

extension EditorError {
    /// An error for the person: without the place in a batch and the tool's
    /// name that an agent needs ("command 1 (look.assign): Main is locked").
    public static func words(of error: any Error) -> String {
        var s = (error as? EditorError)?.message ?? (type(of: error) is NSError.Type ? error.localizedDescription : "\(error)")
        if s.hasPrefix("command "), let end = s.range(of: "): ") { s = String(s[end.upperBound...]) }
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
