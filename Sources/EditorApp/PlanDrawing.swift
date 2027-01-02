import AppKit
import EditorCore

extension PlanBoard {
    static func symbol(_ shot: String) -> String {
        switch shot.lowercased() {
        case "wide": "mountain.2"
        case "medium": "person.crop.rectangle"
        case "close-up": "person.crop.square"
        case "detail": "viewfinder.circle"
        case "over the shoulder": "person.2"
        case "overhead": "arrow.down.to.line"
        case "point of view": "eye"
        case "talking to camera": "person.wave.2"
        case "b-roll": "film.stack"
        default: "viewfinder"
        }
    }

    private func words(_ s: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor = Theme.text, wrap: Bool = false) {
        guard rect.width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        let text = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func icon(_ name: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor) {
        guard let image = Theme.symbol(name, size, color) else { return }
        image.draw(in: NSRect(x: round(x - image.size.width / 2), y: round(y - image.size.height / 2), width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func paint(_ dirty: NSRect) {
        let now = CACurrentMediaTime()
        if day {
            for group in groups {
                words(group.title, NSRect(x: 20, y: group.y, width: bounds.width - 40, height: 24), Theme.heading)
            }
            if order.isEmpty { words(toShootOnly ? "All shots are covered." : "Add a suggested shot to the plan to check it off.", bounds.insetBy(dx: 20, dy: 20), Theme.body, Theme.quiet) }
        }
        let held = drag?.gap == nil ? nil : drag
        if let gap = held?.gap {
            let path = NSBezierPath(roundedRect: frames[gap], xRadius: Theme.cardRadius, yRadius: Theme.cardRadius)
            Theme.you.withAlphaComponent(0.08).setFill()
            path.fill()
            Theme.you.setStroke()
            path.setLineDash([5, 4], count: 2, phase: 0)
            path.stroke()
        }
        for i in order where i != held?.source {
            let rect = position(i, now)
            guard dirty.intersects(rect.insetBy(dx: -2, dy: -2)) else { continue }
            if day { dayRow(i, rect) } else { card(i, rect) }
            if i == picked { FocusRing.draw(on: self, in: rect, radius: Theme.cardRadius, onAccent: true) }
            if drop == i {
                let band = NSRect(x: rect.minX, y: rect.midY - 15, width: rect.width, height: 30)
                Theme.ground.withAlphaComponent(0.94).setFill()
                band.fill()
                words(dropLabel, band.insetBy(dx: 9, dy: 7), Theme.font(12, .semibold), Theme.you)
            }
        }
        if let dropLine {
            Theme.you.setFill()
            NSBezierPath(roundedRect: dropLine, xRadius: 1.5, yRadius: 1.5).fill()
        }
        if let held {
            let p = convert(held.mouse, from: nil)
            let rect = frames[held.source].offsetBy(dx: p.x - held.down.x, dy: p.y - held.down.y)
            card(held.source, rect)
        }
    }

    static func titleRight(_ r: NSRect, pad: CGFloat, mustHave: Bool) -> CGFloat {
        r.maxX - (mustHave ? max(pad + 18, 29) : pad)
    }

    private func card(_ i: Int, _ r: NSRect) {
        let row = rows[i], c = row.card, on = selected == c.id || drop == i
        let outline = NSBezierPath(roundedRect: r, xRadius: Theme.cardRadius, yRadius: Theme.cardRadius)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        Theme.raised.setFill()
        r.fill()
        let picture = NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height - 100)
        if let skim, skim.card == c.id {
            skim.image.planFrame(in: picture)
        } else if let owner, let image = images.picture(c, owner: owner) {
            image.image.planFrame(in: picture)
            if image.reference {
                let back = NSRect(x: picture.maxX - 29, y: picture.minY + 6, width: 24, height: 22)
                NSColor.black.withAlphaComponent(0.6).setFill()
                NSBezierPath(roundedRect: back, xRadius: 5, yRadius: 5).fill()
                icon("photo", back.midX, back.midY, 14, .white)
            }
        } else {
            Theme.lane.setFill()
            picture.fill()
            icon(Self.symbol(c.shot), picture.midX, picture.midY, 29, Theme.faint)
            let path = NSBezierPath(roundedRect: picture.insetBy(dx: 5, dy: 5), xRadius: 6, yRadius: 6)
            path.setLineDash([4, 4], count: 2, phase: 0)
            Theme.controlHover.setStroke()
            path.stroke()
        }
        let pad: CGFloat = r.width < 150 ? 7 : 11
        let x = r.minX + pad, y = picture.maxY + 9, w = r.width - 2 * pad
        let color = c.suggested != nil ? Theme.agent : on ? Theme.you : Theme.quiet
        words(row.number.map(String.init) ?? "", NSRect(x: x, y: y, width: 30, height: 18), Theme.digits(13, .semibold), color)
        let indent: CGFloat = row.number.map { $0 > 99 ? 30 : $0 > 9 ? 21 : 14 } ?? 0
        let right = Self.titleRight(r, pad: pad, mustHave: c.mustHave)
        words(c.what.isEmpty ? "Untitled shot" : c.what, NSRect(x: x + indent, y: y, width: right - x - indent, height: 34), Theme.font(13, .semibold), wrap: true)
        if c.mustHave { icon("star.fill", r.maxX - 17, y + 8, 11, Theme.text) }
        let comments = c.comments.filter { !$0.resolved }.count
        let length = Self.length(row), font = Theme.digits(11.5)
        let room = ceil((length as NSString).size(withAttributes: [.font: font]).width)
        let how = [c.shot, c.camera].filter { !$0.isEmpty }.joined(separator: " · ")
        words(how, NSRect(x: x, y: y + 38, width: w - room - 6, height: 17), Theme.body, Theme.quiet)
        words(length, NSRect(x: x + w - room, y: y + 38, width: room + 1, height: 16), font, c.length == nil ? Theme.quiet : Theme.text)
        if comments > 0 {
            icon("bubble.left", r.maxX - 32, y + 72, 11, Theme.quiet)
            words("\(comments)", NSRect(x: r.maxX - 22, y: y + 65, width: 20, height: 16), Theme.digits(11), Theme.quiet)
        }
        // The state has the row to itself: "Filmed, no file yet" is as wide as the narrowest shot.
        words(Self.state(row), NSRect(x: x, y: y + 65, width: w + 2 - (comments > 0 ? 30 : 0), height: 16), Theme.font(11, .medium), c.suggested != nil ? Theme.agent : Theme.quiet)
        NSGraphicsContext.restoreGraphicsState()
        if on || c.suggested != nil {
            color.setStroke()
            outline.lineWidth = on ? 2 : 1
            outline.stroke()
        }
    }

    static func state(_ r: PlanComparison.Row) -> String {
        switch r.state {
        case .missing: "To shoot"
        case .filmed: "Filmed, no file yet"
        case .footage: "Has footage"
        case .suggested: "Suggested"
        case .inCut: "In the cut"
        }
    }

    static func length(_ r: PlanComparison.Row) -> String {
        func seconds(_ t: Time) -> String { ControlPanel.number((t.seconds * 10).rounded() / 10) }
        let goal = r.card.length.map(seconds)
        if r.state == .inCut { return seconds(r.length) + (goal.map { " / " + $0 } ?? "") + " s" }
        return goal.map { $0 + " s" } ?? "≈\(seconds(r.plannedLength)) s"
    }

    private func dayRow(_ i: Int, _ r: NSRect) {
        let row = rows[i], c = row.card, done = c.shotOnDay || row.covered
        if c.id == selected || drop == i {
            Theme.raised.setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        }
        icon(done ? "checkmark.circle.fill" : "circle", r.minX + 27, r.midY, 27, c.shotOnDay && !row.covered ? Theme.you : done ? Theme.faint : Theme.quiet)
        let x = r.minX + 60, w = r.width - 85
        let about = [Self.state(row), c.mustHave ? "Must have" : "", c.shot, Self.length(row), c.notes].filter { !$0.isEmpty }.joined(separator: " · ")
        words((row.number.map { "\($0)   " } ?? "") + (c.what.isEmpty ? "Untitled shot" : c.what), NSRect(x: x, y: r.minY + 14, width: w, height: 24), Theme.font(17, .medium), done ? Theme.quiet : Theme.text)
        words(about, NSRect(x: x, y: r.minY + 42, width: w, height: 20), Theme.font(13), Theme.quiet)
        Theme.line.setFill()
        NSRect(x: x, y: r.maxY - 1, width: w, height: 1).fill()
    }
}
