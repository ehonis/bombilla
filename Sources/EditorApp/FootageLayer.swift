import AppKit
import EditorCore
import EditorKit
import MediaEngine

extension FootageItem {
    var symbol: String {
        switch asset.layer?.engine {
        case .text: "textformat"
        case .shape: "square.on.circle"
        case .html: "square.on.circle"
        case .script, nil: sound ? "waveform" : asset.isImage ? "photo" : "film"
        }
    }

    var layerType: String? {
        guard let layer = asset.layer else { return nil }
        switch layer.engine {
        case .text: return "Text layer"
        case .shape: return "Shape layer"
        case .html: return "Graphic"
        case .script:
            switch layer.output {
            case .audio: return "Sound layer"
            case .frames: return "Animation layer"
            case .video: return "Video layer"
            case .still: return "Picture layer"
            }
        }
    }
}

extension FootageTile {
    /// Only native drawings are made on demand. Browsing a library must
    /// never run a script or open a page to get its picture.
    func showLayer() {
        guard let layer = item.asset.layer, let owner = grid?.pool?.owner,
              let p = owner.project, let package = owner.window?.representedURL else { return }
        let asset = item.asset, engine = owner.runtime.media
        loading?.cancel()
        loading = Task { [weak self] in
            if layer.isNative {
                let drawn = try? await engine.layers.frame(asset, params: p.resolvedParams(asset), at: 0, project: p.id, package: package)
                if !Task.isCancelled { self?.keep(drawn.flatMap { Self.small($0.0) }) }
                return
            }
            let pieces = await engine.layers.pieces(asset, in: p, package: package)
            let fps = max(1, asset.info.video?.frameRate ?? 1)
            let middle = asset.info.duration.seconds * fps / 2
            let failed = if case .failed = owner.layerStates[asset.id] { true } else { false }
            let available = pieces.filter { $0.current != nil || $0.stale != nil && !failed }
            guard !Task.isCancelled else { return }
            guard let part = available.min(by: {
                abs(Double($0.from + $0.to) / 2 - middle) < abs(Double($1.from + $1.to) / 2 - middle)
            }), let url = part.current ?? part.stale else { if failed { self?.keep(nil) }; return }
            if layer.output == .audio {
                var file = asset
                file.path = url.path
                file.fingerprint = file.path
                let levels = try? await AnalysisTools.levels.envelope(for: file)
                guard !Task.isCancelled else { return }
                self?.samples = levels?.peakDB
                self?.needsDisplay = true
            } else {
                self?.render = (url, Double(part.to - part.from) / (2 * fps))
                self?.grid?.pictures()
            }
        }
    }

    /// Its picture from now on. The one of what it was before a change goes, also when there is none
    /// of what it is now.
    private func keep(_ picture: CGImage?) {
        if picture == nil { render = nil }
        image = picture
        grid?.pool?.drawn[item.id] = picture
        needsDisplay = true
    }

    private static func small(_ image: CGImage) -> CGImage? {
        let scale = min(1, 256 / CGFloat(max(image.width, image.height)))
        let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }
}
