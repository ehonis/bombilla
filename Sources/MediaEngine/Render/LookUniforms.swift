import EditorCore
import Foundation
import simd

/// A look packed for the shader, in the layout of `LookParams` there:
/// 25 float4 values. All zero means no look.
public struct LookUniforms: Sendable, Equatable {
    var values: [SIMD4<Float>]
    /// The tone curves at 256 even steps, or none.
    var curves: [SIMD4<Float>]?
    var lut: ColourCube?

    public static let none = LookUniforms(values: Array(repeating: .zero, count: 25))

    public init(values: [SIMD4<Float>]) { self.values = values }

    public static func == (a: Self, b: Self) -> Bool { a.values == b.values && a.curves == b.curves && a.lut === b.lut }

    /// The blur of the glow, in parts of the picture's shorter side; nil when it has none.
    var glowSigma: Float? { values[4].y > 0.5 && values[23].x > 0 ? values[23].z : nil }

    public init(_ l: Look, lut: ColourCube? = nil) {
        func v(_ x: Double) -> Float { Float(x / 100) }
        // Adjust, white balance, fade and vignette answer softly near 0 and more toward the
        // ends (half the slope at 0, one and a half at 100), so a few steps
        // are a fine touch and the whole range is still there.
        func soft(_ x: Double) -> Float { let t = max(-1, min(1, x / 100)); return Float(t * (0.5 + 0.5 * abs(t))) }
        var out: [SIMD4<Float>] = [
            [soft(l.exposure), soft(l.brightness), soft(l.contrast), soft(l.saturation)],
            [soft(l.highlights), soft(l.shadows), soft(l.whites), soft(l.blacks)],
            [soft(l.vibrance), soft(l.clarity), soft(l.temperature), soft(l.tint)],
            [v(l.sharpen), v(l.noiseReduction), soft(l.fade), soft(l.vignette)],
            [v(l.grain) * 0.06, l.enabled ? 1 : 0, 0, 0],
            .zero,   // texel size, filled in per frame
        ]
        for b in HSLBand.allCases {
            let a = l.band(b)
            out.append([v(a.hue), v(a.saturation), v(a.luminance), 0])
        }
        var picks: [SIMD4<Float>] = [], adj: [SIMD4<Float>] = []
        for c in l.picked.prefix(4) {
            guard let (r, g, b) = c.rgb else { continue }
            let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
            var h = 0.0
            if d > 0 {
                if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
                else if mx == g { h = (b - r) / d + 2 }
                else { h = (r - g) / d + 4 }
                h /= 6
                if h < 0 { h += 1 }
            }
            picks.append([Float(h), Float(mx > 0 ? d / mx : 0), Float(mx), Float(c.range / 360)])
            adj.append([v(c.adjust.hue), v(c.adjust.saturation), v(c.adjust.luminance), 1])
        }
        out[4].w = out[6...].contains { $0 != .zero } || !picks.isEmpty ? 1 : 0
        while picks.count < 4 { picks.append(.zero); adj.append(.zero) }
        self.lut = lut
        if !l.curves.isEmpty {
            let t = [ToneCurve.red, .green, .blue].map { ToneCurve.table(l.curves[$0.rawValue] ?? []) }
            // The curve for all of them runs on what the three give, at full precision.
            let all = ToneCurve.table(l.curves["all"] ?? [], count: 4096)
            func through(_ x: Double) -> Float {
                let p = x * 4095, i = min(Int(p), 4094)
                return Float(all[i] + (all[i + 1] - all[i]) * (p - Double(i)))
            }
            curves = (0..<256).map { [through(t[0][$0]), through(t[1][$0]), through(t[2][$0]), 0] }
        }
        let tint = Look.rgb(l.glowTint) ?? (1, 1, 1)
        values = out + picks + adj + [
            [lut == nil ? 0 : v(l.lutAmount), curves == nil ? 0 : 1, 1 + 4 * v(l.grainSize), v(l.grainColor)],
            [v(l.glow), v(l.glowThreshold), Float(max(l.glowSize, 0.5) / 1000), 0],
            [Float(tint.0), Float(tint.1), Float(tint.2), 0],
        ]
    }
}

/// How a file's own colours are read, for the shader.
struct InputUniforms: Sendable {
    var kind: Int32 = 0   // 0 as they are, 1 D-Log M, 2 a table
    var lut: ColourCube?
}

/// The looks, covers and input colours of one built composition, read by the
/// compositor for every frame. A change to these alone updates
/// this table in place: the picture follows at once, with no new composition.
public final class LiveTable: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [EntityID: LookUniforms] = [:]
    private var covers: [EntityID: [Cover]] = [:]
    private var inputs: [EntityID: InputUniforms] = [:]
    /// Where the project keeps its tables.
    private let package: URL?

    public init(_ p: Project, package: URL? = nil) {
        self.package = package
        set(p)
    }

    public func set(_ p: Project) {
        let cubes = CubeCache.shared
        let v = Dictionary(p.looks.map { ($0.id, LookUniforms($0, lut: cubes.cube($0.lut, package: package))) }) { $1 }
        let c = Dictionary(grouping: p.covers, by: \.asset)
        var i: [EntityID: InputUniforms] = [:]
        for a in p.media {
            guard let input = a.input else { continue }
            let lut = cubes.cube(input.lut, package: package)
            i[a.id] = InputUniforms(kind: input.kind == .dlogm ? 1 : lut == nil ? 0 : 2, lut: lut)
        }
        lock.withLock { (values, covers, inputs) = (v, c, i) }
    }

    func input(_ asset: EntityID) -> InputUniforms { lock.withLock { inputs[asset] } ?? InputUniforms() }

    /// The boxes over a file's picture at a source time.
    public func boxes(_ asset: EntityID, at t: Time) -> [CoveredBox] {
        guard let list = lock.withLock({ covers[asset] }) else { return [] }
        return list.compactMap { c in c.box(at: t).map { CoveredBox(box: $0, color: DepthInfo.color(c.color)) } }
    }

    /// The values a look has in this table now (a drag in progress shows
    /// here before the project changes); nil when the table has none.
    public func current(_ id: EntityID) -> LookUniforms? { lock.withLock { values[id] } }

    /// What the shader gets for a look: nothing when it is off or gone.
    func uniforms(_ id: EntityID) -> LookUniforms {
        let u = lock.withLock { values[id] }
        guard let u, u.values[4].y > 0.5 else { return .none }
        return u
    }
}

/// A cover as it is drawn in one frame.
public struct CoveredBox: Sendable, Equatable {
    public var box: Box
    public var color: SIMD3<Float>
}
