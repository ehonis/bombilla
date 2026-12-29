import AppKit
import EditorCore
import EditorKit
import MediaEngine

/// The part of the Clip panel for covers: boxes that follow a face or stay
/// where they are put. On the picture they are dragged (PictureOverlay.swift).
extension ClipInspectorView {
    func buildCovers(_ clip: Clip, _ asset: MediaAsset) {
        guard let p = project, asset.layer == nil else { return }
        let covers = p.covers.filter { $0.asset == asset.id }
        content.addArrangedSubview(title("Cover a face"))
        content.addArrangedSubview(NSStackView(views: [
            press("cover.track", covers.contains(where: \.isTracked) ? "Another face" : "Cover the face", "Finds the face and puts a black box on it that follows it through the whole clip") { [weak self] in self?.track(clip) },
            press("cover.box", "Box by hand", "A box that stays where you put it, for what the tracker cannot see") { [weak self] in
                self?.run("cover.add", ["clip": .string(clip.id.raw)])
            },
            press("cover.check", "Check", "Looks for faces that show anywhere on the timeline") { [weak self] in self?.checkFaces() },
        ]))
        guard !covers.isEmpty else { return }
        for c in covers {
            let id: JSONValue = .string(c.id.raw), picked = owner?.playerView.overlay.picked == c.id
            let name = label(c.name + (c.pins.isEmpty ? "" : c.pins.count == 1 ? " · moved once" : " · moved \(c.pins.count) times"))
            name.lineBreakMode = .byTruncatingTail
            name.textColor = picked ? .systemYellow : .labelColor
            let well = NSColorWell(style: .minimal), rgb = Accent.rgb(c.color) ?? (0, 0, 0)
            well.color = NSColor(srgbRed: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1)
            well.widthAnchor.constraint(equalToConstant: 34).isActive = true
            register(well, "cover.color.\(c.id)") { [weak self] w in
                guard let self, let hex = (w as? NSColorWell)?.color.hex else { return }
                settle { [weak self] in self?.run("cover.update", ["id": id, "color": .string(hex)]) }
            }
            content.addArrangedSubview(NSStackView(views: [fixed(name, 190), well, press("cover.remove.\(c.id)", "Remove", "What is under it shows again") { [weak self] in
                self?.run("cover.remove", ["ids": .array([id])])
            }]))
            // When it shows, as this clip's part of the file.
            func shows(_ t: Time?) -> String { t.map { MainWindowController.format(clip.start + Time(ticks: Int64((Double(($0 - clip.sourceStart).ticks) / clip.speed).rounded()))) } ?? "" }
            let when = c.from == nil && c.to == nil ? "Shows all the time" : "Shows " + [c.from.map { _ in "from " + shows(c.from) }, c.to.map { _ in "to " + shows(c.to) }].compactMap { $0 }.joined(separator: " ")
            let menu = NSPopUpButton(frame: .zero, pullsDown: true)
            menu.addItem(withTitle: when)
            let choices: [(String, (JSONValue) -> [String: JSONValue])] = [("From the playhead on", { ["from": $0] }), ("Up to the playhead", { ["to": $0] }), ("All the time", { _ in ["always": .bool(true)] })]
            for (t, _) in choices { menu.addItem(withTitle: t) }
            register(menu, "cover.when.\(c.id)") { [weak self] m in
                guard let self, let i = (m as? NSPopUpButton)?.indexOfSelectedItem, i > 0, let owner else { return }
                run("cover.update", choices[i - 1].1(.number(owner.timeline.playhead.seconds)).merging(["id": id, "clip": .string(clip.id.raw)]) { $1 })
            }
            content.addArrangedSubview(menu)
            var row: [NSView] = []
            if !c.pins.isEmpty {
                row.append(press("cover.keep.\(c.id)", "Keep from here", "Holds the box as it is now for the rest of the footage") { [weak self] in
                    guard let owner = self?.owner else { return }
                    self?.run("cover.pin", ["id": id, "time": .number(owner.timeline.playhead.seconds), "clip": .string(clip.id.raw), "hold": .bool(true)])
                })
                row.append(press("cover.reset.\(c.id)", c.isTracked ? "Back to tracked" : "Back to one place", "Takes back every move made by hand") { [weak self] in self?.run("cover.unpin", ["id": id]) })
            }
            if !row.isEmpty { content.addArrangedSubview(NSStackView(views: row)) }
        }
        let on = NSButton(checkboxWithTitle: "Show \(covers.count == 1 ? "it" : "them") on this clip", target: nil, action: nil)
        on.state = clip.uncovered ? .off : .on
        register(on, "cover.shown") { [weak self] b in
            self?.run("cover.show", ["clip": .string(clip.id.raw), "shown": .bool((b as? NSButton)?.state == .on)])
        }
        content.addArrangedSubview(on)
        content.addArrangedSubview(note("Pause and drag the box on the picture, or a corner. The frames around it follow."))
    }

    private func press(_ key: String, _ title: String, _ tip: String, _ act: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        b.toolTip = tip
        register(b, key) { _ in act() }
        return b
    }

    private func track(_ clip: Clip) {
        report("face.track", ["clip": .string(clip.id.raw)]) { r in
            guard r["jobId"] == nil else { return "Still looking for the face; the box appears when it is done." }
            let open = r["uncovered"]?.arrayValue ?? []
            let others = Int(r["otherPeople"]?.doubleValue ?? 0)
            let left = open.isEmpty ? "No face shows now." : "A face still shows \(Self.places(open))."
            return "Covered. " + left + (others > 0 && !open.isEmpty ? " \(others) more \(others == 1 ? "person" : "people") in the picture." : "")
        }
    }

    private func checkFaces() {
        report("face.check", [:]) { r in
            guard r["jobId"] == nil else { return "Still looking; press Check again in a moment." }
            let open = r["uncovered"]?.arrayValue ?? []
            return open.isEmpty ? "No face shows anywhere on the timeline." : "A face shows \(Self.places(open))."
        }
    }

    /// "at 0:01.20–0:02.00 and 3 more places"
    private static func places(_ open: [JSONValue]) -> String {
        let list = open.prefix(3).map { MainWindowController.format(Time(seconds: $0["from"]?.doubleValue ?? 0)) + "–" + MainWindowController.format(Time(seconds: $0["to"]?.doubleValue ?? 0)) }
        return "at " + list.joined(separator: ", ") + (open.count > 3 ? " and \(open.count - 3) more places" : "")
    }
}
