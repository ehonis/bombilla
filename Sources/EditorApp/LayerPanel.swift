import AppKit
import EditorCore
import EditorKit
import MediaEngine
import UniformTypeIdentifiers

/// The part of the Clip panel for layers made by code: a control for every
/// value the code declares, the state of its render and its source. What an
/// agent writes is changed here by hand without reading the code.
extension ClipInspectorView {
    func buildLayer(_ asset: MediaAsset) {
        guard let layer = asset.layer, let p = project else { return }
        let state = NSStackView()
        state.spacing = 8
        if !layer.isNative { content.addArrangedSubview(state) }
        stateLabel = state
        showState()
        for (own, now) in zip(layer.params, p.resolvedParams(asset)) {
            content.addArrangedSubview(paramRow(own, now.value, asset, p))
        }
        if layer.params.isEmpty { content.addArrangedSubview(note("Its code declares no controls. An agent can add some, or change the code.")) }
        if !layer.isNative {
            content.addArrangedSubview(NSStackView(views: [action("code", "Edit code…") { [weak self] _ in self?.owner?.editCode(asset.id) }]))
        }
    }

    /// Writes the render state of the shown layer, without building the panel again.
    func showState() {
        guard let row = stateLabel, let a = asset else { return }
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func say(_ s: String, _ color: NSColor = .secondaryLabelColor) {
            let l = note(s)
            l.textColor = color
            l.preferredMaxLayoutWidth = 220
            row.addArrangedSubview(l)
        }
        switch owner?.layerStates[a.id] {
        case .ready: say("Rendered")
        case .rendering(let f): say(f > 0 ? "Rendering \(Int(f * 100))%" : "Rendering…")
        case .failed(let why):
            say(String(why.prefix(600)), .systemRed)
            row.addArrangedSubview(action("retry", "Try again") { [weak self] _ in self?.run("layer.render", [:]) })
        case .notAllowed:
            say("Its code came with the project and has not run on this Mac.", .systemYellow)
            row.addArrangedSubview(action("allow", "Look and allow…") { [weak self] _ in self?.owner?.askToAllow() })
        case nil: say("Not on the timeline")
        }
    }

    // MARK: one control per value

