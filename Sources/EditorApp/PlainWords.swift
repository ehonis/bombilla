import EditorCore
import Foundation

/// What went wrong, as a person reads it. Agents get the message as it is.
enum PlainWords {
    /// The message with a capital and without the full stop.
    static func sentence(_ error: Error) -> String {
        let said = (error as? EditorError)?.message ?? error.localizedDescription
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = text.hasSuffix(".") && !text.hasSuffix("..") ? String(text.dropLast()) : text
        return plain.prefix(1).uppercased() + plain.dropFirst()
    }
}
