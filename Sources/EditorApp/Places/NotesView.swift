import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The notes agents keep in the project (spec, progress, decisions, notes on
/// clips), beside the plan: a list, and the one picked as formatted Markdown.
/// A note about clips or a time range can select those clips or move the
/// playhead there. Search runs notes.find.
@MainActor
final class NotesView: Pane, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    weak var owner: MainWindowController?
    private let table = NSTableView()
    /// What has the keyboard after a search.
    var list: NSView { table }
    let text = NSTextView()
    let search = NSSearchField()
    private let info = NSTextField(labelWithString: "")
    private let goButton = SoftButton(title: "Go to its time", target: nil, action: nil)
    private let clipsButton = SoftButton(title: "Select its clips", target: nil, action: nil)
    private let empty = NSTextField(wrappingLabelWithString: "")
    /// Everything but the sentence there is without notes.
    private let filled = NSStackView()
    private var tableHeight: NSLayoutConstraint!
    private(set) var notes: [JSONValue] = []
    private var shown: JSONValue?
    /// The note that was picked; a search that shows what it found keeps it.
    private var picked: String?
    /// Counts what was asked for, so an answer that comes late shows nothing.
    private var asked = 0
    /// The film whose notes are listed.
    private weak var film: EditorSession?
    /// Keeps back what is asked while it is set, for the self-test.
    var held: Task<Void, Never>?
    /// Runs before a note or the list is read, for the self-test.
    var beforeRead: (() async -> Void)?
    /// The rows are being filled in, so a row that gets chosen was not picked by anyone.
    private var reading = false

    init() {
        super.init()
        table.addTableColumn(NSTableColumn(identifier: .init("note")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 40
        table.setAccessibilityLabel("Agent notes")
        let list = NSScrollView()
        list.documentView = table
        list.drawsBackground = false
        list.hasVerticalScroller = true
        search.placeholderString = "Search every note"
        search.delegate = self
        search.target = self
        search.action = #selector(find)
        search.sendsSearchStringImmediately = false

        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 0, height: 4)
        text.textContainer?.lineFragmentPadding = 0
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.baseWritingDirection = .natural
        let page = NSScrollView()
        page.documentView = text
        page.hasVerticalScroller = true
        page.drawsBackground = false
        info.textColor = Theme.quiet
        info.font = Theme.small
        info.lineBreakMode = .byTruncatingTail
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        goButton.target = self
        goButton.action = #selector(goToTime)
        clipsButton.target = self
        clipsButton.action = #selector(selectClips)
        (empty.font, empty.textColor) = (Theme.body, Theme.quiet)
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Theme.line
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let go = NSStackView(views: [clipsButton, goButton])
        filled.setViews([search, list, line, info, go, page], in: .top)
        filled.orientation = .vertical
        filled.alignment = .leading
        filled.spacing = 10
        for v in [search, list, line, info, page] as [NSView] { v.widthAnchor.constraint(equalTo: filled.widthAnchor).isActive = true }
        tableHeight = list.heightAnchor.constraint(equalToConstant: 42)
        tableHeight.isActive = true
        for v in [empty, filled] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16).isActive = true
            v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16).isActive = true
        }
        NSLayoutConstraint.activate([
            empty.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            filled.topAnchor.constraint(equalTo: topAnchor, constant: 16), filled.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        show(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func reload() { Task { await reloadNow() } }

    /// When what is in the notes' folder last changed; asked every second while they show.
    private var stamp: [String: Date] = [:]
    /// An agent writes notes without changing the project, so nothing else tells.
    func followNotes() async {
        // A search shows what it found until it is cleared.
        guard let folder = owner?.window?.representedURL?.appendingPathComponent("notes"), search.stringValue.isEmpty || film !== owner?.openSession else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let now = Dictionary(files.map { ($0.path, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }, uniquingKeysWith: { a, _ in a })
        guard now != stamp else { return }
        stamp = now
        await reloadNow()
    }

    /// Another film was opened.
    func followFilm() { if film !== owner?.openSession { reload() } }

    func reloadNow() async {
        guard let owner else { return }
        let now = owner.openSession
        if now !== film {
            // Nothing of the film before is left, nor comes when its answer is late.
            (film, picked, search.stringValue) = (now, nil, "")
            asked += 1
            show(nil)
            text.string = ""
        }
        let listed = owner.project == nil ? [] : await ask("notes.list", [:])?["notes"]?.arrayValue ?? []
        guard owner.openSession === now else { return await reloadNow() }
        notes = listed
        let names = notes.compactMap { $0["name"]?.stringValue }, kept = picked.map(names.contains) == true
        if !kept { picked = names.first }
        if notes.isEmpty, let r = window?.firstResponder as? NSView, r.isDescendant(of: filled) { owner.giveKeysToPlace() }
        reading = true
        defer { reading = false }
        table.reloadData()
        filled.isHidden = notes.isEmpty
        empty.isHidden = !notes.isEmpty
        empty.stringValue = owner.project == nil ? "Open a project to see its notes." : "No notes yet. What your agent writes down about the plan, its progress and its decisions shows here."
        // All of a short list, and the start of a long one.
        tableHeight.constant = min(210, CGFloat(notes.count) * 42)
        guard let name = picked, let i = names.firstIndex(of: name) else {
            // While a search shows what it found, nobody looks for the next notes.
            search.stringValue = ""
            asked += 1
            show(nil)
            text.string = ""
            return
        }
        table.selectRowIndexes([i], byExtendingSelection: false)
        // The row may be the one that was chosen for another note.
        if !kept, search.stringValue.isEmpty { Task { if picked == name { await open(name) } } }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { notes.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let n = notes[row], summary = n["summary"]?.stringValue ?? ""
        let a = NSTextField(labelWithString: n["title"]?.stringValue ?? n["name"]?.stringValue ?? ""), b = NSTextField(labelWithString: summary)
        (a.font, a.textColor, a.lineBreakMode) = (Theme.font(12, .medium), Theme.text, .byTruncatingTail)
        (b.font, b.textColor, b.lineBreakMode, b.toolTip) = (Theme.small, Theme.quiet, .byTruncatingTail, summary)
        for l in [a, b] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let box = NSStackView(views: [a, b])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 1
        box.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        return box
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { QuietRow() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let i = table.selectedRow
        guard !reading, i >= 0, i < notes.count, let name = notes[i]["name"]?.stringValue else { return }
        Task { await open(name) }
    }

    /// Shows a note as formatted Markdown with its clips, range and revision.
    func open(_ name: String) async {
        if film !== owner?.openSession {
            await reloadNow()
            // It was picked in the film before.
            guard notes.contains(where: { $0["name"]?.stringValue == name }) else { return }
        }
        picked = name
        asked += 1
        guard let r = await answer(asked, "notes.read", ["name": .string(name)]) else { return }
        show(r)
        text.textStorage?.setAttributedString(Self.render(r["content"]?.stringValue ?? ""))
        text.scrollToBeginningOfDocument(nil)
    }

    /// Reads from the film that is listed. Nobody asked for what is read as films change,
    /// so nothing is said about a film that is gone by then.
    private func ask(_ tool: String, _ args: [String: JSONValue]) async -> JSONValue? {
        guard let owner, let film, let reads = owner.runtime.tool(tool) else { return nil }
        await beforeRead?()
        do { return try await owner.holding(film) { try await reads.call(owner.runtime.editor, arguments: .object(args)) } } catch {
            if await owner.runtime.editor.session === film, owner.openSession === film { owner.sayFailure(tool, error, .object(args)) }
            return nil
        }
    }

    /// Nil when something else was asked for by the time it comes, or another film is open.
    private func answer(_ this: Int, _ tool: String, _ args: [String: JSONValue]) async -> JSONValue? {
        let wait = held
        guard let owner, this == asked, film === owner.openSession, let r = await ask(tool, args) else { return nil }
        await wait?.value
        return this == asked && film === owner.openSession ? r : nil
    }

    private func show(_ n: JSONValue?) {
        shown = n
        var parts: [String] = []
        if let n {
            if let u = n["updated"]?.stringValue.flatMap({ ISO8601DateFormatter().date(from: $0) }) { parts.append("Written " + u.formatted(date: .abbreviated, time: .shortened)) }
            if let c = n["clips"]?.arrayValue, !c.isEmpty { parts.append("\(c.count) clip\(c.count == 1 ? "" : "s")") }
            if let gone = n["clipsNoLongerInProject"]?.arrayValue, !gone.isEmpty { parts.append("\(gone.count) no longer in the project") }
        }
        info.stringValue = parts.joined(separator: " · ")
        goButton.isHidden = n?["from"]?.doubleValue == nil
        clipsButton.isHidden = (n?["clips"]?.arrayValue ?? []).isEmpty
    }

    /// Markdown to styled text: headings, lists, bold, italic, code and links.
    static func render(_ md: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.text]
        var inCode = false
        for raw in md.components(separatedBy: "\n") {
            var line = raw
            var attrs = body
            let para = NSMutableParagraphStyle()
            para.paragraphSpacing = 4
            para.baseWritingDirection = .natural
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode {
                attrs[.font] = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                attrs[.foregroundColor] = Theme.quiet
            } else if let m = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#"), line[m] == " " {
                let level = line.distance(from: line.startIndex, to: m)
                line = String(line[line.index(after: m)...])
                attrs[.font] = NSFont.systemFont(ofSize: [20, 17, 15, 14][min(level, 4) - 1], weight: .semibold)
                para.paragraphSpacingBefore = 10
            } else if let r = line.range(of: #"^\s*([-*]|\d+\.)\s+"#, options: .regularExpression) {
                let marker = line[r].trimmingCharacters(in: .whitespaces)
                line = (marker.first?.isNumber == true ? marker + " " : "•  ") + line[r.upperBound...]
                para.headIndent = 18
                para.firstLineHeadIndent = 4
            }
            attrs[.paragraphStyle] = para
            let piece: NSAttributedString
            if !inCode, let a = try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                let m = NSMutableAttributedString(a)
                m.addAttributes(attrs.filter { $0.key != .font }, range: NSRange(location: 0, length: m.length))
                // Keep bold and italic from the Markdown, at this line's size.
                let base = attrs[.font] as? NSFont ?? .systemFont(ofSize: 13)
                m.enumerateAttribute(.inlinePresentationIntent, in: NSRange(location: 0, length: m.length)) { v, range, _ in
                    let intent = InlinePresentationIntent(rawValue: (v as? UInt) ?? 0)
                    var f = base
                    if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
                    if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                    if intent.contains(.code) { f = .monospacedSystemFont(ofSize: base.pointSize - 1, weight: .regular) }
                    m.addAttribute(.font, value: f, range: range)
                }
                piece = m
            } else {
                piece = NSAttributedString(string: line, attributes: attrs)
            }
            out.append(piece)
            out.append(NSAttributedString(string: "\n", attributes: attrs))
        }
        return out
    }

    @objc private func find() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return endSearch() }
        // Counted now, not when its turn comes: the search may be over by then.
        asked += 1
        let this = asked
        Task {
            guard let r = await answer(this, "notes.find", ["query": .string(q)]) else { return }
            let hits = r["matches"]?.arrayValue ?? []
            show(nil)
            var lines: [String] = []
            for h in hits {
                let note = h["note"]?.stringValue ?? ""
                let heading = h["heading"]?.stringValue ?? ""
                let line = h["line"]?.stringValue ?? ""
                lines.append("- **\(note)**" + (heading.isEmpty ? "" : " › \(heading)") + ": " + line)
            }
            let md = hits.isEmpty ? "Nothing found for **\(q)**." : "## \(hits.count) found for \(q)\n" + lines.joined(separator: "\n")
            text.textStorage?.setAttributedString(Self.render(md))
        }
    }

    /// Back to the note that was picked. Its row is still chosen, so choosing it
    /// again says nothing: the note is opened here.
    func endSearch() {
        asked += 1
        let this = asked
        Task {
            await reloadNow()
            if this == asked, let picked { await open(picked) }
        }
    }

    @objc private func goToTime() {
        guard let f = shown?["from"]?.doubleValue else { return }
        owner?.go(to: .edit)
        Task { await owner?.runTool("player.seek", .object(["time": .number(f)])) }
    }

    @objc private func selectClips() {
        guard let ids = shown?["clips"]?.arrayValue?.compactMap(\.stringValue) else { return }
        owner?.go(to: .edit)
        owner?.timeline.select(ids.map { EntityID($0) })
    }
}

/// A row picked in a list: a shade lighter, no system color.
final class QuietRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirty: NSRect) {
        Theme.control.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: Theme.controlRadius, yRadius: Theme.controlRadius).fill()
    }
}
