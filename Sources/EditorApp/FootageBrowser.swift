import AppKit
import EditorCore

/// Search, filters and the viewport are shared by the project and sources.
/// Edit uses the same browser with a single column and fewer controls.
@MainActor
final class FootageBrowser: NSView, NSSearchFieldDelegate {
    let grid: FootageGrid
    let search: NSSearchField = SoftSearchField()
    let filters = SoftTabs(labels: FootageItem.Filter.allCases.map(\.rawValue), trackingMode: .selectOne, target: nil, action: nil)
    let sort = SoftPopUp(frame: .zero, pullsDown: false)
    private let size = NSSlider(value: 200, minValue: 96, maxValue: 320, target: nil, action: nil)
    private let sizeIcon = NSImageView()
    let scroll = NSScrollView()
    private let state = FootageState()
    private let warning = NSTextField(labelWithString: "")
    private let find = SoftButton(title: "Find files…", target: nil, action: nil)
    var onFilter: (() -> Void)?
    private var files: [FootageItem] = []
    private var isSource = false
    var filter: FootageItem.Filter { FootageItem.Filter.allCases[max(0, filters.selectedSegment)] }
    override var isFlipped: Bool { true }

    init(compact: Bool = false) {
        grid = FootageGrid(compact: compact)
        super.init(frame: .zero)
        for v in [search, filters, sort, size, sizeIcon, scroll, state, warning, find] as [NSView] { addSubview(v) }
        search.placeholderString = "Search footage"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.setAccessibilityLabel("Search footage")
        filters.target = self
        filters.action = #selector(changed)
        filters.selectedSegment = 0
        filters.setAccessibilityLabel("Filter footage")
        sort.addItems(withTitles: FootageItem.Order.allCases.map(\.rawValue))
        sort.target = self
        sort.action = #selector(changed)
        sort.toolTip = "Sort by recording time, name or length"
        sort.setAccessibilityLabel("Sort by")
        size.target = self
        size.action = #selector(sizeChanged)
        size.isContinuous = true
        size.controlSize = .small
        size.trackFillColor = Theme.quiet
        size.setAccessibilityLabel("Thumbnail size")
        sizeIcon.image = Theme.symbol("square.grid.2x2", 13, Theme.quiet)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = grid
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(grid, selector: #selector(FootageGrid.showVisible), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        warning.textColor = Theme.wrong
        warning.font = Theme.font(12, .medium)
        warning.lineBreakMode = .byTruncatingTail
        find.target = NSApp.delegate
        find.action = #selector(AppDelegate.findFootage(_:))
        for v in [filters, sort, size, sizeIcon] as [NSView] { v.isHidden = compact }
        warning.isHidden = true
        find.isHidden = true
        state.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = bounds.width, compact = grid.compact
        let need = filters.intrinsicContentSize.width, order = sort.intrinsicContentSize.width
        let two = !compact && width < need + order + 310
        let mark = max(0, width - 116)
        let end = compact ? width : two ? mark - 12 : mark - order - need - 36
        search.frame = NSRect(x: 0, y: 2, width: max(0, compact ? width : min(two ? width : 300, end)), height: 26)
        let y: CGFloat = two ? 38 : 1
        filters.frame = NSRect(x: two ? 0 : search.frame.maxX + 12, y: y, width: need, height: 28)
        sort.frame = NSRect(x: two ? width - order : filters.frame.maxX + 12, y: y + 1, width: order, height: 26)
        sizeIcon.frame = NSRect(x: mark, y: 7, width: 16, height: 16)
        size.frame = NSRect(x: mark + 22, y: 4, width: 94, height: 22)
        var top: CGFloat = two ? 78 : 40
        if !warning.isHidden {
            let w = find.intrinsicContentSize.width
            warning.frame = NSRect(x: 2, y: top + 5, width: max(0, width - w - 12), height: 20)
            find.frame = NSRect(x: width - w, y: top, width: w, height: 26)
            top += 34
        }
        // The pictures line up with the search field. The room around a selected one reaches past it.
        let edge = compact ? 0 : FootageTile.inset
        scroll.frame = NSRect(x: -edge, y: top, width: width + edge, height: max(0, bounds.height - top))
        state.frame = NSRect(x: 0, y: top, width: width, height: scroll.frame.height)
        grid.fit()
    }

    func show(_ list: [FootageItem], source: Bool = false, reset: Bool = false) {
        if source != isSource {
            isSource = source
            filters.segmentCount = source ? 4 : 6
            for i in 0..<filters.segmentCount { filters.setLabel(FootageItem.Filter.allCases[i].rawValue, forSegment: i) }
        }
        files = list
        let n = files.filter(\.missing).count
        warning.isHidden = n == 0
        find.isHidden = n == 0
        let lost = files.filter { $0.place == .missing }.count
        warning.textColor = lost == 0 ? Theme.quiet : Theme.wrong
        if lost > 0 {
            warning.stringValue = "\(lost) missing" + (grid.compact ? "" : " · Connect the drive or locate the files.")
        } else {
            warning.stringValue = grid.compact ? "\(n) offline" : "Using previews for \(n) offline file\(n == 1 ? "" : "s")"
        }
        if reset { showAll() } else { apply(reset: false) }
        needsLayout = true
    }

    @objc func showAll() {
        filters.selectedSegment = 0
        search.stringValue = ""
        changed()
    }

    @objc private func sizeChanged() { grid.size = size.doubleValue; grid.fit() }
    @objc func changed() { apply(reset: true) }
    func controlTextDidChange(_ obj: Notification) { changed() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.moveDown(_:)),
              let first = grid.items.first else { return false }
        grid.pick(first, flags: [])
        grid.scroll(.zero)
        return true
    }

