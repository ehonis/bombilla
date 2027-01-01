import AppKit

extension MainWindowController {
    func testAccentExamples(_ check: (String, Bool, String) -> Void) {
        let views = accentPanel.allSubviews
        guard let preview = views.compactMap({ $0 as? AccentPreview }).first,
              let examples = views.compactMap({ $0 as? Toggle }).first(where: { $0.title == "Show examples" }),
              let blank = views.compactMap({ $0 as? Toggle }).first(where: { $0.title == "Blank frame" }) else {
            return check("Accent example controls", false, "")
        }
        check("Accent starts with a lower third only", !preview.showExamples && !preview.hideKit, "")
        examples.performClick(nil)
        check("Show examples reveals the kit", preview.showExamples && !preview.hideKit, "")
        blank.performClick(nil)
        check("Blank frame clears examples and lower third", !preview.showExamples && preview.hideKit, "")
        blank.performClick(nil)
    }
}
