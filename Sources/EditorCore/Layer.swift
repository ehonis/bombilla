import Foundation

/// A value of a layer parameter, plain JSON in files and tools.
public enum ParamValue: Codable, Equatable, Sendable {
    case text(String), number(Double), flag(Bool)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .flag(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .text(s) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "a parameter value is a text, a number, or true or false") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .flag(let b): try c.encode(b)
        }
    }

    public var string: String? { if case .text(let s) = self { s } else { nil } }
    public var double: Double? { if case .number(let n) = self { n } else { nil } }
    public var bool: Bool? { if case .flag(let b) = self { b } else { nil } }
}

/// One control of a layer: what the inspector shows and the code reads.
public struct LayerParam: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case text, number, color
        /// Seconds from the start of the layer. Can follow a marker.
        case time
        case choice
        /// A file of the layer, by its path in the layer.
        case file
        case toggle
    }

    public var name: String
    public var kind: Kind
    public var value: ParamValue
    /// What the inspector writes next to the control; default the name.
    public var label: String?
    public var min: Double?
    public var max: Double?
    public var choices: [String]?
    /// For a time: the marker it follows.
    public var marker: EntityID?

    public init(_ name: String, _ kind: Kind, _ value: ParamValue, label: String? = nil, min: Double? = nil, max: Double? = nil,
                choices: [String]? = nil) {
        self.name = name
        self.kind = kind
        self.value = value
        self.label = label
        self.min = min
        self.max = max
        self.choices = choices
    }

    /// `v` as this parameter holds it, or an error that says what it takes.
    public func checked(_ v: ParamValue, files: [String: String]) throws -> ParamValue {
        func fail(_ what: String) -> EditorError { .invalid("\(name) is \(what)", parameter: name) }
        switch kind {
        case .text:
            if let n = v.double { return .text(n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)) }
            guard v.string != nil else { throw fail("a text") }
        case .number, .time:
            guard let n = v.double, n.isFinite else { throw fail(kind == .time ? "a time in seconds from the layer's start" : "a number") }
            if let min, n < min { throw fail("at least \(min)") }
            if let max, n > max { throw fail("at most \(max)") }
        case .color:
            guard let s = v.string, let c = RGBA(s) else { throw fail("a color: #RRGGBB or #RRGGBBAA") }
            return .text(c.hex)
        case .choice:
            guard let s = v.string, choices?.contains(s) == true else { throw fail("one of \((choices ?? []).joined(separator: ", "))") }
        case .file:
            guard let s = v.string, s.isEmpty || files[s] != nil else { throw fail("the path of a file in the layer: \(files.keys.sorted().joined(separator: ", "))") }
        case .toggle:
            guard v.bool != nil else { throw fail("true or false") }
        }
        return v
    }

    static func validName(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, s.count <= 64, f == "_" || (f.isASCII && f.properties.isAlphabetic) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || $0 == "-" || ($0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil)) }
    }
}

/// A color with opacity, written #RRGGBB or #RRGGBBAA.
public struct RGBA: Equatable, Sendable {
    public var r, g, b, a: Double

    public init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, s.allSatisfy(\.isHexDigit), let v = UInt64(s, radix: 16) else { return nil }
        let x = s.count == 6 ? v << 8 | 0xFF : v
        (r, g, b, a) = (Double(x >> 24 & 0xFF) / 255, Double(x >> 16 & 0xFF) / 255, Double(x >> 8 & 0xFF) / 255, Double(x & 0xFF) / 255)
    }

    public var hex: String {
        let v = [r, g, b, a].map { Int(($0 * 255).rounded()) }
        return "#" + (a >= 1 ? v.dropLast() : v[...]).map { String(format: "%02X", $0) }.joined()
    }
}

/// A picture or sound made by code that is kept in the project: the source,
/// how to run it and its controls. What it renders is a cache.
public struct CodeLayer: Codable, Equatable, Sendable {
    public enum Engine: String, Codable, Sendable, CaseIterable {
        /// Drawn by the editor itself.
        case text, shape
        /// A web page the editor draws frame by frame.
        case html
        /// Any program: it writes files, the editor reads them.
        case script
    }

