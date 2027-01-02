import EditorCore
import EditorKit
import Foundation
import Posting

/// Everything one editor process runs, wired once: the editor, the media
/// engine, the player, the keymap and the full tool list. The app and the
/// windowless `bombilla` both use it, so they offer exactly the same tools.
@MainActor
public final class EditorRuntime {
    public let editor: Editor
    public let media: MediaContext
    public let player: PlayerController
    /// The tools a key may run (`Keymap.tool`), without those of the app window.
    public let keyTools: Set<String>
    public let keymap: KeymapStore
    public let jobs = JobCenter()
    public let voice = VoiceRecorder()
    public private(set) var tools: [Tool] = []

    public init(settings: UserSettingsStore) {
        editor = Editor(settings: settings, prober: AVMediaProber())
        media = MediaContext(editor: editor)
        player = PlayerController(media: media)
        keymap = KeymapStore(settings: settings)
        EffectCatalog.shared.configure(userFolder: settings.directory.appendingPathComponent("effects", isDirectory: true))
        let shown = Unchecked(player)
        let footage: [Tool] = FootageTools.make(media, jobs: jobs) { () async -> Void in
            await MainActor.run { _ = Task { await shown.value.rebuild() } }
        }
        let base = ToolCatalog.all + MediaTools.make(media) + MediaTools.playerTools(player)
            + jobs.toolsSync() + AnalysisTools.make(media)
            + ColorTools.make(media) + LUTTools.make() + EffectTools.make(media) + ExportTools.make(media, jobs: jobs) + HyperFramesTools.make(media, jobs: jobs)
            + MatteTools.make(media, jobs: jobs) + LayerTools.make(media, jobs: jobs) + FaceTools.make(media, jobs: jobs)
            + MediaTools.voiceTools(media, player: player, recorder: voice) + footage + PostTools.make(settings: settings.directory)
        let names = Set(base.map(\.name))
        // New HyperFrames slices: rebuild the player so it shows them.
        let (m, pl) = (media, Unchecked(player))
        Task { await m.hyperframes.setOnChange { await m.invalidate(); await MainActor.run { Task { await pl.value.rebuild() } } } }
        Task { await m.mattes.setOnChange { await m.invalidate(); await MainActor.run { Task { await pl.value.rebuild() } } } }
        Task { await m.layers.setOnChange { await m.invalidate(); await MainActor.run { Task { await pl.value.rebuild() } } } }
        // Sound made for clips at another speed: the player has them from now on.
        Task { await m.sounds.setOnChange { await MainActor.run { _ = Task<Void, Never> { await pl.value.soundsChanged() } } } }
        Task { await m.followLayers { await MainActor.run { pl.value.currentTime } } }
        keyTools = names
        let withKeys = base + keymap.tools(validTools: { names })
        tools = withKeys + AgentTools.make(tools: withKeys)
    }

    /// Finds a tool by its editor name (`timeline.split`) or MCP name (`timeline_split`).
    public func tool(_ name: String) -> Tool? {
        tools.first { $0.name == name || $0.name.replacingOccurrences(of: ".", with: "_") == name }
    }
}
