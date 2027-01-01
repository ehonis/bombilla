import EditorKit
import Foundation
import Testing

struct DiskTests {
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
