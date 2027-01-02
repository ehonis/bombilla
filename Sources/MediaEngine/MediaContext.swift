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

        /// Small previews of footage, where there are any, even with the originals here.
        public var small = false

        /// Without the clips whose files are nowhere, so the rest can be seen.
        public var partial = false

        /// For the player alone, also where the picture is the same. What is held or
        /// dragged goes into the table of its composition (`previewLive`), and no saved
        /// still and no agent's frame may read that one.
        public var player = false

        public init(sdr: Bool = false, small: Bool = false, partial: Bool = false, player: Bool = false) {
            (self.sdr, self.small, self.partial, self.player) = (sdr, small, partial, player)
        }

        /// The mode that gives the same picture for a project in `range`, so equal pictures share one build.
        func effective(in range: DynamicRange) -> PreviewMode {
            PreviewMode(sdr: sdr && range == .hlg, small: small, partial: partial, player: player)
        }
    }

    public let editor: Editor
    public let hyperframes: HyperFramesHost
    public let mattes: MatteStore
    public let layers: LayerHost
    public nonisolated let sounds: StretchedSounds
    public let faces = FaceFinder()
    private let builder = CompositionBuilder()
    /// Previews that differ build apart: a builder keeps state while it builds, and
    /// the player and a tool may ask for their compositions at once.
    private let previewBuilder = CompositionBuilder()
    /// What waits for the sound of sped clips builds apart too, or the player
    /// would show an edit only when an export has all of its sound.
    private let waitingBuilder = CompositionBuilder()
    private var cached: [PreviewMode: (session: UUID, revision: Int, project: Project, files: [String], renders: Int, sounds: Int, built: BuiltComposition)] = [:]
    /// Closed projects: one still being built when it closed is not kept either.
    private var closed: Set<UUID> = []

    public init(editor: Editor) {
        self.editor = editor
        hyperframes = HyperFramesHost(settings: editor.settings)
        mattes = MatteStore(settings: editor.settings)
        layers = LayerHost(settings: editor.settings, trust: editor.trust)
        sounds = StretchedSounds(settings: editor.settings)
    }

    /// The open project's composition as tools and export see it, or with
    /// `preview` as the player shows it. Clips at another speed are silent
    /// until their sound is made; `sound: .exact` waits for it.
    public func composition(preview: PreviewMode = PreviewMode(), sound: StretchedSounds.Need = .ready) async throws -> BuiltComposition {
        let session = try await editor.requireSession()
        let (project, revision) = await (session.project, session.revision)
        let mode = preview.effective(in: project.settings.dynamicRange)
        let renders = await layers.renders, changes = await sounds.changes
        // Which files are read: a card may have been pulled out, a preview made.
        // And whether they are still the same: one may have been replaced where it was.
        let files = project.here(package: session.url, small: mode.small).media.map { a in
            a.isHyperFrames || a.layer != nil ? a.path : a.path + "|" + (FileStamp(a.path)?.text ?? "")
        }
        if let c = cached[mode], c.session == session.instanceID, c.renders == renders, c.files == files,
           // Files of the cache can go at any time.
           c.built.sounds.isWhole, !c.built.sounds.pending || sound != .exact && c.sounds == changes {
            if c.revision == revision { return c.built }
            // Only colors or covers changed: same composition, new
            // values in its table. The picture changes without a rebuild or a flash.
            if c.project.differsOnlyLive(from: project) {
                c.built.setLive(project)
                cached[mode] = (c.session, revision, project, files, renders, changes, c.built)
                return c.built
            }
        }
        let built = try await builder(mode, sound).build(
            mode.partial ? project.withoutMissing(package: session.url) : project, package: session.url, hyperframes: hyperframes,
            layers: layers, mattes: mattes, sounds: sounds, sound: sound, matteSettings: editor.settings.current.matte, sdrPreview: mode.sdr, small: mode.small)
        if closed.contains(session.instanceID) { return built }
        // One that waited may be behind what the player has by now.
        if let c = cached[mode], c.session == session.instanceID, c.revision > revision { return built }
        cached[mode] = (session.instanceID, revision, project, files, renders, changes, built)
        return built
    }

    private func builder(_ mode: PreviewMode, _ sound: StretchedSounds.Need) -> CompositionBuilder {
        sound == .exact ? waitingBuilder : mode == PreviewMode() ? builder : previewBuilder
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
        var last: UUID?
        for await ref in await editor.sessions() {
            project?.cancel()
            // Also where nothing plays, and only tools ask for the composition.
            if let last, last != ref?.session.instanceID { await close(last) }
            last = ref?.session.instanceID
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

    /// Drops what it kept for a project that is not open any more, and with it
    /// the sounds still to be made.
    func close(_ session: UUID) {
        closed.insert(session)
        cached = cached.filter { $0.value.session != session }
    }

    /// Closes the files it keeps open between builds.
    public func letGo() async {
        cached = [:]
        await builder.letGo()
        await previewBuilder.letGo()
        await waitingBuilder.letGo()
        await sounds.letGo()
    }

    /// The composition of a project that need not be the open one. With
    /// `preview` only its pictures are wanted, so no sound is made for it.
    public func composition(for project: Project, preview: PreviewMode? = nil, sound: StretchedSounds.Need? = nil) async throws -> BuiltComposition {
        let mode = (preview ?? PreviewMode()).effective(in: project.settings.dynamicRange)
        let sound = sound ?? (preview == nil ? .exact : .pictures)
        return try await builder(mode, sound).build(
            project, package: await editor.session?.url, hyperframes: hyperframes,
            layers: layers, mattes: mattes, sounds: sounds, sound: sound,
            matteSettings: editor.settings.current.matte, sdrPreview: mode.sdr, small: mode.small)
    }
}
