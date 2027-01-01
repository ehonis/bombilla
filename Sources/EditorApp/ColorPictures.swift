import AppKit

/// Keep the whole shot visible. Portraits get the tile's full height.
func fittedPicture(_ size: CGSize, in rect: CGRect) -> CGRect {
    let scale = min(rect.width / max(1, size.width), rect.height / max(1, size.height))
    let w = size.width * scale, h = size.height * scale
    return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
}

@MainActor
extension ChoiceElement {
    static func picture(_ label: String, selected: Bool, frame: NSRect, in view: NSView,
                        press: @escaping @MainActor () -> Void) -> ChoiceElement {
        let item = make(label, role: .button, selected: selected, enabled: true, frame: frame, in: view, press: press)
        item.setAccessibilitySelected(selected)
        return item
    }
}
