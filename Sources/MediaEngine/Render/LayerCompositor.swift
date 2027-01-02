import Accelerate
import AVFoundation
import CoreVideo
import EditorCore
import EditorKit
import Foundation

/// A depth composition on the timeline: when its outline is lit and how.
struct DepthInfo {
    var clip: Clip
    var edges: [ClosedRange<Double>]
    var settings: UserSettings.MatteSettings
    /// Half an output frame: the edge is timed at the middle of each frame.
    var halfFrame: Time

    func layer(at t: Time) -> DepthLayer {
        let e = settings.edge
        var d = DepthLayer()
        d.edgeColor = Self.color(e.color)
        d.referenceWidth = e.referenceWidth
        d.softness = e.softness
        d.cutInset = settings.cutInset
        d.cutSoftness = settings.cutSoftness
        d.cutWide = settings.cutWith == "wide"
        d.profileFullTo = e.profileFullTo
        d.profileZeroAt = e.profileZeroAt
        let sh = settings.shadow
        if sh.enabled {
            d.shadowOpacity = max(0, min(1, sh.opacity))
            d.shadowColor = Self.color(sh.color)
            d.shadowOffset = [sh.offsetX, sh.offsetY]
            d.shadowBlur = max(0, sh.blur)
            d.shadowFromBack = sh.from != "front"
            d.shadowFromFront = sh.from != "back"
        }
        let now = clip.sourceTime(at: t + halfFrame).seconds
        guard let w = edges.first(where: { $0.lowerBound <= now && now < $0.upperBound }) else { return d }
        let tau = now - w.lowerBound
        d.edgeRadius = tau < e.riseSeconds ? e.peakRadius * tau / max(e.riseSeconds, 1e-6)
            : tau < e.riseSeconds + e.settleSeconds ? e.peakRadius - (e.peakRadius - e.restRadius) * (tau - e.riseSeconds) / max(e.settleSeconds, 1e-6)
            : e.restRadius
        let n = Int(tau * e.blinkFps)
        let fade = e.fadeOutSeconds > 0 ? min(1, max(0, (w.upperBound - now) / e.fadeOutSeconds)) : 1
        d.edgeStrength = fade * (n < e.blink.count ? e.blink[n] : 1)
        return d
    }

    /// "#RRGGBB" as 0-1 RGB; white if it cannot be read.
    static func color(_ hex: String) -> SIMD3<Float> {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return [1, 1, 1] }
        return [Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255]
    }
}

/// What to draw during one stretch of the timeline: the visible clips, bottom
/// to top, each with the composition track that carries its frames.
final class LayerInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    struct Entry {
        var trackID: CMPersistentTrackID
        var layer: RenderLayer
        /// Set when the clip has keyframes or effects, which change frame by frame.
        var animated: Clip? = nil
        /// False for a track that is only decoding ahead of its clip.
        var draw = true
        /// The track carrying this clip's person matte, if it has one.
        var matteTrackID: CMPersistentTrackID? = nil
        /// Set for a depth composition.
        var depth: DepthInfo? = nil
        /// A still picture's frame, drawn instead of the track's.
        var still: CVPixelBuffer? = nil
        /// The clip's look, read from the composition's table at each frame.
        var lookID: EntityID? = nil
        /// The file it comes from, whose own colors the table may say how to read.
        var asset: EntityID? = nil
        /// The clip, when covers of its file show on it.
        var covered: Clip? = nil

        /// The layer at timeline time `t`.
        func layer(at t: Time, live: LiveTable) -> RenderLayer {
            var l = layer
            if let lookID { l.look = live.uniforms(lookID) }
            if let asset { l.input = live.input(asset) }
            if let covered { l.boxes = live.boxes(covered.asset, at: covered.sourceTime(at: t)) }
            if let depth { l.depth = depth.layer(at: t) }
            guard let c = animated else { return l }
            (l.transform, l.opacity) = c.animated(at: t)
            let offset = t - c.start
            l.effects = c.effects.compactMap { EffectCatalog.shared.active($0, offset: offset, clipDuration: c.duration) }
            return l
        }
    }

    let timeRange: CMTimeRange
    let entries: [Entry]
    let hdr: Bool
    /// An HLG frame handed over as SDR, for preview.
    let sdrPreview: Bool
    /// How SDR output is to be read on screen.
    let live: LiveTable
    /// Told when a track hands over another moment's frame.
    let late: LateFrames

    let enablePostProcessing = false
    /// True: every output frame is rendered, even when no source frame
    /// changes. Needed when the output frame rate is above a source's (a
    /// 30 fps file in a 60 fps project or export) and for effects and
    /// keyframes, which change every frame (measured: false gave 61 of 120
    /// frames in a 60 fps export of 30 fps footage).
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    var requiredSourceTrackIDs: [NSValue]? {
        var ids: [CMPersistentTrackID] = []
        for e in entries {
            if !ids.contains(e.trackID) { ids.append(e.trackID) }
            if let m = e.matteTrackID, !ids.contains(m) { ids.append(m) }
        }
        return ids.map { NSNumber(value: $0) }
    }

    init(timeRange: CMTimeRange, entries: [Entry], hdr: Bool, sdrPreview: Bool,
         live: LiveTable, late: LateFrames) {
        self.timeRange = timeRange
        self.entries = entries
        self.hdr = hdr
        self.sdrPreview = sdrPreview
        self.live = live
        self.late = late
    }
}