    private func paramRow(_ own: LayerParam, _ now: ParamValue, _ asset: MediaAsset, _ p: Project) -> NSView {
        let key = "param." + own.name, native = asset.layer?.isNative == true
        /// Shows the value on the picture while it is being chosen; code layers render once it is set.
        func look(_ v: ParamValue) { if native { preview(asset.id, own.name, v) } }
        func set(_ v: ParamValue) {
            guard v != now || own.marker != nil else { owner?.endPreview(); return }
            commit("layer.setParams", ["id": .string(asset.id.raw), "values": .object([own.name: (try? JSONValue(encoding: v)) ?? .null])])
        }
        let name = fixed(label(own.label ?? own.name.prefix(1).uppercased() + own.name.dropFirst()), 88)
        name.toolTip = own.name
        var views: [NSView] = [name]
        switch own.kind {
        case .text where native && own.name == "font":
            let box = NSComboBox()
            box.addItems(withObjectValues: NSFontManager.shared.availableFontFamilies)
            box.completes = true
            box.numberOfVisibleItems = 16
            box.stringValue = now.string ?? ""
            register(box, key, width: 200) { set(.text($0.stringValue)) }
            views.append(box)
        case .text:
            let f = field(key, now.string ?? "", width: 200) { set(.text($0)) }
            f.onType = { look(.text($0)) }
            f.usesSingleLineMode = false
            f.cell?.wraps = true
            f.cell?.isScrollable = false
            f.lineBreakMode = .byWordWrapping
            f.preferredMaxLayoutWidth = 200
            f.maximumNumberOfLines = 8
            f.toolTip = "⌥↩ starts a new line"
            views.append(f)
        case .number:
            let v = now.double ?? 0
            if let low = own.min, let high = own.max, high > low {
                // A wide range gets a slider around the value; the field takes any.
                let top = high - low > 400 ? min(high, max(low + 100, v + 100, v * 3)) : high
                let s = CommitSlider(value: v, minValue: low, maxValue: top, target: nil, action: nil)
                let whole = high - low >= 20 && v == v.rounded()
                func read(_ s: NSControl) -> Double { whole ? s.doubleValue.rounded() : (s.doubleValue * 1000).rounded() / 1000 }
                let f = field(key + ".field", Self.number(v), width: 52) { if let n = Self.number($0) { set(.number(n)) } }
                register(s, key, width: 138) { [weak f] c in
                    let n = read(c)
                    f?.stringValue = Self.number(n)
                    if CommitSlider.isFinal(c as! NSSlider) { set(.number(n)) } else { look(.number(n)) }
                }
                views += [s, f]
            } else {
                views.append(field(key, Self.number(v), width: 90) { if let n = Self.number($0) { set(.number(n)) } })
            }
        case .color:
            let well = NSColorWell(style: .minimal)
            NSColorPanel.shared.showsAlpha = true
            well.color = (now.string.flatMap(RGBA.init)).map(NSColor.init) ?? .white
            register(well, key, width: 44) { [weak self] c in
                guard let hex = (c as? NSColorWell)?.color.hex else { return }
                look(.text(hex))
                // The colour panel never says it is done: set once it rests.
                self?.settle { set(.text(hex)) }
            }
            views += [well, field(key + ".field", now.string ?? "", width: 90) { set(.text($0)) }]
        case .toggle:
            let b = NSButton(checkboxWithTitle: "", target: nil, action: nil)
            b.state = now.bool == true ? .on : .off
            register(b, key) { set(.flag(($0 as? NSButton)?.state == .on)) }
            views.append(b)
        case .choice:
            views.append(popup(key, own.choices ?? [], now.string) { set(.text($0)) })
        case .file:
            let files = asset.layer?.files.keys.sorted() ?? []
            views.append(popup(key, ["None"] + files + ["Choose a file…"], now.string?.isEmpty == false ? now.string : "None") { [weak self] pick in
                if pick == "Choose a file…" { self?.chooseFile(for: own.name, of: asset) } else { set(.text(pick == "None" ? "" : pick)) }
            })
        case .time:
            views.append(field(key, Self.number(((now.double ?? 0) * 1000).rounded() / 1000), width: 60) { if let n = Self.number($0) { set(.number(n)) } })
            views.append(label("s"))
            if !p.markers.isEmpty {
                views.append(markerPopup(key + ".marker", own.marker, p) { [weak self] m in
                    self?.run("layer.linkParam", ["id": .string(asset.id.raw), "param": .string(own.name), "marker": m.map { .string($0.raw) } ?? .null])
                })
            }
        }
        let row = NSStackView(views: views)
        row.spacing = 8
        row.alignment = own.kind == .text ? .firstBaseline : .centerY
        return row
    }

    private func chooseFile(for param: String, of asset: MediaAsset) {
        let panel = NSOpenPanel()
        panel.message = "The file is copied into the project."
        guard panel.runModal() == .OK, let url = panel.url else { return rebuild() }
        Task {
            guard let editor = owner?.runtime.editor else { return }
            do {
                var c = LayerEdit.Change()
                let path = "files/" + url.lastPathComponent.trimmingCharacters(in: .init(charactersIn: "."))
                c.files[path] = .some(try Data(contentsOf: url))
                c.values[param] = .text(path)
                try await LayerEdit.write(c, to: asset.id, editor: editor)
            } catch { owner?.show("\(error)") }
        }
    }

    /// The picture with one value changed, before it is set.
    private func preview(_ id: EntityID, _ name: String, _ v: ParamValue) {
        guard var p = project, let i = p.media.firstIndex(where: { $0.id == id }), var l = p.media[i].layer,
              let k = l.params.firstIndex(where: { $0.name == name }), let ok = try? l.params[k].checked(v, files: l.files) else { return }
        l.params[k].value = ok
        p.media[i].layer = l
        owner?.preview(p)
    }

    // MARK: mask, anchor, credit

