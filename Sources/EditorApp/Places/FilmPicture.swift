import AppKit
import EditorKit
import MediaEngine
import Posting
import SwiftUI

@MainActor enum FilmPicture {
    private struct Key: Hashable { var path: String, mark: String, size: CGFloat }
    /// Also what had none, which is not tried again until the file is another one.
    private static var made: [Key: NSImage?] = [:]

    /// A still of a finished file, or nil where there is none to read. With a `mark`, only of that
    /// file and not of another one that took its place.
    static func make(_ path: String, mark: String? = nil, size: CGFloat = 240) async -> NSImage? {
        func now() async -> String? { await PatientReads.shared.ask(PatientReads.disk(path)) { try? Editor.mark(URL(fileURLWithPath: path)) } ?? nil }
        guard let found = await now(), mark.map({ Editor.fits(found, $0) }) ?? true else { return nil }
        let key = Key(path: path, mark: found, size: size)
        if let there = made[key] { return there }
        let image = (try? await FinishedStill.make(path, size: size)).map { NSImage(cgImage: $0, size: .zero) }
        guard await now() == found else { return nil }
        if made.count > 500 { made = [:] }
        made[key] = .some(image)
        return image
    }
}

/// A small square of a post's film, for lists. Of one that was sent only while the file is still
/// what went out.
struct FilmThumb: View {
    let part: Part?
    @State private var image: NSImage?

    var body: some View {
        Thumbnail(image: image, tall: false, small: true)
            .accessibilityHidden(true)
            .task(id: "\(part?.file ?? "") \(part?.fingerprint ?? "")") {
                while !Task.isCancelled {
                    var new: NSImage?
                    if let part, !part.file.isEmpty, part.state == .draft || part.fingerprint != nil { new = await FilmPicture.make(part.file, mark: part.fingerprint, size: 160) }
                    guard !Task.isCancelled else { return }
                    if new !== image { image = new }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
    }
}
