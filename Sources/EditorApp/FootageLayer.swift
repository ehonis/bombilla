import AppKit
import EditorCore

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
    /// As the layer looked when it was last seen; a newer look follows if there is one.
    func showLayer() {
        let look = grid?.pool?.layers[item.id]
        (image, samples) = (look?.picture, look?.levels)
        needsDisplay = true
    }
}
