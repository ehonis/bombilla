import AVFoundation
import EditorCore
import EditorKit
import Foundation

/// Keeps the composition of the open project up to date. Built lazily and
/// cached per revision and preview mode, so several reads at one revision
/// build once.
public actor MediaContext {
    /// How the preview differs from what tools and export get.
    public struct PreviewMode: Hashable, Sendable {
        /// An HLG project handed over as SDR.
        public var sdr = false

        public init(sdr: Bool = false) {
            self.sdr = sdr
        }

        /// The mode that gives the same picture for a project in `range`, so equal pictures share one build.
        func effective(in range: DynamicRange) -> PreviewMode {
            PreviewMode(sdr: sdr && range == .hlg)
        }
    }

    public let editor: Editor
    public let hyperframes: HyperFramesHost
    public let mattes: MatteStore
    public let layers: LayerHost
    public let faces = FaceFinder()
    private let builder = CompositionBuilder()
    /// Previews that differ build apart: a builder keeps state while it builds, and
    /// the player and a tool may ask for their compositions at once.
    private let previewBuilder = CompositionBuilder()
    private var cached: [PreviewMode: (session: UUID, revision: Int, project: Project, renders: Int, built: BuiltComposition)] = [:]

    public init(editor: Editor) {
        self.editor = editor
        hyperframes = HyperFramesHost(settings: editor.settings)
        mattes = MatteStore(settings: editor.settings)
        layers = LayerHost(settings: editor.settings, trust: editor.trust)
    }

    /// The open project's composition as tools and export see it, or with
    /// `preview` as the player shows it.
    public func composition(preview: PreviewMode = PreviewMode()) async throws -> BuiltComposition {
        let session = try await editor.requireSession()
        let (project, revision) = await (session.project, session.revision)
        let mode = preview.effective(in: project.settings.dynamicRange)
        let renders = await layers.renders
        if let c = cached[mode], c.session == session.instanceID, c.renders == renders {
            if c.revision == revision { return c.built }
            // Only colour sliders or covers moved: same composition, new
            // values in its table. The picture changes without a rebuild or a flash.
            var same = c.project
            (same.looks, same.covers) = (project.looks, project.covers)
            if same == project {
                c.built.setLive(project)
                cached[mode] = (c.session, revision, project, renders, c.built)
                return c.built
            }
        }
        let built = try await (mode == PreviewMode() ? builder : previewBuilder).build(
            project, package: session.url, hyperframes: hyperframes,
            layers: layers, mattes: mattes, matteSettings: editor.settings.current.matte, sdrPreview: mode.sdr)
        cached[mode] = (session.instanceID, revision, project, renders, built)
        return built
    }

    /// The composition with the layers it shows in `during` rendered first, so
    /// a tool never hands out a picture of an older state. A layer that cannot
    /// be rendered is named instead of stopping the rest.
    public func finished(during: @Sendable (BuiltComposition) throws -> TimeRange) async throws -> (built: BuiltComposition, problems: [String]) {
        let built = try await composition()
        let session = try await editor.requireSession()
        let project = await session.project
        guard project.media.contains(where: { $0.layer?.isNative == false }) else { return (built, []) }
        do { try await layers.finish(project, package: session.url, during: try during(built)) } catch let e as EditorError {
            return (try await composition(), [e.message])
        }
        return (try await composition(), [])
    }

    /// Keeps the layers of whatever project is open rendered, after every
    /// change, nearest to the playhead first. Runs until cancelled.
    public nonisolated func followLayers(playhead: @escaping @Sendable () async -> Time) async {
        var project: Task<Void, Never>?
        for await ref in await editor.sessions() {
            project?.cancel()
            guard let session = ref?.session else { await layers.follow(nil, package: nil); continue }
            let layers = layers
            project = Task {
                let changes = await session.changes()
                await layers.follow(await session.project, package: session.url, playhead: await playhead())
                for await _ in changes {
                    // A slider being dragged changes the project many times a second.
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled else { return }
                    await layers.follow(await session.project, package: session.url, playhead: await playhead())
                }
            }
        }
        project?.cancel()
    }

    /// Drops the cached composition, for example after effect plug-ins reload.
    public func invalidate() { cached = [:] }

    public func composition(for project: Project, preview: PreviewMode = PreviewMode()) async throws -> BuiltComposition {
        let mode = preview.effective(in: project.settings.dynamicRange)
        return try await (mode == PreviewMode() ? builder : previewBuilder).build(
            project, package: await editor.session?.url, hyperframes: hyperframes,
            layers: layers, mattes: mattes, matteSettings: editor.settings.current.matte, sdrPreview: mode.sdr)
    }
}
