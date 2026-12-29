/// The eight colour bands of the HSL panel, by centre hue in degrees.
public enum HSLBand: String, Codable, Sendable, CaseIterable {
    case red, orange, yellow, green, cyan, blue, purple, magenta

    public var hue: Double {
        switch self {
        case .red: 0
        case .orange: 30
        case .yellow: 60
        case .green: 120
        case .cyan: 180
        case .blue: 240
        case .purple: 270
        case .magenta: 300
        }
    }
}

/// Hue, saturation and luminance changes for one colour, each -100 to 100.
public struct HSLAdjust: Codable, Equatable, Sendable {
    public var hue: Double = 0
    public var saturation: Double = 0
    public var luminance: Double = 0

    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = hue
        self.saturation = saturation
        self.luminance = luminance
    }

    public var isZero: Bool { hue == 0 && saturation == 0 && luminance == 0 }
}

/// A colour chosen by the user (for example skin), changed on its own.
public struct PickedColor: Codable, Equatable, Sendable, Identifiable {
    public var id: EntityID
    /// "#RRGGBB" as seen in the picture.
    public var color: String
    /// How far in hue, in degrees, the change reaches (5 to 90).
    public var range: Double
    public var adjust: HSLAdjust

    public init(id: EntityID, color: String, range: Double = 25, adjust: HSLAdjust = HSLAdjust()) {
        self.id = id
        self.color = color
        self.range = range
        self.adjust = adjust
    }

    /// Red, green and blue from 0 to 1, or nil when `color` is not #RRGGBB.
    public var rgb: (Double, Double, Double)? {
        var s = color.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
}

/// A `.cube` table kept in the project's `files` folder.
public struct LUTFile: Codable, Equatable, Sendable {
    /// What a person calls it: the file's name when it was brought in.
    public var name: String
    /// The stored file.
    public var file: String

    public init(name: String, file: String) {
        self.name = name
        self.file = file
    }

    func validate() throws {
        guard CodeLayer.stored(file) else { throw EditorError.invalid("bad stored file \(file.prefix(80))") }
    }
}

/// What a camera file's colours are before any look: how a picture recorded
/// flat (log) is turned into a normal one.
public struct InputColour: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// DJI's D-Log M, by a published fit of its curve: DJI gives no formula.
        case dlogm
        /// A table made for the camera, for example the one its maker offers.
        case lut
    }

    public var kind: Kind
    public var lut: LUTFile?

    public init(kind: Kind, lut: LUTFile? = nil) {
        self.kind = kind
        self.lut = lut
    }

    public func validate() throws {
        guard (kind == .lut) == (lut != nil) else { throw EditorError.invalid("input lut needs a .cube file, and only it takes one", parameter: "input") }
        try lut?.validate()
    }
}

/// Tone curves of a look, drawn through a few points as an image editor
/// does: a natural cubic spline, held inside 0 to 1.
public enum ToneCurve: String, CaseIterable, Sendable {
    case red, green, blue
    /// All three channels, after their own curves.
    case all

    public static let maxPoints = 16

    /// Sorted points, or why they cannot be a curve. No points: no curve.
    public static func checked(_ points: [[Double]], _ name: String) throws -> [[Double]] {
        guard ToneCurve(rawValue: name) != nil else {
            throw EditorError.invalid("no curve \(name.prefix(40)); curves are \(allCases.map(\.rawValue).joined(separator: ", "))", parameter: "curves")
        }
        if points.isEmpty { return [] }
        guard (2...maxPoints).contains(points.count), points.allSatisfy({ $0.count == 2 && $0.allSatisfy { (0...1).contains($0) } }) else {
            throw EditorError.invalid("curve \(name) needs 2 to \(maxPoints) points [in, out], each from 0 to 1; an empty list removes it", parameter: "curves")
        }
        let sorted = points.sorted { $0[0] < $1[0] }
        for (a, b) in zip(sorted, sorted.dropFirst()) where b[0] - a[0] < 0.004 {
            throw EditorError.invalid("curve \(name) has two points at almost the same input \(a[0])", parameter: "curves")
        }
        return sorted
    }