/// The custom compositor AVFoundation calls for every frame, in preview,
/// frame capture and export alike, so all three show the same picture
/// (an SDR preview of an HLG project is that picture, converted last).
final class LayerCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /// Pictures made in this process, by every compositor: how often the
    /// preview really changed during a scrub (`ui.perfTest`).
    static var picturesMade: Int { countLock.withLock { made } }
    nonisolated(unsafe) private static var made = 0
    private static let countLock = NSLock()
    private static func count() { countLock.withLock { made += 1 } }

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: RenderGraph.sourcePixelFormats.map { NSNumber(value: $0) },
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    var supportsHDRSourceFrames: Bool { true }
    var supportsWideColorSourceFrames: Bool { true }
    /// The shader converts every source frame itself (FrameSpace), so
    /// AVFoundation must hand them over as stored. Without this it converts
    /// most frames to a space of its choosing, all but the first of each
    /// decode session, and tags them alike (measured).
    var canConformColorOfSourceFrames: Bool { true }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? LayerInstruction,
              let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "bombilla.render", code: 1))
            return
        }
        tag(output, hdr: instruction.hdr && !instruction.sdrPreview)
        // A track with no picture at this moment (a gap) is simply skipped;
        // with nothing at all the frame is black.
        var layers: [(CVPixelBuffer, RenderLayer)] = []
        var mattes: [Int: CVPixelBuffer] = [:]
        let now = time(request.compositionTime)
        var late = false
        for e in instruction.entries where e.draw {
            if let pb = e.still ?? request.sourceFrame(byTrackID: e.trackID) {
                layers.append((pb, e.layer(at: now, live: instruction.live)))
                if e.still == nil, instruction.late.isLate(pb, of: e.trackID, at: request.compositionTime) { late = true }
                if let m = e.matteTrackID, let mp = request.sourceFrame(byTrackID: m) {
                    mattes[layers.count - 1] = mp
                    if instruction.late.isLate(mp, of: m, at: request.compositionTime) { late = true }
                }
            } else {
                MissedFrames.record(request.compositionTime)
            }
            if debugRender, request.sourceFrame(byTrackID: e.trackID) == nil {
                FileHandle.standardError.write(Data("[render] no frame from track \(e.trackID) at \(request.compositionTime.seconds)\n".utf8))
            }
        }
        let out = Unchecked(output)
        let seed = Float(request.compositionTime.seconds.truncatingRemainder(dividingBy: 1000))
        let wrong = late && instruction.late.isOpen(now)
        RenderGraph.shared.render(layers, mattes: mattes, into: output, hdr: instruction.hdr, sdrPreview: instruction.sdrPreview, seed: seed) { error in
            if let error { return request.finish(with: error) }
            LateFrames.mark(out.value, late: wrong)
            instruction.late.sign(out.value)
            request.finish(withComposedVideoFrame: out.value)
            Self.count()
            if wrong { instruction.late.drew(now) } else if instruction.late.isPlayers { ShownLight.shared.drew(out.value, at: now) }
        }
    }

    private func tag(_ pb: CVPixelBuffer, hdr: Bool) {
        let tags: [(CFString, CFString)] = hdr ? [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020),
        ] : [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (k, v) in tags { CVBufferSetAttachment(pb, k, v, .shouldPropagate) }
        if !hdr, let space = Self.videoSpace {
            CVBufferSetAttachment(pb, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        } else {
            CVBufferRemoveAttachment(pb, kCVImageBufferCGColorSpaceKey)
        }
    }

    /// Rec.709 as macOS shows video files in it (gamma 1.961). It has to be
    /// attached: from the three tags alone the player reads a compositor's
    /// frames with the camera curve (gray 8 showed as 20 where a plain player
    /// and CapCut show 4 to 7, measured on screen).
    private static let videoSpace: CGColorSpace? = CVImageBufferCreateColorSpaceFromAttachments([
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    ] as CFDictionary)?.takeRetainedValue()
}
