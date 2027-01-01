import AppKit

extension MainWindowController {
    func testInspectorVisuals(_ check: (String, Bool, String) -> Void) {
        func light(_ color: NSColor) -> CGFloat {
            func linear(_ x: CGFloat) -> CGFloat { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.05 + 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        check("Plain tracks stand out on cards", light(Theme.sliderTrack) / light(Theme.raised) >= 3, "")
        check("Captions and layer titles have text contrast", light(Theme.cardCaption) / light(Theme.raised) >= 4.5
              && light(Theme.layerLight) / light(Theme.layer) >= 4.5, "")
        let rows = inspector.allSubviews.compactMap { $0 as? ParameterRow }
        let icons = rows.filter { $0.allSubviews.contains { $0 is NSImageView } }.map { $0.labelField.stringValue }
        check("All six tone controls have symbols and Style names Denoise",
              ["Exposure", "Contrast", "Highlights", "Shadows", "Whites", "Blacks"].allSatisfy(icons.contains)
                  && rows.contains { $0.labelField.stringValue == "Denoise" }, "\(icons)")
        let view = playerView.overlay, r = view.bounds
        let centers = [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.maxY)].map(view.handleCenter)
        check("Handles at the edges fit entirely in the picture view",
              centers.allSatisfy { r.insetBy(dx: 4.5, dy: 4.5).contains($0) }, "\(centers)")
    }
}
