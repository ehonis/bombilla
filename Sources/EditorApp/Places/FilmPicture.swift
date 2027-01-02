import AppKit
import MediaEngine
import SwiftUI

enum FilmPicture {
    /// A still of a finished file, or nil where there is none to read.
    static func make(_ path: String, size: CGFloat = 240) async -> NSImage? {
        (try? await FinishedStill.make(path, size: size)).map { NSImage(cgImage: $0, size: .zero) }
    }
}

/// A small square of a film, for lists. It reads the file once it is on screen.
struct FilmThumb: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Thumbnail(image: image, tall: false, small: true)
            .accessibilityHidden(true)
            .task(id: path) { image = path.isEmpty ? nil : await FilmPicture.make(path, size: 160) }
    }
}
