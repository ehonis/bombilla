// Makes a test video: a moving pattern with a counter bar, and a tone that
// beeps once a second. No footage, no other tools.
//
//   swift scripts/make-media.swift <out.mov> [seconds=36] [width=1080] [height=1920] [fps=30]
import AVFoundation
import CoreGraphics

let a = CommandLine.arguments
guard a.count >= 2 else { print("usage: make-media.swift <out.mov> [seconds] [width] [height] [fps]"); exit(2) }
func arg(_ i: Int, _ d: Int) -> Int { a.count > i ? Int(a[i]) ?? d : d }
let url = URL(fileURLWithPath: a[1])
let (seconds, w, h, fps) = (arg(2, 36), arg(3, 1080), arg(4, 1920), arg(5, 30))
try? FileManager.default.removeItem(at: url)

let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
let rate = 48000
let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000])
writer.add(video); writer.add(audio)
writer.startWriting(); writer.startSession(atSourceTime: .zero)

func sound(_ second: Int) -> CMSampleBuffer {
    var samples = [Int16](repeating: 0, count: rate)
    for i in 0..<rate {
        let t = Double(i) / Double(rate), gain = t < 0.12 ? 0.5 : 0.08
        samples[i] = Int16(gain * 32000 * sin(2 * .pi * (t < 0.12 ? 880 : 220) * t))
    }
    var format: CMAudioFormatDescription?
    var asbd = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2, mFramesPerPacket: 1,
        mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: rate * 2, blockAllocator: nil,
        customBlockSource: nil, offsetToData: 0, dataLength: rate * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: rate * 2)
    var out: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!,
        sampleCount: rate, presentationTimeStamp: CMTime(value: CMTimeValue(second * rate), timescale: CMTimeScale(rate)),
        packetDescriptions: nil, sampleBufferOut: &out)
    return out!
}

func waitReady(_ i: AVAssetWriterInput) {
    while !i.isReadyForMoreMediaData {
        guard writer.status == .writing else { print("failed: \(String(describing: writer.error))"); exit(1) }
        usleep(1000)
    }
}
// The writer holds one input back until the other catches up, so each has its own thread.
let sounds = Thread { for s in 0..<seconds { waitReady(audio); audio.append(sound(s)) }; audio.markAsFinished() }
sounds.start()
let total = seconds * fps
for n in 0..<total {
    waitReady(video)
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let c = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: w, height: h, bitsPerComponent: 8,
                      bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let t = Double(n) / Double(fps), (W, H) = (Double(w), Double(h))
    let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(red: 0.95, green: 0.55, blue: 0.25, alpha: 1),
                                                    CGColor(red: 0.10, green: 0.16, blue: 0.34, alpha: 1)] as CFArray, locations: nil)!
    c.drawLinearGradient(sky, start: CGPoint(x: 0, y: H * 0.35), end: CGPoint(x: 0, y: H), options: .drawsBeforeStartLocation)
    for layer in 0..<3 {   // hills passing at three speeds
        let l = Double(layer), path = CGMutablePath()
        path.move(to: .zero)
        for x in stride(from: 0.0, through: W + 20, by: 20) {
            path.addLine(to: CGPoint(x: x, y: H * (0.40 - 0.10 * l) + H * 0.05 * sin((x / W) * (5 + 2 * l) + t * (0.5 + l * 0.6))))
        }
        path.addLine(to: CGPoint(x: W + 20, y: 0)); path.closeSubpath()
        c.setFillColor(CGColor(red: 0.20 - 0.05 * l, green: 0.24 - 0.05 * l, blue: 0.30 - 0.06 * l, alpha: 1))
        c.addPath(path); c.fillPath()
    }
    c.setFillColor(CGColor(red: 1, green: 0.93, blue: 0.75, alpha: 1))
    c.fillEllipse(in: CGRect(x: W * (0.2 + 0.6 * Double(n) / Double(total)), y: H * 0.62, width: W * 0.14, height: W * 0.14))
    c.fill(CGRect(x: 0, y: 0, width: W * Double(n + 1) / Double(total), height: H * 0.006))   // how far in
    CVPixelBufferUnlockBaseAddress(pb!, [])
    adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: CMTimeScale(fps)))
}
video.markAsFinished()
while !sounds.isFinished { usleep(1000) }
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else { print("failed: \(String(describing: writer.error))"); exit(1) }
print("made: \(url.path) (\(seconds) s, \(w)x\(h), \(fps) fps)")
