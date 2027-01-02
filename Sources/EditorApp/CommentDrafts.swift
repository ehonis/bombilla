import AppKit
import EditorCore
import EditorKit

/// A field whose text is added with Return, and only with Return. Leaving it, by a click
/// or because an agent went elsewhere, keeps what was typed for later.
final class AddField: ParamField {
    /// What Return adds ("comment").
    var adds = ""
    var onDrop: (() -> Void)?

    override var takesReturn: Bool { true }

    /// Escape: what was typed is not wanted.
    override func giveUp() {
        onDrop?()
        super.giveUp()
        stringValue = ""
    }

    func add() { sendAction(action, to: target) }

    override var stringValue: String { didSet { restyle() } }

    /// An edge in the person's color: something of theirs waits here.
    override func restyle() {
        super.restyle()
        guard !isEditingText, !stringValue.isEmpty else { return }
        layer?.borderWidth = 1
        layer?.borderColor = Theme.you.withAlphaComponent(0.55).cgColor
    }
}

/// What was typed about a film and not added yet, as long as the window is there.
struct CommentDrafts {
    /// What it belongs to. `film` is the project and where it lies: a copy made in Finder has the same id.
    struct Place: Hashable {
        var film: String
        /// The card, or the comment that is answered; nil for the film itself.
        var about: EntityID?
        var answers = false
    }

    private var texts: [Place: String] = [:]

    subscript(_ p: Place) -> String {
        get { texts[p] ?? "" }
        set { texts[p] = newValue.trimmingCharacters(in: .whitespaces).isEmpty ? nil : newValue }
    }

    /// Forgets what was about a card or a comment that is gone.
    mutating func follow(_ p: Project, _ film: String) {
        texts = texts.filter { place, _ in place.film != film || place.about.map(p.containsID) ?? true }
    }
}

extension PlanPanel {
    /// The film that is shown.
    func filmNow(_ p: Project?) -> String { p.map { "\($0.id) \(owner?.openSession?.url.path ?? "")" } ?? "" }

    /// A field for a comment or an answer. `send` says what adds the text.
    func draftField(_ key: String, adds: String, about: EntityID?, answers: Bool = false, _ send: @escaping (String) -> (tool: String, args: [String: JSONValue])?) -> AddField {
        let place = CommentDrafts.Place(film: filmNow(project), about: about, answers: answers), f = AddField(string: drafts[place])
        f.cell?.sendsActionOnEndEditing = false
        f.adds = adds
        f.toolTip = "Return adds it"
        f.onType = { [weak self] in self?.drafts[place] = $0 }
        f.onDrop = { [weak self] in self?.drafts[place] = "" }
        register(f, key) { [weak self] field in
            let text = field.stringValue
            guard let self, !text.trimmingCharacters(in: .whitespaces).isEmpty, let (tool, args) = send(text) else { return }
            drafts[place] = ""
            field.stringValue = ""
            let edit = InspectorEdits.commit(tool, args, in: owner)
            Task { [weak self] in
                // Refused: the words are still the person's.
                guard await !edit.value, let self, drafts[place].isEmpty else { return }
                drafts[place] = text
                refresh()
            }
        }
        return f
    }
}
