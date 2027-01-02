import AppKit
import EditorCore

extension TimelineView {
    /// Text and counters read once, even when the visible part of a long
    /// title changes. Other layers, such as wipes, keep their filmstrip.
    static func titleLine(_ params: [LayerParam]) -> String? {
        func value(_ name: String) -> ParamValue? { params.first { $0.name == name }?.value }
        if let from = value("from")?.double, let to = value("to")?.double {
            let unit = value("unit")?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "\(ControlPanel.number(from)) → \(ControlPanel.number(to))" + (unit.isEmpty ? "" : " " + unit)
        }
        for key in ["headline", "text", "title", "caption", "subtitle"] {
            guard let words = value(key)?.string else { continue }
            let line = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !line.isEmpty { return line }
        }
        return nil
    }

    func drawLayerBody(_ asset: MediaAsset, in project: Project, rect: NSRect) -> Bool {
        Theme.layerWell.setFill()
        rect.fill()
        guard let line = Self.titleLine(project.resolvedParams(asset)) else { return false }
        let left = max(rect.minX, visibleRect.minX + header) + 10
        let width = min(rect.maxX, visibleRect.maxX) - left - 10
        guard width >= 12 else { return true }
        let text = NSAttributedString(string: line, attributes: [.font: Theme.font(11, .medium), .foregroundColor: Theme.text])
        text.draw(with: NSRect(x: left, y: (rect.midY - 7).rounded(), width: width, height: 14),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return true
    }
}
