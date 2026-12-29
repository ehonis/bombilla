import AVFoundation
import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

@Suite("An HLG project shown in SDR", .serialized)
struct SDRViewTests {
    typealias Files = SourceColourTests

    /// A raw frame alone has no reason to pass through HLG and back, which
    /// in half float lifts the empty channels of pure colours.
    @Test(arguments: [RGB(1, 0, 0), RGB(0, 1, 0), RGB(0, 0, 1), RGB(1, 1, 0)]) func pureColoursStayPure(_ c: RGB) async throws {
        let url = try await Files.file(c, hlg: false)
        let sdr = try await Files.frames(try await CompositionBuilder().build(try await Files.project([url], in: .sdr)))
        let seen = try await Files.frames(try await CompositionBuilder().build(try await Files.project([url], in: .hlg), sdrPreview: true))
        #expect(seen.count == sdr.count)
        func clipped(_ p: RGB) -> RGB { RGB(min(max(p.x, 0), 1), min(max(p.y, 0), 1), min(max(p.z, 0), 1)) }
        for (a, b) in zip(seen, sdr) { #expect(Files.off(clipped(a.rgb), clipped(b.rgb)) < 1, "wanted \(b.rgb * 255), got \(a.rgb * 255)") }
    }

    /// A graded frame drawn straight in SDR is still the export as an HDR display shows it.
    @Test(arguments: ["exposure", "contrast", "saturation", "temperature"], [60.0, -60.0]) func gradedAloneIsStillTheExport(_ slider: String, _ value: Double) async throws {
        var p = try await Files.project([try await Files.file(RGB(0.6, 0.4, 0.3), hlg: false)], in: .hlg)
        var look = Look(id: "look", name: "look")
        look[slider: slider] = value
        p.looks = [look]
        p.tracks[0].clips[0].look = look.id
        let seen = try await Files.frames(try await CompositionBuilder().build(p, sdrPreview: true))
        let export = try await Files.frames(try await CompositionBuilder().build(p))
        #expect(seen.count == export.count && seen.count >= 14)
        for (s, e) in zip(seen, export) {
            let want = HLGConversionTests.referenceDisplay(e.rgb)
            #expect(Files.off(RGB(min(max(s.rgb.x, 0), 1), min(max(s.rgb.y, 0), 1), min(max(s.rgb.z, 0), 1)), want) < 4, "wanted \(want * 255), got \(s.rgb * 255)")
        }
    }
}
