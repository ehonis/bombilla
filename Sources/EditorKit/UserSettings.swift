import EditorCore
import Foundation

/// Settings that belong to the user, not to a project. Stored outside the
/// repository and outside projects, in
/// `~/Library/Application Support/Bombilla/settings.json`, or under
/// `$BOMBILLA_HOME` when that is set (tests use it).
public struct UserSettings: Codable, Equatable, Sendable {
    public struct MCP: Codable, Equatable, Sendable {
        public var port: Int
        /// Bearer token for the HTTP transport. Never returned by `settings.get`.
        public var token: String
    }

    /// Rules for automatic cutting and voice level. Values from the current
    /// production flow.
    public struct CutRules: Codable, Equatable, Sendable {
        public var talkingHeadSpeed: Double = 1.22
        public var silence = SilenceRules()
        public var joinFade: Double = 0.05
        public var voiceLoudnessLUFS: Double = -16
        public var voicePeakCeilingDB: Double = -1

        public init() {}

        // Older settings files lack some keys; missing ones take the defaults.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = CutRules()
            talkingHeadSpeed = try c.decodeIfPresent(Double.self, forKey: .talkingHeadSpeed) ?? d.talkingHeadSpeed
            silence = try c.decodeIfPresent(SilenceRules.self, forKey: .silence) ?? d.silence
            joinFade = try c.decodeIfPresent(Double.self, forKey: .joinFade) ?? d.joinFade
            voiceLoudnessLUFS = try c.decodeIfPresent(Double.self, forKey: .voiceLoudnessLUFS) ?? d.voiceLoudnessLUFS
            voicePeakCeilingDB = try c.decodeIfPresent(Double.self, forKey: .voicePeakCeilingDB) ?? d.voicePeakCeilingDB
        }
    }

    /// How HyperFrames compositions are rendered (section 11 of the architecture).
    public struct HyperFramesSettings: Codable, Equatable, Sendable {
        /// The HyperFrames command line, as program and arguments. The
        /// default runs the published package through npx; a machine can
        /// point it at its own wrapper that pins a version.
        public var command: [String] = ["npx", "--yes", "hyperframes"]
        /// Length of one rendered slice. A fix re-renders the slices it touches.
        public var sliceSeconds: Double = 5
        /// Slices rendered at once (each a Chrome of its own).
        public var parallelSlices: Int = 3
        /// HyperFrames render quality: draft, looks, standard or high.
        public var quality = "high"
        /// Quality of the cached slices (HEVC with alpha), 0 to 1.
        public var sliceQuality: Double = 0.9
        /// A slice whose render fails is tried again this many times.
        public var retries = 2
        /// The hyperframes skill's color picker page (its colour_picker.html).
        /// The Accent tab opens this file itself every time it loads, so the
        /// editor always shows the skill's current picker; empty shows the
        /// built-in panel instead.
        public var pickerPage = ""
        public var hasCommand: Bool { command.first?.isEmpty == false }

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = HyperFramesSettings()
            command = try c.decodeIfPresent([String].self, forKey: .command) ?? d.command
            sliceSeconds = try c.decodeIfPresent(Double.self, forKey: .sliceSeconds) ?? d.sliceSeconds
            parallelSlices = try c.decodeIfPresent(Int.self, forKey: .parallelSlices) ?? d.parallelSlices
            quality = try c.decodeIfPresent(String.self, forKey: .quality) ?? d.quality
            sliceQuality = try c.decodeIfPresent(Double.self, forKey: .sliceQuality) ?? d.sliceQuality
            retries = try c.decodeIfPresent(Int.self, forKey: .retries) ?? d.retries
            pickerPage = try c.decodeIfPresent(String.self, forKey: .pickerPage) ?? d.pickerPage
        }
    }

    /// How layers made by code are rendered.
    public struct LayerSettings: Codable, Equatable, Sendable {
        /// Length of one rendered piece of a web layer.
        public var chunkSeconds: Double = 2
        /// Pieces and programs that render at once.
        public var parallel = 2
        /// Quality of the rendered pieces (HEVC with alpha), 0 to 1.
        public var quality: Double = 0.9
        /// A program that takes longer than this is stopped.
        public var timeoutSeconds: Double = 1800
        /// Renders older than the newest are kept up to this size for each
        /// project, so undo and other versions show at once.
        public var cacheGB: Double = 8

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self), d = LayerSettings()
            chunkSeconds = try c.decodeIfPresent(Double.self, forKey: .chunkSeconds) ?? d.chunkSeconds
            parallel = try c.decodeIfPresent(Int.self, forKey: .parallel) ?? d.parallel
            quality = try c.decodeIfPresent(Double.self, forKey: .quality) ?? d.quality
            timeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
            cacheGB = try c.decodeIfPresent(Double.self, forKey: .cacheGB) ?? d.cacheGB
        }
    }

    /// Bytes in a cache limit, whatever number was saved: one too large for an
    /// Int crashed, and one below nothing is nothing.
    public static func cacheBytes(_ gigabytes: Double) -> Int { gigabytes > 0 ? Int(min(gigabytes, 1e6) * 1e9) : 0 }

    /// The sound made for clips at another speed.
    public struct SoundSettings: Codable, Equatable, Sendable {
        /// Kept up to this size for all projects together; what the open film plays always stays.
        public var cacheGB: Double = 4

        public init() {}

        public init(from decoder: Decoder) throws {
            cacheGB = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Double.self, forKey: .cacheGB) ?? SoundSettings().cacheGB
        }
    }

    /// How person mattes are made and drawn (architecture section 11).
    public struct MatteSettings: Codable, Equatable, Sendable {
        /// Vision person segmentation quality: fast, balanced or accurate.
        public var quality = "accurate"
        /// Longest side of a stored matte, in pixels.
        public var maxSize = 1920
        /// Source seconds per cached chunk.
        public var chunkSeconds: Double = 5
        /// Chunks made at once.
        public var parallelChunks = 2
        /// Closing in time: a body part missing for up to this long on both
        /// sides of a frame is filled back in.
        public var closeSeconds: Double = 0.167
        /// The wide matte also covers where the person was this long before
        /// and after, so a fast hand is never cut off.
        public var growSeconds: Double = 0.034
        /// Quality of the stored matte video, 0 to 1.
        public var fileQuality: Double = 0.9
        /// What sits behind the person is cut this many output pixels inside
        /// the tight matte, softened over `cutSoftness` pixels.
        public var cutInset: Double = 1
        public var cutSoftness: Double = 1
        /// Which matte cuts what sits behind the person: tight (the person's
        /// outline) or wide (also covers fast, blurred
        /// hands, at the cost of a thin rim of room round them).
        public var cutWith = "tight"
        /// Vision masks only: what moves fast right next to the body (a
        /// blurred hand, fingertips) is added back. A pixel moves when its
        /// brightness (0-255) differs from both neighboring frames by more
        /// than `motionThreshold`; it is added when connected to the body and
        /// at most `motionReach` matte pixels from it.
        public var motionFill = true
        public var motionThreshold: Double = 16
        public var motionReach: Double = 48
        /// Vision runs at most this many times a second of footage (0: every
        /// frame); frames between get the union of the masks either side.
        /// Vision is the slow part, so 60 fps footage makes its matte about
        /// twice as fast at 30.
        public var visionFps: Double = 30
        /// The edge drawn round the person in a composition's EDGE windows.
        public var edge = EdgeSettings()
        /// The shadow a depth composition's elements cast on the wall.
        public var shadow = ShadowSettings()

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = MatteSettings()
            quality = try c.decodeIfPresent(String.self, forKey: .quality) ?? d.quality
            maxSize = try c.decodeIfPresent(Int.self, forKey: .maxSize) ?? d.maxSize
            chunkSeconds = try c.decodeIfPresent(Double.self, forKey: .chunkSeconds) ?? d.chunkSeconds
            parallelChunks = try c.decodeIfPresent(Int.self, forKey: .parallelChunks) ?? d.parallelChunks
            closeSeconds = try c.decodeIfPresent(Double.self, forKey: .closeSeconds) ?? d.closeSeconds
            growSeconds = try c.decodeIfPresent(Double.self, forKey: .growSeconds) ?? d.growSeconds
            fileQuality = try c.decodeIfPresent(Double.self, forKey: .fileQuality) ?? d.fileQuality
            cutInset = try c.decodeIfPresent(Double.self, forKey: .cutInset) ?? d.cutInset
            cutSoftness = try c.decodeIfPresent(Double.self, forKey: .cutSoftness) ?? d.cutSoftness
            cutWith = try c.decodeIfPresent(String.self, forKey: .cutWith) ?? d.cutWith
            motionFill = try c.decodeIfPresent(Bool.self, forKey: .motionFill) ?? d.motionFill
            motionThreshold = try c.decodeIfPresent(Double.self, forKey: .motionThreshold) ?? d.motionThreshold
            motionReach = try c.decodeIfPresent(Double.self, forKey: .motionReach) ?? d.motionReach
            visionFps = try c.decodeIfPresent(Double.self, forKey: .visionFps) ?? d.visionFps
            edge = try c.decodeIfPresent(EdgeSettings.self, forKey: .edge) ?? d.edge
            shadow = try c.decodeIfPresent(ShadowSettings.self, forKey: .shadow) ?? d.shadow
        }
    }

    /// The lit outline of the person: it fills the band between the tight
    /// and the wide matte, grown outward. Radii are in pixels of a frame
    /// `referenceWidth` wide and scale with the output.
    public struct EdgeSettings: Codable, Equatable, Sendable {
        public var color = "#FFFFFF"
        public var referenceWidth: Double = 1080
        /// The band grows to `peakRadius` in `riseSeconds`, then settles to
        /// `restRadius` over `settleSeconds`.
        public var peakRadius: Double = 20
        public var restRadius: Double = 12
        public var riseSeconds: Double = 0.07
        public var settleSeconds: Double = 0.12
        /// Fade at the end of a window.
        public var fadeOutSeconds: Double = 0.0833
        /// Strength per frame after the edge comes on, at `blinkFps`; 1 after the list ends.
        public var blink: [Double] = [1, 1, 1, 0.25, 1, 1, 0.25, 1, 1, 1, 1, 1]
        public var blinkFps: Double = 60
        /// Softness of the matte edges, in pixels.
        public var softness: Double = 1.1
        /// Full strength from the top down to this fraction of the height,
        /// fading to nothing at `profileZeroAt`.
        public var profileFullTo: Double = 0.8125
        public var profileZeroAt: Double = 1

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = EdgeSettings()
            color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
            referenceWidth = try c.decodeIfPresent(Double.self, forKey: .referenceWidth) ?? d.referenceWidth
            peakRadius = try c.decodeIfPresent(Double.self, forKey: .peakRadius) ?? d.peakRadius
            restRadius = try c.decodeIfPresent(Double.self, forKey: .restRadius) ?? d.restRadius
            riseSeconds = try c.decodeIfPresent(Double.self, forKey: .riseSeconds) ?? d.riseSeconds
            settleSeconds = try c.decodeIfPresent(Double.self, forKey: .settleSeconds) ?? d.settleSeconds
            fadeOutSeconds = try c.decodeIfPresent(Double.self, forKey: .fadeOutSeconds) ?? d.fadeOutSeconds
            blink = try c.decodeIfPresent([Double].self, forKey: .blink) ?? d.blink
            blinkFps = try c.decodeIfPresent(Double.self, forKey: .blinkFps) ?? d.blinkFps
            softness = try c.decodeIfPresent(Double.self, forKey: .softness) ?? d.softness
            profileFullTo = try c.decodeIfPresent(Double.self, forKey: .profileFullTo) ?? d.profileFullTo
            profileZeroAt = try c.decodeIfPresent(Double.self, forKey: .profileZeroAt) ?? d.profileZeroAt
        }
    }

    /// Voice-over recording (audio.record).
    public struct VoiceSettings: Codable, Equatable, Sendable {
        public var sampleRate: Double = 48_000
        public var channels = 1
        public var bitrateKbps = 192

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = VoiceSettings()
            sampleRate = try c.decodeIfPresent(Double.self, forKey: .sampleRate) ?? d.sampleRate
            channels = try c.decodeIfPresent(Int.self, forKey: .channels) ?? d.channels
            bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? d.bitrateKbps
        }
    }

    /// The shadow the elements of a depth composition cast on the wall
    /// behind the person, never on the person, so they sit in the room.
    /// Distances are in pixels of a frame `edge.referenceWidth` wide.
    public struct ShadowSettings: Codable, Equatable, Sendable {
        public var enabled = true
        public var color = "#000000"
        /// Darkness at the shadow's core, 0 to 1. Kept light.
        public var opacity: Double = 0.18
        /// Where it falls from the element: right and down are positive.
        public var offsetX: Double = 10
        public var offsetY: Double = 16
        /// Blur radius.
        public var blur: Double = 28
        /// Which elements cast it: back (between the person and the wall),
        /// front, or both.
        public var from = "both"

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = ShadowSettings()
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
            color = try c.decodeIfPresent(String.self, forKey: .color) ?? d.color
            opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
            offsetX = try c.decodeIfPresent(Double.self, forKey: .offsetX) ?? d.offsetX
            offsetY = try c.decodeIfPresent(Double.self, forKey: .offsetY) ?? d.offsetY
            blur = try c.decodeIfPresent(Double.self, forKey: .blur) ?? d.blur
            from = try c.decodeIfPresent(String.self, forKey: .from) ?? d.from
        }
    }

    /// How the player shows the picture. Export is never affected.
    public struct PreviewSettings: Codable, Equatable, Sendable {
        public enum Range: String, Codable, CaseIterable, Sendable {
            /// The project's range when the timeline has HDR footage and the
            /// display has HDR; otherwise SDR, where raw footage looks as it does elsewhere.
            case auto
            /// Always the project's range.
            case project
            /// Always SDR.
            case sdr
        }

        public var dynamicRange = Range.auto

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            dynamicRange = try c.decodeIfPresent(Range.self, forKey: .dynamicRange) ?? PreviewSettings().dynamicRange
        }

        /// Whether an HLG project plays as SDR. `displayHDR` is nil when no display is known.
        ///
        /// SDR footage sent to the screen as HLG is brighter or darker than
        /// the same file in a player, and changes with the display's
        /// headroom (measured).
        public func showsSDR(displayHDR: Bool?, hdrFootage: Bool) -> Bool {
            switch dynamicRange {
            case .auto: displayHDR == false || !hdrFootage
            case .project: false
            case .sdr: true
            }
        }
    }

    /// How dragging on the timeline behaves. The buttons on the timeline's bar set these.
    public struct TimelineSettings: Codable, Equatable, Sendable {
        /// What a dropped clip does with the ones already there: makeRoom or
        /// overwrite. Holding ⌘ does the other one for a drag.
        public var landing = Landing.Mode.makeRoom
        /// Dragged clips and edges catch on edges, markers and the playhead.
        public var snapping = true
        public var followPlayhead = true
        /// Titles, sounds and markers go with the shot they lie on when the
        /// person moves it. An agent asks for it with `follow`.
        public var follow = true
        /// How tall a track is drawn, by its id, where the person changed it.
        public var heights: [String: Double] = [:]

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self), d = TimelineSettings()
            landing = try c.decodeIfPresent(Landing.Mode.self, forKey: .landing) ?? d.landing
            followPlayhead = try c.decodeIfPresent(Bool.self, forKey: .followPlayhead) ?? d.followPlayhead
            follow = try c.decodeIfPresent(Bool.self, forKey: .follow) ?? d.follow
            snapping = try c.decodeIfPresent(Bool.self, forKey: .snapping) ?? d.snapping
            heights = try c.decodeIfPresent([String: Double].self, forKey: .heights) ?? d.heights
        }
    }

    /// Small previews of footage, for when the originals are elsewhere.
    public struct FootageSettings: Codable, Equatable, Sendable {
        /// Longest side of a preview in pixels.
        public var previewSize = 1280
        public var previewMbps: Double = 5
        /// Previews made at once.
        public var parallel = 2
        /// Play previews even where the originals are here. Export never does.
        public var playPreviews = false

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = FootageSettings()
            previewSize = try c.decodeIfPresent(Int.self, forKey: .previewSize) ?? d.previewSize
            previewMbps = try c.decodeIfPresent(Double.self, forKey: .previewMbps) ?? d.previewMbps
            parallel = try c.decodeIfPresent(Int.self, forKey: .parallel) ?? d.parallel
            playPreviews = try c.decodeIfPresent(Bool.self, forKey: .playPreviews) ?? d.playPreviews
        }
    }

    /// Another Mac with Bombilla on it, reached with ssh: it reads footage
    /// that stays there and exports with its originals.
    public struct OtherMac: Codable, Equatable, Sendable {
        /// What ssh is given: a name from ~/.ssh/config or user@host.
        public var ssh: String
        /// Bombilla's command line there.
        public var tool: String
        /// Folders there to look in for footage a project names by another path.
        public var footage: [String]

        public static let installedTool = "/Applications/Bombilla.app/Contents/Helpers/bombilla"

        public init(ssh: String, tool: String = installedTool, footage: [String] = []) {
            (self.ssh, self.tool, self.footage) = (ssh, tool, footage)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ssh = try c.decode(String.self, forKey: .ssh)
            tool = try c.decodeIfPresent(String.self, forKey: .tool) ?? Self.installedTool
            footage = try c.decodeIfPresent([String].self, forKey: .footage) ?? []
        }
    }

    public struct PlanTemplate: Codable, Equatable, Sendable {
        public var name: String
        public var shots: [String]
    }

    public var planTemplates: [PlanTemplate] = [
        .init(name: "Three beats", shots: ["Opening", "Turn", "Ending"]),
        .init(name: "A sequence", shots: ["Establish", "Detail", "Action", "Reaction", "Reveal"]),
        .init(name: "An interview", shots: ["Introduction", "Question", "Answer", "Cutaway", "Follow-up", "Closing"]),
    ]
    public var planShotTypes = ["Wide", "Medium", "Close-up", "Detail", "Over the shoulder", "Overhead", "Point of view", "Talking to camera", "B-roll"]
    public var mcp: MCP
    public var undoDepth: Int
    public var recentProjects: [String]
    public var projectPresets: [String: ProjectSettings]
    public var cutRules: CutRules
    public var exportPresets: [String: ExportPreset]
    public var export: ExportOptions
    public var hyperframes: HyperFramesSettings
    public var matte: MatteSettings
    public var layers = LayerSettings()
    public var sound = SoundSettings()
    public var voice = VoiceSettings()
    public var preview = PreviewSettings()
    public var footage = FootageSettings()
    public var timeline = TimelineSettings()
    /// By the name used for them in tools and menus.
    public var macs: [String: OtherMac] = [:]
    /// The inspector sections someone opened or folded, by name; the others are as they come.
    public var openSections: [String: Bool] = [:]

    public init(mcp: MCP, undoDepth: Int, recentProjects: [String], projectPresets: [String: ProjectSettings],
                cutRules: CutRules,
                exportPresets: [String: ExportPreset] = ExportPreset.shipped, export: ExportOptions = ExportOptions(),
                hyperframes: HyperFramesSettings = HyperFramesSettings(), matte: MatteSettings = MatteSettings()) {
        self.mcp = mcp
        self.undoDepth = undoDepth
        self.recentProjects = recentProjects
        self.projectPresets = projectPresets
        self.cutRules = cutRules
        self.exportPresets = exportPresets
        self.export = export
        self.hyperframes = hyperframes
        self.matte = matte
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = UserSettings.defaults()
        mcp = try c.decodeIfPresent(MCP.self, forKey: .mcp) ?? d.mcp
        undoDepth = try c.decodeIfPresent(Int.self, forKey: .undoDepth) ?? d.undoDepth
        recentProjects = try c.decodeIfPresent([String].self, forKey: .recentProjects) ?? []
        projectPresets = try c.decodeIfPresent([String: ProjectSettings].self, forKey: .projectPresets) ?? d.projectPresets
        planTemplates = try c.decodeIfPresent([PlanTemplate].self, forKey: .planTemplates) ?? d.planTemplates
        planShotTypes = try c.decodeIfPresent([String].self, forKey: .planShotTypes) ?? d.planShotTypes
        cutRules = try c.decodeIfPresent(CutRules.self, forKey: .cutRules) ?? d.cutRules
        exportPresets = try c.decodeIfPresent([String: ExportPreset].self, forKey: .exportPresets) ?? d.exportPresets
        // Came later than many settings files, and posting asks for it.
        if exportPresets["social"] == nil { exportPresets["social"] = d.exportPresets["social"] }
        export = try c.decodeIfPresent(ExportOptions.self, forKey: .export) ?? d.export
        hyperframes = try c.decodeIfPresent(HyperFramesSettings.self, forKey: .hyperframes) ?? d.hyperframes
        matte = try c.decodeIfPresent(MatteSettings.self, forKey: .matte) ?? d.matte
        layers = try c.decodeIfPresent(LayerSettings.self, forKey: .layers) ?? d.layers
        sound = try c.decodeIfPresent(SoundSettings.self, forKey: .sound) ?? d.sound
        voice = try c.decodeIfPresent(VoiceSettings.self, forKey: .voice) ?? d.voice
        preview = try c.decodeIfPresent(PreviewSettings.self, forKey: .preview) ?? d.preview
        footage = try c.decodeIfPresent(FootageSettings.self, forKey: .footage) ?? d.footage
        timeline = try c.decodeIfPresent(TimelineSettings.self, forKey: .timeline) ?? d.timeline
        macs = try c.decodeIfPresent([String: OtherMac].self, forKey: .macs) ?? [:]
        openSections = try c.decodeIfPresent([String: Bool].self, forKey: .openSections) ?? [:]
    }

    public static func defaults() -> UserSettings {
        UserSettings(
            mcp: MCP(port: 19777, token: randomToken()),
            undoDepth: 500,
            recentProjects: [],
            projectPresets: [
                "reel": ProjectSettings(width: 1440, height: 2560, frameRate: .fps60, dynamicRange: .hlg),
                "youtube": ProjectSettings(width: 3840, height: 2160, frameRate: .fps60, dynamicRange: .sdr),
                "lesson": ProjectSettings(width: 1920, height: 1080, frameRate: .fps30, dynamicRange: .sdr),
            ],
            cutRules: CutRules())
    }

    static func randomToken() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }
}

