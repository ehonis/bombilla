import EditorKit
import Foundation

/// How the window was left, kept in the settings folder beside the settings:
/// a run with a `BOMBILLA_HOME` of its own has a memory of its own too.
struct WindowMemory: Codable, Equatable {
    /// Frame of the window, as [x, y, width, height].
    var frame: [Double]?
    var place: PlaceName?
    /// The part in front in each place; the Edit place has two.
    var tabs: [String: String] = [:]
    var hidesLibrary = false, hidesInspector = false
    /// Set by dragging a pane's edge; nil follows the film's shape.
    var library: Double?, inspector: Double?, timeline: Double?
    /// The panes beside the picture in Color and in Share › Export.
    var color: Double?, export: Double?
    var exportFolder: String?, exportPreset: String?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frame = try? c.decodeIfPresent([Double].self, forKey: .frame)
        // A place of a newer version is no reason to forget the rest.
        place = try? c.decodeIfPresent(PlaceName.self, forKey: .place)
        tabs = (try? c.decodeIfPresent([String: String].self, forKey: .tabs)) ?? [:]
        hidesLibrary = (try? c.decodeIfPresent(Bool.self, forKey: .hidesLibrary)) ?? false
        hidesInspector = (try? c.decodeIfPresent(Bool.self, forKey: .hidesInspector)) ?? false
        library = try? c.decodeIfPresent(Double.self, forKey: .library)
        inspector = try? c.decodeIfPresent(Double.self, forKey: .inspector)
        timeline = try? c.decodeIfPresent(Double.self, forKey: .timeline)
        color = try? c.decodeIfPresent(Double.self, forKey: .color)
        export = try? c.decodeIfPresent(Double.self, forKey: .export)
        exportFolder = try? c.decodeIfPresent(String.self, forKey: .exportFolder)
        exportPreset = try? c.decodeIfPresent(String.self, forKey: .exportPreset)
    }

    private static func file(_ s: UserSettingsStore) -> URL { s.directory.appendingPathComponent("window.json") }

    static func read(_ s: UserSettingsStore) -> WindowMemory {
        (try? Data(contentsOf: file(s))).flatMap { try? JSONDecoder().decode(WindowMemory.self, from: $0) } ?? WindowMemory()
    }

    func write(_ s: UserSettingsStore) {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(self).write(to: Self.file(s), options: .atomic)
    }
}
