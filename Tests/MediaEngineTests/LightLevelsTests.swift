import CoreVideo
import EditorCore
@testable import MediaEngine
import Testing

/// The levels in Color, read from frames as the compositor makes them.
@Suite struct LightLevelsTests {
    /// One color all over, tagged as the compositor tags its frames.
    private func picture(_ rgba: [UInt16], _ primaries: CFString) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_64RGBAHalf, nil, &made)
        let pb = try #require(made)
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let row = CVPixelBufferGetBytesPerRow(pb), base = try #require(CVPixelBufferGetBaseAddress(pb))
        for y in 0..<32 {
            let line = (base + y * row).assumingMemoryBound(to: UInt16.self)
            for x in 0..<64 { for c in 0..<4 { line[x * 4 + c] = rgba[c] } }
        }
        return pb
    }

    /// Where the light of the first column lies, 0 to 1.
    private func level(_ l: LightLevels) -> Double {
        var sum = 0.0, at = 0.0
        for i in 0..<LightLevels.levels {
            let shown = Double(l.amounts[i * LightLevels.columns])
            if shown == 0 { continue }
            // Back from how strongly it shows to how much there is.
            let root: Double = (shown - 40) / 215
            let amount: Double = root * root
            sum += amount
            at += amount * Double(i)
        }
        return at / sum / Double(LightLevels.levels - 1)
    }

    @Test func eachColorWeighsWhatItDoesInItsColorSpace() throws {
        let one: UInt16 = 0x3C00
        let spaces: [(CFString, Bool, [Double])] = [(kCVImageBufferColorPrimaries_ITU_R_709_2, false, [0.2126, 0.7152, 0.0722]),
                                                    (kCVImageBufferColorPrimaries_ITU_R_2020, true, [0.2627, 0.6780, 0.0593])]
        for (primaries, hdr, weights) in spaces {
            for (i, w) in weights.enumerated() {
                var c: [UInt16] = [0, 0, 0, one]
                c[i] = one
                let l = try #require(LightLevels(picture(c, primaries), at: .zero))
                #expect(l.isHDR == hdr)
                #expect(abs(level(l) - w) < 0.01, "color \(i) lies at \(level(l)), not \(w)")
            }
            // White is the top of the scale either way.
            #expect(abs(level(try #require(LightLevels(picture([one, one, one, one], primaries), at: .zero))) - 1) < 0.001)
        }
    }
}
