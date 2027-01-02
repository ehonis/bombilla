import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The one way a control's value reaches the project. Edits run one after the
/// other, each against the project as it is by then, and one that would change
/// nothing is not written: a drag that ends where it began, a reset of a value
/// that is already at its default and Return in an untouched field are no
/// undo steps. Either way the live preview ends.
@MainActor
enum InspectorEdits {
    private static var last: Task<Bool, Never>?

    /// Once every value set until now is in the film, or refused.
    static func settled() async { _ = await last?.value }

    /// Runs `tool`. `refused` runs when it fails, to show the stored value again.
    @discardableResult
    static func commit(_ tool: String, _ args: [String: JSONValue], in owner: MainWindowController?,
                       refused: @escaping @MainActor () -> Void = {}) -> Task<Bool, Never> {
        commit(in: owner, refused: refused) { _ in (tool, args) }
    }

    /// The same for an edit that depends on what the ones before it left:
    /// `make` gets the project as it is by then, and nil from it does nothing.
    @discardableResult
    static func commit(in owner: MainWindowController?, refused: @escaping @MainActor () -> Void = {},
                       _ make: @escaping @MainActor (Project) -> (tool: String, args: [String: JSONValue])?) -> Task<Bool, Never> {
        let before = last, seen = owner?.previewCount, session = owner?.openSession
        let edit = Task { @MainActor [weak owner] () -> Bool in
            _ = await before?.value
            guard let owner else { return false }
            // Unless the next drag has begun by now: its own end comes.
            // And in another film the picture is that one's, whatever this edit came to.
            defer { if owner.openSession === session, owner.previewCount == seen { owner.endPreview() } }
            // Another film may be open by now. The tool refuses it then and says so: what was set is not lost without a word.
            guard let session else { return false }
            let now = await session.project
            guard let (tool, args) = make(now), result(of: tool, args, on: now) != now else { return true }
            // A control is the person's, also when an agent's ui.place took the keyboard from it.
            var context = EditContext.current
            (context.author, context.seen) = (.person, nil)
            let done = await EditContext.$current.withValue(context) { await owner.callTool(tool, in: session, .object(args)) } != nil
            if !done, owner.openSession === session {
                if owner.previewCount == seen { cancelPreview(in: owner) }
                refused()
            }
            return done
        }
        last = edit
        return edit
    }

    /// Shows the frame as `tool` would leave it, without changing the project.
    static func preview(_ tool: String, _ args: [String: JSONValue], in owner: MainWindowController?) {
        guard let owner, let p = owner.project, let next = result(of: tool, args, on: p) else { return }
        owner.preview(next)
    }

    /// A drag that was dropped: the picture as the project has it, now.
    static func cancelPreview(in owner: MainWindowController?) {
        guard let owner else { return }
        if let p = owner.project { owner.preview(p) }
        owner.endPreview()
    }

    /// The project as `tool` would leave it, or nil when it would be refused or
    /// is neither a command nor `effect.set`, the one tool around a command
    /// that a control sets its value with.
    static func result(of tool: String, _ args: [String: JSONValue], on p: Project) -> Project? {
        var next = p
        do {
            let steps: [(String, JSONValue)] = tool == "batch.apply"
                ? (args["commands"]?.arrayValue ?? []).compactMap { c in c["name"]?.stringValue.map { ($0, c["args"] ?? .object([:])) } }
                : [(tool, .object(args))]
            for (name, a) in steps {
                var command: any EditorCommand = name == "effect.set" ? try EffectTools.setting(Args(a.objectValue ?? [:]), in: next)
                    : try CommandRegistry.decode(name: name, arguments: JSONEncoder().encode(a))
                try command.prepare(in: next)
                try command.apply(to: &next)
            }
        } catch { return nil }
        return next
    }
}
