/// A grade belongs to the look. Resetting it leaves the name, assignments,
/// bypass switch and camera input alone.
public struct ResetLook: EditorCommand {
    public enum Tab: String, CaseIterable, Codable, Sendable {
        case adjust = "Adjust", white = "White", hsl = "HSL", style = "Style", film = "Film", curves = "Curves"
    }

    public static let name = "look.reset"
    public static let spec = CommandSpec(short: "reset grade", badge: "Grade",
        "Clear the grade on every clip using this look. Keeps its name, enabled state and assignments.", [
            Parameter("id", .id, "Look id", required: true),
            Parameter("tab", .oneOf(Tab.allCases.map(\.rawValue)), "Clear just this tab. HSL includes picked colors, Curves includes the LUT. Omit to reset the whole grade."),
        ])

    public var id: EntityID
    public var tab: Tab?

    public init(id: EntityID, tab: Tab? = nil) {
        self.id = id
        self.tab = tab
    }

    public func apply(to p: inout Project) throws {
        let i = try p.lookIndex(id)
        p.looks[i] = p.looks[i].resetting(tab)
    }
}

extension Look {
    /// The panel uses the same operation to decide where to show a dot.
    public func resetting(_ tab: ResetLook.Tab?) -> Look {
        guard let tab else {
            var clear = Look(id: id, name: name)
            clear.enabled = enabled
            return clear
        }
        var l = self
        let group = tab == .white ? "White Balance" : tab.rawValue
        for s in Self.sliders where s.tab == group { l[slider: s.name] = Self.start(s.name) }
        switch tab {
        case .hsl: l.hsl = [:]; l.picked = []
        case .film: l.glowTint = Self.neutral.glowTint
        case .curves: l.curves = [:]; l.lut = nil
        default: break
        }
        return l
    }
}
