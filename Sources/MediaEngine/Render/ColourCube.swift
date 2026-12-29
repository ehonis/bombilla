import EditorCore
import EditorKit
import Foundation
import Metal
import simd

/// A colour table read from a `.cube` file (Adobe's format, 1D or 3D), ready
/// for the shader. Its values are kept as they are written, in 32 bits.
public final class ColourCube: Sendable {
    /// Points along each side; a 1D table has `width` points and nothing else.
    public let size: Int
    public let is1D: Bool
    /// Red changes fastest, as in the file.
    public let values: [SIMD4<Float>]
    nonisolated(unsafe) let texture: MTLTexture   // written once, here

    /// Metal's longest side of a 3D texture; a longer 1D table is read at this many points.
    static let longest = 2048

    public init(_ data: Data) throws {
        func bad(_ why: String) -> EditorError { .invalid("not a .cube file this app can read: \(why)", parameter: "path") }
        guard data.count < 64 << 20 else { throw bad("it is larger than 64 MB") }
        var oneD = 0, threeD = 0
        var low = SIMD3<Float>(repeating: 0), high = SIMD3<Float>(repeating: 1)
        var rows: [SIMD4<Float>] = []
        // One copy ending in a zero, so the C number reader stops there.
        var bytes = [CChar](unsafeUninitializedCapacity: data.count + 1) { b, n in
            data.copyBytes(to: UnsafeMutableRawBufferPointer(b))
            b[data.count] = 0
            n = data.count + 1
        }
        try bytes.withUnsafeMutableBufferPointer { b in
            var p = b.baseAddress!
            let end = p + data.count
            func numbers(_ from: UnsafeMutablePointer<CChar>, _ n: Int, to stop: UnsafeMutablePointer<CChar>) -> [Float]? {
                var at = from, out: [Float] = []
                for _ in 0..<n {
                    var next: UnsafeMutablePointer<CChar>?
                    let v = strtof(at, &next)
                    guard let next, next != at, next <= stop, v.isFinite else { return nil }
                    out.append(v)
                    at = next
                }
                return out
            }
            while p < end {
                var stop = p
                while stop < end, stop.pointee != 10, stop.pointee != 13 { stop += 1 }
                defer { p = stop + 1 }
                while p < stop, p.pointee == 32 || p.pointee == 9 { p += 1 }
                guard p < stop, p.pointee != 35 else { continue }   // empty, or a # comment
                let c = UInt8(bitPattern: p.pointee)
                if c < 58 {
                    guard oneD + threeD > 0 else { throw bad("numbers before LUT_3D_SIZE") }
                    guard let v = numbers(p, 3, to: stop) else { throw bad("line \(rows.count + 1) of its table is not three numbers") }
                    guard rows.count < max(oneD, threeD * threeD * threeD) else { throw bad("it holds more numbers than its size says") }
                    rows.append([v[0], v[1], v[2], 1])
                    continue
                }
                let line = String(decoding: UnsafeRawBufferPointer(start: p, count: stop - p), as: UTF8.self)
                let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                switch words.first {
                case "LUT_3D_SIZE":
                    guard words.count > 1, let n = Int(words[1]), (2...129).contains(n) else { throw bad("LUT_3D_SIZE must be 2 to 129") }
                    threeD = n
                    rows.reserveCapacity(n * n * n)
                case "LUT_1D_SIZE":
                    guard words.count > 1, let n = Int(words[1]), (2...65536).contains(n) else { throw bad("LUT_1D_SIZE must be 2 to 65536") }
                    oneD = n
                case "DOMAIN_MIN", "DOMAIN_MAX":
                    let v = words.dropFirst().compactMap { Float($0) }
                    guard v.count == 3 else { throw bad("\(words[0]) needs three numbers") }
                    if words[0] == "DOMAIN_MIN" { low = [v[0], v[1], v[2]] } else { high = [v[0], v[1], v[2]] }
                case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                    let v = words.dropFirst().compactMap { Float($0) }
                    guard v.count == 2 else { throw bad("\(words[0]) needs two numbers") }
                    (low, high) = (.init(repeating: v[0]), .init(repeating: v[1]))
                default: continue   // TITLE and anything a program adds
                }
            }
        }
        guard oneD == 0 || threeD == 0 else { throw bad("it holds a 1D and a 3D table; export it as one 3D table") }
        let n = max(oneD, threeD)
        guard n > 0 else { throw bad("it has no LUT_3D_SIZE") }
        let whole = oneD > 0 ? n : n * n * n
        guard rows.count == whole else { throw bad("it holds \(rows.count) of the \(whole) lines its size asks for") }
        guard all(low .< high) else { throw bad("DOMAIN_MIN is not below DOMAIN_MAX") }
        is1D = oneD > 0
        // Read at even steps from 0 to 1, whatever range it was written for.
        let normal = low == .zero && high == .one
        if normal && n <= Self.longest {
            (size, values) = (n, rows)
        } else {
            let count = is1D ? min(Self.longest, max(n, 1024)) : max(n, 33)
            let read: (SIMD3<Float>) -> SIMD4<Float> = { [is1D] c in
                Self.sample(rows, n, is1D, (c - low) / (high - low))
            }
            let step = 1 / Float(count - 1)
            size = count
            values = is1D ? (0..<count).map { read(.init(repeating: Float($0) * step)) }
                : (0..<count * count * count).map { i in read([Float(i % count), Float(i / count % count), Float(i / count / count)] * step) }
        }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba32Float
        (d.width, d.height, d.depth) = (size, is1D ? 1 : size, is1D ? 1 : size)
        d.usage = .shaderRead
        guard let t = RenderGraph.shared.device.makeTexture(descriptor: d) else { throw EditorError(.io, "no room for the LUT on the graphics card") }
        let row = size * MemoryLayout<SIMD4<Float>>.stride
        values.withUnsafeBytes { t.replace(region: MTLRegionMake3D(0, 0, 0, d.width, d.height, d.depth), mipmapLevel: 0, slice: 0,
                                           withBytes: $0.baseAddress!, bytesPerRow: row, bytesPerImage: row * d.height) }
        texture = t
    }

