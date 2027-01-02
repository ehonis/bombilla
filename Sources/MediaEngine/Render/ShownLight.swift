import CoreVideo
import EditorCore
import Foundation

/// How bright the picture is from left to right: for each of its columns how
/// much of it lies at each level, black in the first row, the most the signal holds in the last.
public struct LightLevels: Sendable {
    public static let columns = 256, levels = 96
    public let time: Time
    /// `levels` rows of `columns`, 0…255.
    public let amounts: [UInt8]
    /// The picture is HLG: its white lies at three quarters, and above it is
    /// what only an HDR display shows.
    public let isHDR: Bool

    /// A part of the picture is read, never all of it: 512 × 480 points say as
    /// much on 96 pt as eight million do.
    init?(_ picture: CVPixelBuffer, at t: Time) {
        guard CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_64RGBAHalf,
              CVPixelBufferLockBaseAddress(picture, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let w = CVPixelBufferGetWidth(picture), h = CVPixelBufferGetHeight(picture), row = CVPixelBufferGetBytesPerRow(picture)
        guard let base = CVPixelBufferGetBaseAddress(picture), w > 0, h > 0 else { return nil }
        // How much each color adds to the light depends on the colors themselves: the
        // compositor says on every frame which ones they are.
        isHDR = (CVBufferCopyAttachment(picture, kCVImageBufferColorPrimariesKey, nil) as? String) == kCVImageBufferColorPrimaries_ITU_R_2020 as String
        let (red, green, blue): (Float, Float, Float) = isHDR ? (0.2627, 0.6780, 0.0593) : (0.2126, 0.7152, 0.0722)
        let across = Self.columns * 2, down = min(h, 480), top = Float(Self.levels - 1)
        var counts = [UInt16](repeating: 0, count: Self.columns * Self.levels)
        Self.values.withUnsafeBufferPointer { value in
            counts.withUnsafeMutableBufferPointer { counts in
                for j in 0..<down {
                    let line = base.advanced(by: j * h / down * row).assumingMemoryBound(to: UInt16.self)
                    for i in 0..<across {
                        let p = line + i * w / across * 4
                        // The signal as it is shown, so the middle of the scale is a middle gray.
                        let y = red * value[Int(p[0])] + green * value[Int(p[1])] + blue * value[Int(p[2])]
                        // A point between two levels counts for both, or a soft gradient shows holes that are not in it.
                        let quarters = Int(min(1, max(0, y)) * top * 4 + 0.5), level = quarters / 4 * Self.columns + i / 2, over = UInt16(quarters % 4)
                        counts[level] += 4 - over
                        if over > 0 { counts[level + Self.columns] += over }
                    }
                }
            }
        }
        // A thin spread still shows, and a flat area does not drown the rest.
        let full = Float(down * 2 * 4) * 0.12
        amounts = counts.map { $0 == 0 ? 0 : UInt8(min(255, 40 + 215 * (Float($0) / full).squareRoot())) }
        time = t
    }

    /// Every half float there is as a number. `Float16` is not there on a Mac with an Intel processor.
    private static let values: [Float] = (0...UInt16.max).map { bits in
        let sign: Float = bits & 0x8000 == 0 ? 1 : -1, e = Int(bits >> 10 & 31), m = Float(bits & 1023) / 1024
        if e == 31 { return m == 0 ? sign * 1000 : 0 }
        return sign * (e == 0 ? m * 0x1p-14 : (1 + m) * Float(sign: .plus, exponent: e - 15, significand: 1))
    }
}

/// Reads the light of the frames the player draws anyway, for the scale in
/// Color. Nothing is rendered for it, and nothing runs while nobody watches.
public final class ShownLight: @unchecked Sendable {
    public static let shared = ShownLight()
    /// At most this often, also while the film plays.
    static let pause = 0.1
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "bombilla.light", qos: .utility)
    private var tell: (@Sendable (LightLevels) -> Void)?
    private var next: (picture: CVPixelBuffer, time: Time)?
    private var busy = false
    private var reads = 0

    /// How many frames were read, for the tests.
    public var count: Int { lock.withLock { reads } }

    /// Hands over the light of every frame shown from now on; nil stops it.
    public func watch(_ f: (@Sendable (LightLevels) -> Void)?) {
        lock.withLock { tell = f; if f == nil { next = nil } }
    }

    /// A frame is done. Called for every one, so it only notes the newest:
    /// the last of a drag always counts, those in between may not.
    func drew(_ picture: CVPixelBuffer, at t: Time) {
        let start = lock.withLock {
            guard tell != nil else { return false }
            next = (picture, t)
            defer { busy = true }
            return !busy
        }
        if start { queue.async { self.read() } }
    }

    private func read() {
        let (job, tell) = lock.withLock { () -> ((picture: CVPixelBuffer, time: Time)?, (@Sendable (LightLevels) -> Void)?) in
            defer { next = nil }
            if next == nil { busy = false } else { reads += 1 }
            return (next, self.tell)
        }
        guard let job else { return }
        if let l = LightLevels(job.picture, at: job.time) { tell?(l) }
        queue.asyncAfter(deadline: .now() + Self.pause) { self.read() }
    }
}