    /// The curve's value at `count` even steps from 0 to 1. Before the first
    /// point and after the last it stays level.
    public static func table(_ points: [[Double]], count: Int = 256) -> [Double] {
        let n = points.count
        guard n >= 2 else { return (0..<count).map { Double($0) / Double(count - 1) } }
        let x = points.map { $0[0] }, y = points.map { $0[1] }
        // Second derivatives, zero at both ends (Thomas algorithm).
        var m = [Double](repeating: 0, count: n), c = m, d = m
        for i in 1..<max(n - 1, 1) where n > 2 {
            let h0 = x[i] - x[i - 1], h1 = x[i + 1] - x[i]
            let r = 6 * ((y[i + 1] - y[i]) / h1 - (y[i] - y[i - 1]) / h0)
            let w = 2 * (h0 + h1) - h0 * c[i - 1]
            c[i] = h1 / w
            d[i] = (r - h0 * d[i - 1]) / w
        }
        for i in stride(from: n - 2, to: 0, by: -1) { m[i] = d[i] - c[i] * m[i + 1] }
        var k = 0
        return (0..<count).map { s in
            let t = Double(s) / Double(count - 1)
            if t <= x[0] { return y[0] }
            if t >= x[n - 1] { return y[n - 1] }
            while k < n - 2, t > x[k + 1] { k += 1 }
            let h = x[k + 1] - x[k], a = (x[k + 1] - t) / h, b = (t - x[k]) / h
            let v = a * y[k] + b * y[k + 1] + ((a * a * a - a) * m[k] + (b * b * b - b) * m[k + 1]) * h * h / 6
            return min(1, max(0, v))
        }
    }
}

/// A colour and light setting: the Adjust, White Balance, HSL and Style tabs
/// of a usual editor's colour panel. Stored once in the project and used by
/// clips or whole tracks.
public struct Look: Codable, Equatable, Sendable, Identifiable {
    public var id: EntityID
    public var name: String
    public var enabled = true

    // Adjust, each -100 to 100
    public var exposure = 0.0
    public var clarity = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var contrast = 0.0
    public var brightness = 0.0
    public var whites = 0.0
    public var blacks = 0.0
    public var saturation = 0.0
    public var vibrance = 0.0
    // White balance, each -100 to 100
    public var temperature = 0.0
    public var tint = 0.0
    // HSL
    public var hsl: [String: HSLAdjust] = [:]
    public var picked: [PickedColor] = []
    // Style, each 0 to 100
    public var sharpen = 0.0
    public var noiseReduction = 0.0
    public var fade = 0.0
    public var vignette = 0.0
    public var grain = 0.0
    /// How coarse the grain is, and how much its colours differ.
    public var grainSize = 0.0
    public var grainColor = 0.0
    /// Light that spills from the bright parts: how much, from which
    /// brightness, how far (thousandths of the picture's shorter side), and its colour.
    public var glow = 0.0
    public var glowThreshold = 65.0
    public var glowSize = 20.0
    public var glowTint = "#FFFFFF"
    // Curves
    /// Points [in, out] from 0 to 1 per curve (`ToneCurve`).
    public var curves: [String: [[Double]]] = [:]
    public var lut: LUTFile?
    /// How much of the table's change shows.
    public var lutAmount = 100.0

    public init(id: EntityID, name: String) {
        self.id = id
        self.name = name
    }

    /// Slider names, ranges and tab, in panel order.
    public static let sliders: [(name: String, range: ClosedRange<Double>, tab: String)] = [
        ("exposure", -100...100, "Adjust"), ("clarity", -100...100, "Adjust"), ("highlights", -100...100, "Adjust"),
        ("shadows", -100...100, "Adjust"), ("contrast", -100...100, "Adjust"), ("brightness", -100...100, "Adjust"),
        ("whites", -100...100, "Adjust"), ("blacks", -100...100, "Adjust"), ("saturation", -100...100, "Adjust"),
        ("vibrance", -100...100, "Adjust"),
        ("temperature", -100...100, "White Balance"), ("tint", -100...100, "White Balance"),
        ("sharpen", 0...100, "Style"), ("noiseReduction", 0...100, "Style"), ("fade", 0...100, "Style"),
        ("vignette", 0...100, "Style"),
        ("grain", 0...100, "Film"), ("grainSize", 0...100, "Film"), ("grainColor", 0...100, "Film"),
        ("glow", 0...100, "Film"), ("glowThreshold", 0...95, "Film"), ("glowSize", 0...100, "Film"),
        ("lutAmount", 0...100, "Curves"),
    ]

