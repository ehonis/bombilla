import EditorKit
import Foundation
import Testing

struct DiskTests {
    @Test func aLinkOntoTheCardLeavesWithIt() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let card = root.appendingPathComponent("Card"), link = root.appendingPathComponent("link")
        try fm.createDirectory(at: card, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = link.appendingPathComponent("clip.mov")
        try fm.createSymbolicLink(at: link, withDestinationURL: card)
        try Data().write(to: file)
        Disks.leaving(card.path)
        defer { Disks.stayed(card.path) }
        #expect(Disks.isLeaving(file.path))
        Disks.stayed(card.path)
        try fm.removeItem(at: link)
        try fm.createDirectory(at: link, withIntermediateDirectories: false)
        try Data().write(to: file)
        Disks.leaving(card.path)
        #expect(!Disks.isLeaving(file.path))
    }

    @Test func earlierEjectCannotBringBackTheSameCard() {
        let volume = "/Volumes/\(UUID())", file = volume + "/DCIM/clip.mov"
        defer { Disks.stayed(volume) }
        let first = Disks.leaving(volume)
        Disks.stayed(volume)  // out, then mounted at the same path
        let next = Disks.leaving(volume)
        // The first attempt's fallback fires while macOS is unmounting again.
        #expect(!Disks.stayed(volume, attempt: first))
        #expect(Disks.isLeaving(file))
        #expect(!Disks.isLeaving(volume + " 1/DCIM/clip.mov"))
        #expect(Disks.stayed(volume, attempt: next))
        #expect(!Disks.isLeaving(file))
    }
}
