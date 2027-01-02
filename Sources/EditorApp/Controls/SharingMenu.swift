import AppKit

/// "Changes affect 3 clips": says who else a grade is on, and is the way out
/// of it. Not there while the clip has its grade to itself.
@MainActor
final class SharingMenu: SoftPopUp {
    var onSeparate: (() -> Void)?
    var onReveal: (() -> Void)?
    /// Fewer words, where the header has no room for all of them.
    var isShort = false { didSet { if isShort != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    private var count = 0

    init() {
        super.init(frame: .zero, pullsDown: true)
        isBare = true
        isHidden = true
        menu?.autoenablesItems = false
        contentTintColor = Theme.quiet
    }

    required init?(coder: NSCoder) { fatalError() }
    override init(frame: NSRect, pullsDown: Bool) { super.init(frame: frame, pullsDown: pullsDown) }

    override var words: String { isShort ? "Affects \(count) clips" : super.words }

    /// `users` clips have the look, `here` of them are selected; `locked` is the
    /// track that keeps one of those from getting its own.
    func show(_ users: Int, here: Int, locked: String? = nil) {
        count = users
        isHidden = users < 2
        guard users > 1 else { return }
        removeAllItems()
        addItem(withTitle: "Changes affect \(users) clips")
        let separate = NSMenuItem(title: here > 1 ? "Change Only These \(here) Clips" : "Change Only This Clip", action: #selector(chooseSeparate), keyEquivalent: "")
        separate.toolTip = locked.map { "\($0) is locked. Unlock it first" } ?? "Gives \(here > 1 ? "them" : "it") a copy of the look. The others keep theirs"
        separate.isEnabled = here > 0 && here < users && locked == nil
        let reveal = NSMenuItem(title: "Show in Source", action: #selector(chooseReveal), keyEquivalent: "")
        for i in [separate, reveal] {
            i.target = self
            menu?.addItem(i)
        }
        toolTip = "\(users) clips share this look. Every change here shows in all of them"
        setAccessibilityLabel("Changes affect \(users) clips")
        invalidateIntrinsicContentSize()
    }

    @objc private func chooseSeparate() { onSeparate?() }
    @objc private func chooseReveal() { onReveal?() }
}