    public enum Output: String, Codable, Sendable, CaseIterable {
        /// One picture per frame, with transparency.
        case frames
        /// A movie file.
        case video
        /// One picture for the whole layer.
        case still
        case audio
    }

    /// A finished file kept with the layer: what was imported.
    public struct Baked: Codable, Equatable, Sendable {
        /// The stored file.
        public var file: String
        /// The state of the layer (`digest`) this file is the result of. Once
        /// the layer changes, its code makes the picture again.
        public var of: String

        public init(file: String, of: String) {
            self.file = file
            self.of = of
        }
    }

    public var engine: Engine
    public var output: Output
    /// Source, assets and fonts: path in the layer to stored file. Stored
    /// files live in the project and are named by their content, so every
    /// earlier state of the layer can be undone to.
    public var files: [String: String]
    /// The page of an html layer.
    public var entry: String?
    /// The program of a script layer and its arguments.
    public var command: [String]?
    public var params: [LayerParam]
    public var baked: Baked?

    public init(engine: Engine, output: Output, files: [String: String] = [:], entry: String? = nil, command: [String]? = nil,
                params: [LayerParam] = [], baked: Baked? = nil) {
        self.engine = engine
        self.output = output
        self.files = files
        self.entry = entry
        self.command = command
        self.params = params
        self.baked = baked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decode(Engine.self, forKey: .engine)
        output = try c.decode(Output.self, forKey: .output)
        files = try c.decodeIfPresent([String: String].self, forKey: .files) ?? [:]
        entry = try c.decodeIfPresent(String.self, forKey: .entry)
        command = try c.decodeIfPresent([String].self, forKey: .command)
        params = try c.decodeIfPresent([LayerParam].self, forKey: .params) ?? []
        baked = try c.decodeIfPresent(Baked.self, forKey: .baked)
    }

    /// Drawn by the editor in an instant, without a render.
    public var isNative: Bool { engine == .text || engine == .shape }

    public subscript(_ name: String) -> ParamValue? { params.first { $0.name == name }?.value }

    /// Checks that the layer can work as it is.
    public func validate() throws {
        var names = Set<String>()
        for p in params {
            guard LayerParam.validName(p.name) else {
                throw EditorError.invalid("parameter name \"\(p.name)\" must start with a letter and hold letters, digits, - and _", parameter: "params")
            }
            guard names.insert(p.name).inserted else { throw EditorError.invalid("two parameters are named \(p.name)", parameter: "params") }
            if p.kind == .choice, p.choices?.isEmpty != false { throw EditorError.invalid("choice \(p.name) needs choices", parameter: "params") }
            guard try p.checked(p.value, files: files) == p.value else { throw EditorError.invalid("\(p.name) has a value it cannot hold", parameter: "params") }
        }
        for (path, stored) in files {
            guard Self.safe(path), Self.stored(stored) else {
                throw EditorError.invalid("\"\(path)\" is not a path inside the layer: no leading /, no .. and no hidden files", parameter: "files")
            }
        }
        if let b = baked, !Self.stored(b.file) { throw EditorError.invalid("bad stored file \(b.file)") }
        switch engine {
        case .text, .shape:
            guard output == .still else { throw EditorError.invalid("a \(engine.rawValue) layer is a still; animate its clip with effects and keyframes", parameter: "output") }
        case .html:
            guard output == .frames || output == .still else { throw EditorError.invalid("an html layer makes frames or a still", parameter: "output") }
            guard let entry, files[entry] != nil else { throw EditorError.invalid("the html layer has no page \(entry ?? "index.html")", parameter: "entry") }
        case .script:
            guard command?.first?.isEmpty == false || baked != nil else { throw EditorError.invalid("a script layer needs the command that makes it", parameter: "command") }
        }
    }