    private func apply(reset: Bool) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let order = FootageItem.Order.allCases[max(0, sort.indexOfSelectedItem)]
        let f = filter
        var list = files.filter { f.includes($0) && (query.isEmpty || $0.name.localizedStandardContains(query)) }
        if grid.compact { list.sort { $0.asset.layer == nil && $1.asset.layer != nil } }
        else { list.sort(by: order.before) }
        let empty = list.isEmpty
        state.isHidden = !empty
        scroll.isHidden = empty
        grid.display(list, reset: reset)
        onFilter?()
        if empty {
            if files.isEmpty {
                state.show("film", "No footage yet", "Import files or choose a camera card.", grid.compact ? "Import and add…" : "Import files…") { [weak self] in self?.grid.pool?.importFiles() }
            } else {
                state.show("magnifyingglass", "Nothing found", "Try another name or show all files.", "Show all") { [weak self] in self?.showAll() }
            }
        }
    }
}

@MainActor
final class FootageState: NSView {
    private let symbol = NSImageView(), title = NSTextField(labelWithString: ""), line = NSTextField(wrappingLabelWithString: "")
    private let button = SoftButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private var action: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = Theme.heading
        title.textColor = Theme.text
        line.font = Theme.body
        line.textColor = Theme.quiet
        line.alignment = .center
        spinner.style = .spinning
        button.target = self
        button.action = #selector(pressed)
        let stack = NSStackView(views: [symbol, spinner, title, line, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                                     stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor), line.widthAnchor.constraint(lessThanOrEqualToConstant: 360)])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ icon: String, _ heading: String, _ message: String, _ verb: String = "", _ block: (() -> Void)? = nil) {
        symbol.image = Theme.symbol(icon, 30, Theme.quiet)
        symbol.isHidden = icon.isEmpty
        spinner.isHidden = !icon.isEmpty
        if icon.isEmpty { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        title.stringValue = heading
        line.stringValue = message
        button.title = verb
        button.isHidden = verb.isEmpty
        action = block
    }

    @objc private func pressed() { action?() }
}
