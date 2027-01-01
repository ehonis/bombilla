import EditorCore
import Foundation

/// Plain-English descriptions of applied commands, shared by the Edit menu
/// ("Undo split clip", "Undo Claude: grade footage"), timeline bar tooltips,
/// and the History window.
public enum HistoryWords {
    /// Lowercase phrase for a list of command names, collapsing repeats:
    /// `"split clip"`, `"add clip (3)"`, `"trim clip, adjust sound"`.
    public static func phrase(_ commands: [String]) -> String {
        var said: [(text: String, count: Int)] = []
        for c in commands {
            // An old journal may name a command that no longer exists.
            let text = CommandRegistry.type(named: c)?.spec.short ?? c
            if let i = said.firstIndex(where: { $0.text == text }) {
                said[i].count += 1
            } else {
                said.append((text, 1))
            }
        }
        return said.map { $0.count > 1 ? "\($0.text) (\($0.count))" : $0.text }.joined(separator: ", ")
    }

    /// Sentence-case text for a History row.
    public static func rowText(commands: [String], title: String?) -> String {
        let body = sentenceCase(phrase(commands))
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return body }
        return body.isEmpty ? title : "\(title): \(body)"
    }

    /// Menu item and tooltip title for an undo or redo step:
    /// `"Undo split clip"` or `"Undo Claude: grade footage"`.
    public static func actionTitle(
        verb: String,
        step: EditorSession.StepSummary?
    ) -> String {
        guard let step else { return verb }
        let title = step.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let what: String
        if let title, !title.isEmpty {
            what = title
        } else {
            let p = phrase(step.commands)
            what = p.isEmpty ? "edit" : p
        }
        if step.by == .agent {
            let who = step.agent?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (who?.isEmpty == false) ? who! : "Agent"
            return "\(verb) \(name): \(what)"
        }
        return "\(verb) \(what)"
    }

    private static func sentenceCase(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }
}
