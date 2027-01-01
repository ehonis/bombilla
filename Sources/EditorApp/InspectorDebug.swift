#if DEBUG
import AppKit
import EditorCore
import EditorKit

extension MainWindowController {
    func inspectGesture(_ action: String) async throws -> JSONValue {
        if action == "checks", let id = timeline.selection.first {
            var report: [String: JSONValue] = [:]
            try await testFineDrags(id) { report[$0] = .string("\($1) \($2)") }
            return .object(report)
        }
        if action == "grade" {
            var report: [String: JSONValue] = [:]
            try await testGrade { report[$0] = .string("\($1) \($2)") }
            return .object(report)
        }
        if action == "source" { inspector.allSubviews.compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("Changes affect") }?.performClick(nil) }
        if action == "sample" { inspector.sample(NSColor(srgbRed: 0.09, green: 0.383, blue: 0.92, alpha: 1)) }
        if let v = effectsPanel.controls[action] { _ = fineDrag(v) }
        if action == "access" {
            return .object(["looks": .number(Double(inspector.gallery.accessibilityChildren()?.count ?? 0)),
                            "clips": .number(Double(colorPlace.strip.accessibilityChildren()?.count ?? 0)),
                            "strip": .bool(colorPlace.strip.acceptsFirstResponder)])
        }
        if action == "reset" { inspector.allSubviews.compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("Reset") && !$0.isHiddenOrHasHiddenAncestor }?.performClick(nil) }
        return .object(["ok": .bool(true)])
    }
}
#endif