    func buildMask(_ clip: Clip) {
        content.addArrangedSubview(title("Mask"))
        let m = clip.mask
        content.addArrangedSubview(NSStackView(views: [fixed(label("Shape"), 88), popup("mask", ["None", "Rectangle", "Ellipse"], m.map { $0.shape == .ellipse ? "Ellipse" : "Rectangle" } ?? "None") { [weak self] pick in
            guard let self else { return }
            if pick == "None" { return run("clip.setMask", ["ids": ids, "remove": .bool(true)]) }
            var a: [String: JSONValue] = ["ids": ids, "shape": .string(pick.lowercased())]
            if m == nil { (a["width"], a["height"]) = (.number(0.8), .number(0.5)) }
            run("clip.setMask", a)
        }]))
        guard let m else { return }
        for (key, text, value, range) in [("x", "Across", m.x, 0.0...1.0), ("y", "Down", m.y, 0...1), ("width", "Width", m.width, 0.01...1.5), ("height", "Height", m.height, 0.01...1.5),
                                          ("radius", "Round corners", m.radius, 0...0.5), ("feather", "Soft edge", m.feather, 0...0.3)] where key != "radius" || m.shape == .rectangle {
            let v = label(Self.number(value))
            let s = CommitSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
            if key == "x" || key == "y" { s.origin = 0.5 }
            register(s, "mask." + key, width: 170) { [weak self] c in
                guard let self else { return }
                let n = (c.doubleValue * 1000).rounded() / 1000
                v.stringValue = Self.number(n)
                if CommitSlider.isFinal(c as! NSSlider) { return commit("clip.setMask", ["ids": ids, key: .number(n)]) }
                guard var p = project else { return }
                var set = SetClipMask(ids: selection)
                switch key {
                case "x": set.x = n
                case "y": set.y = n
                case "width": set.width = n
                case "height": set.height = n
                case "radius": set.radius = n
                default: set.feather = n
                }
                if (try? set.apply(to: &p)) != nil { owner?.preview(p) }
            }
            content.addArrangedSubview(NSStackView(views: [fixed(label(text), 88), s, v]))
        }
        let b = NSButton(checkboxWithTitle: "Hide the inside instead", target: nil, action: nil)
        b.state = m.invert ? .on : .off
        register(b, "mask.invert") { [weak self] c in
            guard let self else { return }
            run("clip.setMask", ["ids": ids, "invert": .bool((c as? NSButton)?.state == .on)])
        }
        content.addArrangedSubview(b)
    }

    func buildAnchor(_ clip: Clip) {
        guard let p = project, !p.markers.isEmpty else { return }
        content.addArrangedSubview(NSStackView(views: [fixed(label("Moves with"), 88), markerPopup("anchor", clip.anchor, p) { [weak self] m in
            guard let self else { return }
            run("clip.setAnchor", ["ids": ids, "marker": m.map { .string($0.raw) } ?? .null])
        }]))
    }

    /// Where someone else's file came from. Always shown for sound.
    func buildCredit(_ asset: MediaAsset) {
        guard asset.credit != nil || asset.info.video == nil || writingCredit == asset.id else {
            content.addArrangedSubview(NSStackView(views: [action("credit", "Source and licence…") { [weak self] _ in
                self?.writingCredit = asset.id
                self?.rebuild()
            }]))
            return
        }
        content.addArrangedSubview(title("Source and licence"))
        let c = asset.credit ?? Credit()
        for (key, text, value) in [("title", "Title", c.title), ("author", "By", c.author), ("source", "From", c.source), ("licence", "Licence", c.licence), ("note", "Note", c.note)] {
            content.addArrangedSubview(NSStackView(views: [fixed(label(text), 88), field("credit." + key, value ?? "", width: 200) { [weak self] s in
                if s != (value ?? "") { self?.run("media.setCredit", ["id": .string(asset.id.raw), key: .string(s)]) }
            }]))
        }
    }

    // MARK: small views

    private func register(_ c: NSControl, _ key: String, width: CGFloat? = nil, _ change: @escaping (NSControl) -> Void) {
        c.controlSize = .small
        c.identifier = .init(key)
        c.target = self
        c.action = #selector(changed(_:))
        if let width { c.widthAnchor.constraint(equalToConstant: width).isActive = true }
        controls[key] = c
        handlers[ObjectIdentifier(c)] = change
    }

    @objc private func changed(_ c: NSControl) {
        guard !rebuilding else { return }
        handlers[ObjectIdentifier(c)]?(c)
    }

    private func field(_ key: String, _ value: String, width: CGFloat, _ set: @escaping (String) -> Void) -> ParamField {
        let f = ParamField(string: value)
        f.given = value
        f.font = .systemFont(ofSize: 12)
        f.cell?.sendsActionOnEndEditing = true
        register(f, key, width: width) { set($0.stringValue) }
        return f
    }