    /// Whether a name is one the project's files folder gives: the digest of
    /// what the file holds, and its kind.
    public static func stored(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count <= 2 && parts[0].utf8.count == 64 && parts[0].allSatisfy { $0.isHexDigit && $0.isASCII }
            && (parts.count == 1 || !parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }

    public static func safe(_ path: String) -> Bool {
        !path.isEmpty && path.utf8.count <= 512 && !path.contains("\\") && !path.unicodeScalars.contains { $0.value < 32 }
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    // MARK: native layers

    /// The controls of a text layer. Sizes are pixels on the canvas.
    public static let textParams: [LayerParam] = [
        LayerParam("text", .text, .text("Text")),
        LayerParam("font", .text, .text("Helvetica Neue"), label: "Font"),
        LayerParam("weight", .choice, .text("bold"), choices: ["light", "regular", "medium", "semibold", "bold", "heavy", "black"]),
        LayerParam("size", .number, .number(96), min: 1, max: 4000),
        LayerParam("color", .color, .text("#FFFFFF")),
        LayerParam("align", .choice, .text("center"), choices: ["left", "center", "right"]),
        LayerParam("width", .number, .number(0), label: "Line width (0: no wrapping)", min: 0, max: 16384),
        LayerParam("lineHeight", .number, .number(1.1), label: "Line height", min: 0.3, max: 5),
        LayerParam("tracking", .number, .number(0), label: "Letter spacing", min: -200, max: 1000),
        LayerParam("background", .color, .text("#00000000")),
        LayerParam("padding", .number, .number(0), min: 0, max: 2000),
        LayerParam("radius", .number, .number(0), label: "Corner radius", min: 0, max: 4000),
        LayerParam("outline", .number, .number(0), min: 0, max: 400),
        LayerParam("outlineColor", .color, .text("#000000"), label: "Outline color"),
        LayerParam("shadow", .number, .number(0), min: 0, max: 400),
        LayerParam("shadowColor", .color, .text("#00000099"), label: "Shadow color"),
    ]

    public static let shapeParams: [LayerParam] = [
        LayerParam("shape", .choice, .text("rectangle"), choices: ["rectangle", "ellipse", "line", "arrow", "triangle"]),
        LayerParam("width", .number, .number(400), min: 1, max: 16384),
        LayerParam("height", .number, .number(400), min: 1, max: 16384),
        LayerParam("radius", .number, .number(0), label: "Corner radius", min: 0, max: 8192),
        LayerParam("fill", .color, .text("#FFFFFF")),
        LayerParam("stroke", .number, .number(0), label: "Line thickness", min: 0, max: 2000),
        LayerParam("strokeColor", .color, .text("#000000"), label: "Line color"),
        LayerParam("shadow", .number, .number(0), min: 0, max: 400),
        LayerParam("shadowColor", .color, .text("#00000099"), label: "Shadow color"),
    ]
}

/// Where a file of someone else came from and what may be done with it.
public struct Credit: Codable, Equatable, Sendable {
    public var title: String?
    public var author: String?
    /// Where it was found, usually a link.
    public var source: String?
    /// For example "CC BY 4.0" or the name of a paid license.
    public var license: String?
    public var note: String?

    public init(title: String? = nil, author: String? = nil, source: String? = nil, license: String? = nil, note: String? = nil) {
        self.title = title
        self.author = author
        self.source = source
        self.license = license
        self.note = note
    }

    public var isEmpty: Bool { self == Credit() }

    private enum CodingKeys: String, CodingKey { case title, author, source, license, note }
    private enum OldKeys: String, CodingKey { case licence }

    /// The first projects spell the key `licence`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        license = try c.decodeIfPresent(String.self, forKey: .license) ?? decoder.container(keyedBy: OldKeys.self).decodeIfPresent(String.self, forKey: .licence)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

/// The part of a clip's picture that shows. In fractions of the canvas, so
/// it stays where it is while the picture under it moves.
public struct Mask: Codable, Equatable, Sendable {
    public enum Shape: String, Codable, Sendable, CaseIterable { case rectangle, ellipse }

    public var shape: Shape = .rectangle
    /// Its center.
    public var x = 0.5
    public var y = 0.5
    public var width = 1.0
    public var height = 1.0
    /// Corner radius, as a fraction of the shorter side.
    public var radius = 0.0
    /// Width of the soft edge, as a fraction of the canvas width.
    public var feather = 0.0
    /// Hides the inside instead.
    public var invert = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Mask()
        shape = try c.decodeIfPresent(Shape.self, forKey: .shape) ?? d.shape
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? d.x
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? d.y
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? d.height
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? d.radius
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? d.feather
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? d.invert
    }
}

/// A named alternative of the whole edit. The version being edited is the
/// project itself; its `state` is what it was when it was last left.
public struct Version: Codable, Equatable, Sendable, Identifiable {
    /// Everything a version has of its own. Files are shared.
    public struct State: Codable, Equatable, Sendable {
        public var settings: ProjectSettings
        public var tracks: [Track]
        public var markers: [Marker]
        public var looks: [Look]
        public var accent: Accent?
        /// The project's layers as this version has them, so a headline can
        /// differ between two versions.
        public var layers: [MediaAsset]
        public var comments: [Comment] = []

        init(settings: ProjectSettings, tracks: [Track], markers: [Marker], looks: [Look], accent: Accent?, layers: [MediaAsset], comments: [Comment]) {
            (self.settings, self.tracks, self.markers, self.looks) = (settings, tracks, markers, looks)
            (self.accent, self.layers, self.comments) = (accent, layers, comments)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            settings = try c.decode(ProjectSettings.self, forKey: .settings)
            tracks = try c.decode([Track].self, forKey: .tracks)
            markers = try c.decode([Marker].self, forKey: .markers)
            looks = try c.decode([Look].self, forKey: .looks)
            accent = try c.decodeIfPresent(Accent.self, forKey: .accent)
            layers = try c.decode([MediaAsset].self, forKey: .layers)
            comments = try c.decodeIfPresent([Comment].self, forKey: .comments) ?? []
        }
    }

    public var id: EntityID
    /// Drawn when it was added: an id can be used again once its version is gone. Nil: the original film, or one from before this.
    public var made: String?
    public var name: String
    public var state: State
}

extension Project {
    var versionState: Version.State {
        get { .init(settings: settings, tracks: tracks, markers: markers, looks: looks, accent: accent, layers: media.filter { $0.layer != nil }, comments: comments) }
        set {
            settings = newValue.settings
            tracks = newValue.tracks
            markers = newValue.markers
            looks = newValue.looks
            accent = newValue.accent
            comments = newValue.comments
            for l in newValue.layers {
                if let i = media.firstIndex(where: { $0.id == l.id }) { media[i] = l } else { media.append(l) }
            }
        }
    }

    /// The project as another of its versions has it; nil when there is no such version.
    public func showing(_ id: EntityID) -> Project? {
        guard let v = versions.first(where: { $0.id == id }) else { return nil }
        guard id != version else { return self }
        var p = self
        p.keepVersion()
        p.versionState = v.state
        p.version = id
        return p
    }

    /// The layer's parameters with the times that follow a marker worked out:
    /// the marker's place in the first clip that shows the layer.
    public func resolvedParams(_ a: MediaAsset) -> [LayerParam] {
        guard let layer = a.layer else { return [] }
        return layer.params.map { p in
            guard let id = p.marker, let m = markers.first(where: { $0.id == id }) else { return p }
            guard let c = tracks.lazy.flatMap(\.clips).filter({ $0.asset == a.id }).min(by: { $0.start < $1.start }) else { return p }
            var out = p
            let t = c.sourceTime(at: m.time).seconds
            out.value = .number(Swift.min(Swift.max(t, p.min ?? 0), p.max ?? .infinity))
            return out
        }
    }
}
