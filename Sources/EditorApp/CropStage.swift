import AppKit
import EditorCore
import MediaEngine

/// What the player shows while a clip is cropped on the picture: that clip
/// alone, whole, straight in the middle, with room around it for the handles.
/// Its place does not depend on the crop, so an edge goes where the pointer
/// goes and the others stand still. Only ever a preview: the project never
/// holds any of it.
struct CropStage {
    let project: Project
    let place: PicturePlace

    /// `room` is the free space beside and above the picture, as fractions of the canvas.
    init?(_ p: Project, clip id: EntityID, at t: Time, room: CGSize) {
        guard let (ti, ci) = try? p.locate(clip: id), case var c = p.tracks[ti].clips[ci],
              let v = p.media.first(where: { $0.id == c.asset })?.info.video else { return nil }
        var tr = Transform.identity
        // It stays turned as it is: footage shot upside down is cropped the right way up.
        tr.rotation = c.animated(at: t).transform.rotation
        let aspect = Double(v.width) / Double(max(1, v.height))
        let whole = PicturePlace(tr, aspect: aspect, canvas: p.settings)
        let r = tr.rotation * .pi / 180, w = whole.size.width, h = whole.size.height
        tr.scale = min(whole.canvas.width * (1 - 2 * room.width) / (abs(w * cos(r)) + abs(h * sin(r))),
                       whole.canvas.height * (1 - 2 * room.height) / (abs(w * sin(r)) + abs(h * cos(r))))
        (c.transform, c.keyframes, c.effects, c.opacity, c.mask) = (tr, [:], [], 1, nil)
        var out = p
        out.tracks = [p.tracks[ti]]
        out.tracks[0].clips = [c]
        out.tracks[0].hidden = false
        project = out
        place = PicturePlace(tr, aspect: aspect, canvas: p.settings)
    }

    /// The crop after a side was moved by `d` (a fraction of the picture, more
    /// is cut when positive). With `both` the side across from it moves as far:
    /// one distance, stopped by whichever side can go no further.
    static func moved(_ side: Double, _ across: Double, by d: Double, both: Bool) -> (side: Double, across: Double) {
        // Something of the picture always stays.
        let most = max(0.98, side + across)
        if both {
            let by = max(-min(side, across), min(d, (most - side - across) / 2))
            return (side + by, across + by)
        }
        return (min(most - across, max(0, side + d)), across)
    }
}
