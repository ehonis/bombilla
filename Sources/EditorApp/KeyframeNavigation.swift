import AppKit
import EditorCore
import EditorKit

/// Keyframes live in the source file. The player seeks to project frames,
/// so use those same frames for the arrows, diamonds and easing.
struct KeyframeNavigation {
    struct Hit {
        let clip: EntityID
        let property: KeyframeProperty
        let key: Keyframe
    }

    private let head: Time
    private let rate: FrameRate
    var previous: Time?
    var next: Time?
    var here: [Hit] = []
    /// The same by clip and property: with many clips selected every one of them asks.
    private struct Spot: Hashable {
        let clip: EntityID, property: KeyframeProperty
    }
    private var found: [Spot: Keyframe] = [:]

    init(_ clips: [Clip], at playhead: Time, rate: FrameRate) {
        self.rate = rate
        head = playhead.snapped(to: rate)
        for clip in clips {
            let frame = moment(clip), last = clip.end - rate.frameDuration
            for property in KeyframeProperty.allCases {
                guard let keys = clip.keyframes[property.rawValue] else { continue }
                var matched = false
                for key in keys where key.time >= clip.sourceStart && key.time <= clip.sourceEnd {
                    let ticks = Double((key.time - clip.sourceStart).ticks) / clip.speed
                    let snapped = (clip.start + Time(ticks: Int64(ticks.rounded()))).snapped(to: rate)
                    let t = Time.min(snapped, last)
                    // Keys are in source order. An end key shares the last visible
                    // frame only when that frame has no key of its own.
                    if t == frame, snapped == t || !matched {
                        here.append(Hit(clip: clip.id, property: property, key: key))
                        let spot = Spot(clip: clip.id, property: property)
                        if found[spot] == nil { found[spot] = key }
                        matched = true
                    }
                    if t < head {
                        previous = Time.max(previous ?? t, t)
                    } else if t > head {
                        next = Time.min(next ?? t, t)
                    }
                }
            }
        }
    }

    /// Each selected clip has its own nearest visible frame. Only the arrows
    /// count from the real playhead, even when it is outside the clip.
    func moment(_ clip: Clip) -> Time {
        Time.max(clip.start, Time.min(head, clip.end - rate.frameDuration))
    }

    var commonEasing: Keyframe.Easing? {
        guard let first = here.first?.key.easing, here.allSatisfy({ $0.key.easing == first }) else { return nil }
        return first
    }

    func key(_ property: KeyframeProperty, of clip: Clip) -> Keyframe? {
        found[Spot(clip: clip.id, property: property)]
    }

    /// An end key can differ from the last frame drawn. Show and edit the key itself.
    func value(_ property: KeyframeProperty, of clip: Clip, animated: Double) -> Double {
        key(property, of: clip)?.value ?? animated
    }

    /// Keep the exact source time of a key between film frames after a speed change.
    func keyframe(_ value: Double, _ property: KeyframeProperty, of clip: Clip, easing: Keyframe.Easing) -> [String: JSONValue] {
        let key = key(property, of: clip)
        let time = key?.time ?? clip.sourceTime(at: moment(clip))
        return ["clip": .string(clip.id.raw), "property": .string(property.rawValue), "timeBase": .string("source"), "merge": .bool(true),
                "keyframes": .array([.object(["time": .number(time.seconds), "value": .number(value), "easing": .string((key?.easing ?? easing).rawValue)])])]
    }

    func changes(to easing: Keyframe.Easing) -> [(String, [String: JSONValue])] {
        here.compactMap { hit in
            guard hit.key.easing != easing else { return nil }
            return ("clip.setKeyframes", ["clip": .string(hit.clip.raw), "property": .string(hit.property.rawValue),
                "timeBase": .string("source"), "merge": .bool(true), "keyframes": .array([.object([
                    "time": .number(hit.key.time.seconds), "value": .number(hit.key.value), "easing": .string(easing.rawValue),
                ])])])
        }
    }
}

extension EffectsInspectorView {
    var navigation: KeyframeNavigation {
        KeyframeNavigation(clips, at: playhead, rate: project?.settings.frameRate ?? .fps30)
    }

    func stepKey(_ forward: Bool) {
        let keys = navigation
        guard let t = forward ? keys.next : keys.previous else { return }
        owner?.timeline.go(to: t)
        // While it plays with Follow on, the timeline goes along by itself.
        if owner?.runtime.player.isPlaying != true { owner?.timeline.revealDestination(t) }
    }
}

extension PlaceControls {
    func showKeys(_ keys: KeyframeNavigation, new: Keyframe.Easing) {
        previous.isEnabled = keys.previous != nil
        next.isEnabled = keys.next != nil
        let n = keys.here.count
        let text = n == 0 ? "New keys" : n == 1 ? "1 key" : "\(n) keys"
        if scope.stringValue != text {
            scope.stringValue = text
            easing.setAccessibilityLabel("Easing for " + text.lowercased())
        }
        let value = keys.here.isEmpty ? new : keys.commonEasing
        easing.selectedIndex = value.flatMap { Keyframe.Easing.allCases.firstIndex(of: $0) }
    }
}