    private func popup(_ key: String, _ items: [String], _ value: String?, _ set: @escaping (String) -> Void) -> NSPopUpButton {
        let b = NSPopUpButton(frame: .zero, pullsDown: false)
        // addItems would merge two of the same name.
        for i in items { b.menu?.addItem(NSMenuItem(title: i, action: nil, keyEquivalent: "")) }
        if let value { b.selectItem(withTitle: value) }
        register(b, key) { set(($0 as? NSPopUpButton)?.titleOfSelectedItem ?? "") }
        return b
    }

    private func markerPopup(_ key: String, _ marker: EntityID?, _ p: Project, _ set: @escaping (EntityID?) -> Void) -> NSPopUpButton {
        let b = NSPopUpButton(frame: .zero, pullsDown: false)
        b.menu?.addItem(NSMenuItem(title: "No marker", action: nil, keyEquivalent: ""))
        for m in p.markers { b.menu?.addItem(NSMenuItem(title: "⚑ " + (m.name.isEmpty ? MainWindowController.format(m.time) : m.name), action: nil, keyEquivalent: "")) }
        b.selectItem(at: marker.flatMap { id in p.markers.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0)
        register(b, key) {
            let i = ($0 as? NSPopUpButton)?.indexOfSelectedItem ?? 0
            set(i > 0 && i <= p.markers.count ? p.markers[i - 1].id : nil)
        }
        return b
    }

    private func action(_ key: String, _ text: String, _ press: @escaping (NSControl) -> Void) -> NSButton {
        let b = NSButton(title: text, target: nil, action: nil)
        b.bezelStyle = .rounded
        register(b, key, press)
        return b
    }

    /// Sets what was shown while a control moved, then goes back to the player's own picture.
    private func commit(_ tool: String, _ args: [String: JSONValue]) {
        Task {
            await owner?.runTool(tool, .object(args))
            owner?.endPreview()
        }
    }

    static func number(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e9 ? String(Int(v)) : String(format: "%.3f", v).replacing(/0+$/, with: "") }
    static func number(_ s: String) -> Double? { Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }

    private func settle(_ f: @escaping @MainActor () -> Void) {
        settling?.invalidate()
        settling = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in MainActor.assumeIsolated { f() } }
    }

    // MARK: a field that outlives the panel being built again

    struct Typing {
        var key: String, clip: EntityID?, range: NSRange
        /// Set when something was typed: a field that is only in focus shows
        /// what an agent or an undo just made of its value.
        var text: String?
    }

    func typed() -> Typing? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, let f = editor.delegate as? NSControl,
              let key = f.identifier?.rawValue, controls[key] === f else { return nil }
        let typed = (f as? ParamField).map { $0.given != editor.string } ?? true
        return Typing(key: key, clip: builtFor, range: editor.selectedRange(), text: typed ? editor.string : nil)
    }

    func goOnTyping(_ t: Typing?) {
        builtFor = selection.first
        guard let t, t.clip == builtFor, let f = controls[t.key] as? NSTextField else { return }
        window?.makeFirstResponder(f)
        guard let editor = f.currentEditor() else { return }
        if let text = t.text { editor.string = text }
        let length = (editor.string as NSString).length, start = min(t.range.location, length)
        editor.selectedRange = NSRange(location: start, length: min(t.range.length, length - start))
    }
}

/// A text field that also tells what is in it while someone types.
final class ParamField: NSTextField {
    /// What it showed when it was made.
    var given = ""
    var onType: ((String) -> Void)?

    override func textDidChange(_ n: Notification) {
        super.textDidChange(n)
        invalidateIntrinsicContentSize()
        onType?(currentEditor()?.string ?? stringValue)
    }
}

extension NSColor {
    convenience init(_ c: RGBA) { self.init(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }

    /// #RRGGBB, or #RRGGBBAA when it is see-through.
    var hex: String? {
        guard let c = usingColorSpace(.sRGB) else { return nil }
        var v = [c.redComponent, c.greenComponent, c.blueComponent]
        if c.alphaComponent < 0.999 { v.append(c.alphaComponent) }
        return "#" + v.map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }
}