    /// A look that changes nothing: where every slider starts.
    public static let neutral = Look(id: "look_neutral", name: "")
    /// Most sliders start at 0; the ones that shape another control do not.
    public static func start(_ slider: String) -> Double { neutral[slider: slider] }

    nonisolated(unsafe) public static let sliderPaths: [String: WritableKeyPath<Look, Double>] = [
        "exposure": \.exposure, "clarity": \.clarity, "highlights": \.highlights, "shadows": \.shadows,
        "contrast": \.contrast, "brightness": \.brightness, "whites": \.whites, "blacks": \.blacks,
        "saturation": \.saturation, "vibrance": \.vibrance, "temperature": \.temperature, "tint": \.tint,
        "sharpen": \.sharpen, "noiseReduction": \.noiseReduction, "fade": \.fade, "vignette": \.vignette, "grain": \.grain,
        "grainSize": \.grainSize, "grainColor": \.grainColor, "glow": \.glow, "glowThreshold": \.glowThreshold, "glowSize": \.glowSize,
        "lutAmount": \.lutAmount,
    ]

    public subscript(slider name: String) -> Double {
        get { Self.sliderPaths[name].map { self[keyPath: $0] } ?? 0 }
        set { if let p = Self.sliderPaths[name] { self[keyPath: p] = newValue } }
    }

    public func band(_ b: HSLBand) -> HSLAdjust { hsl[b.rawValue] ?? HSLAdjust() }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(EntityID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hsl = try c.decodeIfPresent([String: HSLAdjust].self, forKey: .hsl) ?? [:]
        picked = try c.decodeIfPresent([PickedColor].self, forKey: .picked) ?? []
        curves = try c.decodeIfPresent([String: [[Double]]].self, forKey: .curves) ?? [:]
        lut = try c.decodeIfPresent(LUTFile.self, forKey: .lut)
        glowTint = try c.decodeIfPresent(String.self, forKey: .glowTint) ?? glowTint
        let values = try decoder.container(keyedBy: AnyKey.self)
        for (name, path) in Self.sliderPaths {
            self[keyPath: path] = try values.decodeIfPresent(Double.self, forKey: AnyKey(name)) ?? self[keyPath: path]
        }
    }

    /// Red, green and blue from 0 to 1 of a "#RRGGBB".
    public static func rgb(_ hex: String) -> (Double, Double, Double)? { PickedColor(id: "x", color: hex).rgb }

    /// Everything about its values, however they came in: set one by one, from
    /// a saved profile, or in a project file made elsewhere.
    public func validate() throws {
        for s in Self.sliders where !s.range.contains(self[slider: s.name]) {
            throw EditorError.invalid("\(s.name) must be between \(Int(s.range.lowerBound)) and \(Int(s.range.upperBound))", parameter: s.name)
        }
        for (band, b) in hsl {
            guard HSLBand(rawValue: band) != nil else {
                throw EditorError.invalid("no HSL band \(band); bands are \(HSLBand.allCases.map(\.rawValue).joined(separator: ", "))", parameter: "hsl")
            }
            for v in [b.hue, b.saturation, b.luminance] where !(-100...100).contains(v) {
                throw EditorError.invalid("hsl.\(band) values must be between -100 and 100", parameter: "hsl")
            }
        }
        for (name, points) in curves { _ = try ToneCurve.checked(points, name) }
        guard Self.rgb(glowTint) != nil else { throw EditorError.invalid("glowTint must be #RRGGBB", parameter: "glowTint") }
        try lut?.validate()
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
