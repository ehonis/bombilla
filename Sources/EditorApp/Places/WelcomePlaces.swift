import AppKit
import EditorCore

extension MainWindowController {
    /// Only a person choosing a destination starts a film. Asking ui.place
    /// for the size of a window or restoring it must never open a save sheet.
    func choosePlace(_ name: PlaceName) {
        guard window?.attachedSheet == nil else { return }
        if project == nil {
            switch name {
            case .plan, .edit:
                guard place.mayLeave() else { return }
                (name == .plan ? welcome.plan : welcome.new).performClick(nil)
                return
            case .color: return
            case .footage, .share: break
            }
        }
        go(to: name)
    }

    func placeAvailable(_ args: JSONValue?) -> Bool {
        guard project == nil else { return true }
        return args?["place"]?.stringValue != "color" && args?["library"] == nil && args?["inspector"] == nil
            && args?["tab"]?.stringValue != "Export"
    }

    func startFromWelcome(_ tool: String, _ args: JSONValue?) -> Bool {
        guard project == nil, tool == "ui.place", let word = args?["place"]?.stringValue,
              let name = PlaceName(rawValue: word) else { return false }
        if !placeAvailable(args) { return true }
        guard name == .plan || name == .edit else { return false }
        choosePlace(name)
        return true
    }
}