    /// The table at a colour, as the shader reads it: between the four
    /// nearest points of a tetrahedron (3D) or the two nearest (1D).
    static func sample(_ v: [SIMD4<Float>], _ n: Int, _ is1D: Bool, _ c: SIMD3<Float>) -> SIMD4<Float> {
        let p = simd_clamp(c, .zero, .one) * Float(n - 1)
        let a = simd_min(floor(p), .init(repeating: Float(max(n - 2, 0)))), f = p - a
        let i = SIMD3<Int>(Int(a.x), Int(a.y), Int(a.z))
        if is1D {
            func at(_ k: Int) -> Float { v[i[k]][k] + (v[i[k] + 1][k] - v[i[k]][k]) * f[k] }
            return [at(0), at(1), at(2), 1]
        }
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD4<Float> { v[(i.x + r) + n * ((i.y + g) + n * (i.z + b))] }
        // Walk from the near corner to the far one, largest fraction first.
        let order = [0, 1, 2].sorted { f[$0] > f[$1] }
        var corner = [0, 0, 0], out = at(0, 0, 0) * (1 - f[order[0]])
        for (k, axis) in order.enumerated() {
            corner[axis] = 1
            out += at(corner[0], corner[1], corner[2]) * (f[axis] - (k < 2 ? f[order[k + 1]] : 0))
        }
        return out
    }

    public subscript(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let s = Self.sample(values, size, is1D, c)
        return [s.x, s.y, s.z]
    }
}

/// Tables already read, by the stored file they came from (its name says what
/// it holds, so it never goes stale).
final class CubeCache: @unchecked Sendable {
    static let shared = CubeCache()
    private let lock = NSLock()
    private var cubes: [String: ColourCube] = [:]

    func cube(_ f: LUTFile?, package: URL?) -> ColourCube? {
        guard let f, let package else { return nil }
        if let c = lock.withLock({ cubes[f.file] }) { return c }
        guard let data = try? ProjectFiles(package: package).read(f.file), let c = try? ColourCube(data) else { return nil }
        lock.withLock {
            if cubes.count >= 24 { cubes.removeAll() }
            cubes[f.file] = c
        }
        return c
    }
}

extension Project {
    /// Every table its visible looks and files use.
    var luts: [LUTFile] { looks.filter(\.enabled).compactMap(\.lut) + media.compactMap(\.input?.lut) }

    /// Before an export: a table that cannot be read must not be left out in silence.
    func checkLUTs(package: URL) throws {
        for f in luts where CubeCache.shared.cube(f, package: package) == nil {
            throw EditorError(.io, "the LUT \(f.name) cannot be read from the project (\(f.file)); set it again with look.setLUT or media.setInput")
        }
    }
}