/// Loads and saves user settings. The file is created on first use with
/// owner-only permissions, because it holds the MCP token.
public final class UserSettingsStore: @unchecked Sendable {
    public let directory: URL
    public var fileURL: URL { directory.appendingPathComponent("settings.json") }
    private let lock = NSLock()
    private var cached: UserSettings
    private var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]

    public init(directory: URL? = nil) throws {
        let dir = directory ?? Self.defaultDirectory()
        self.directory = dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("settings.json")
        if let data = try? Data(contentsOf: url) {
            cached = try JSONDecoder().decode(UserSettings.self, from: data)
        } else {
            cached = .defaults()
            try Self.write(cached, to: url)
        }
    }

    public static func defaultDirectory() -> URL {
        if let home = ProcessInfo.processInfo.environment["BOMBILLA_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return usualDirectory
    }

    /// Where the settings are when `$BOMBILLA_HOME` does not move them.
    public static var usualDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bombilla", isDirectory: true)
    }

    public var current: UserSettings {
        lock.lock(); defer { lock.unlock() }
        return cached
    }

    public func update(_ change: (inout UserSettings) throws -> Void) throws {
        let told = try lock.withLock {
            var s = cached
            try change(&s)
            try Self.write(s, to: fileURL)
            defer { cached = s }
            return s == cached ? [] : Array(watchers.values)
        }
        for c in told { c.yield() }
    }

    /// Yields whenever a setting changed, by the person or by an agent.
    public func changes() -> AsyncStream<Void> {
        let id = UUID(), (stream, c) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        lock.withLock { watchers[id] = c }
        c.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock { watchers[id] = nil }
        }
        return stream
    }

    /// Settings as JSON without the token.
    public func publicJSON() throws -> JSONValue {
        var v = try JSONValue(encoding: current)
        if case .object(var o) = v, case .object(var mcp) = o["mcp"] ?? .null {
            mcp.removeValue(forKey: "token")
            o["mcp"] = .object(mcp)
            v = .object(o)
        }
        return v
    }

    /// Sets one value by dotted key, for example `cutRules.minPause`. Only keys
    /// that already exist can be set, and the value must be what `kinds` says.
    public func set(key: String, value: JSONValue) throws {
        let parts = key.split(separator: ".").map(String.init)
        guard !parts.isEmpty, parts != ["mcp", "token"] else {
            throw EditorError.invalid("\(key) cannot be set here", parameter: "key")
        }
        let path = parts.joined(separator: ".")
        try update { s in
            let old = try JSONValue(encoding: s), before = Self.leaves(old)
            var value = value
            if parts == ["mcp"], case .object(var mcp) = value {
                guard mcp["token"] == nil else { throw EditorError.invalid("mcp.token cannot be set here", parameter: "value") }
                mcp["token"] = .string(s.mcp.token)
                value = .object(mcp)
            }
            let tree = try Self.replacing(old, at: parts[...], with: value, key: path, allowNewKey: parts.first == "projectPresets")
            // Only what changes, also inside an object: another value may be from a hand-edited file.
            let changed = Self.leaves(tree).filter { before[$0.key] != $0.value }.sorted { $0.key < $1.key }
            func check(_ kinds: [String: SettingKind], _ paths: (String) -> Bool = { _ in true }) throws {
                for (at, v) in changed where paths(at) {
                    if let why = kinds[at]?.refusal(v) { throw EditorError.invalid("\(at): \(why.prefix(1).lowercased() + why.dropFirst())", parameter: "value") }
                }
            }
            let known = s.kinds()
            try check(known)
            do {
                s = try tree.decode(UserSettings.self)
            } catch let e as DecodingError {
                throw EditorError.invalid("invalid value for \(path): \(describe(e))", parameter: "value")
            }
            // A new preset, or a value that was left out before, has its kind only now.
            try check(s.kinds()) { known[$0] == nil }
        }
    }

    /// Every value by its dotted key.
    private static func leaves(_ v: JSONValue, _ path: String = "") -> [String: JSONValue] {
        guard case .object(let o) = v, !o.isEmpty else { return [path: v] }
        return o.reduce(into: [:]) { out, e in out.merge(leaves(e.value, path.isEmpty ? e.key : "\(path).\(e.key)")) { a, _ in a } }
    }

    private static func replacing(_ node: JSONValue, at path: ArraySlice<String>, with value: JSONValue,
                                  key: String, allowNewKey: Bool) throws -> JSONValue {
        guard let head = path.first else { return value }
        guard case .object(var o) = node else { throw EditorError.invalid("\(key) is not a settings key", parameter: "key") }
        if o[head] == nil && !(allowNewKey && path.count == 1) {
            throw EditorError.invalid("\(key) is not a settings key", parameter: "key")
        }
        o[head] = try replacing(o[head] ?? .object([:]), at: path.dropFirst(), with: value, key: key, allowNewKey: allowNewKey)
        return .object(o)
    }

    private static func write(_ s: UserSettings, to url: URL) throws {
        try JSON.prettyEncoder.encode(s).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
