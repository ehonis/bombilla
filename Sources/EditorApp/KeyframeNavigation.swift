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

    var previous: Time?
    var next: Time?
    var here: [Hit] = []

    init(_ clips: [Clip], at playhead: Time, rate: FrameRate) {
        let head = playhead.snapped(to: rate)
        for clip in clips {
            for property in KeyframeProperty.allCases {
                guard let keys = clip.keyframes[property.rawValue] else { continue }
                for key in keys where key.time >= clip.sourceStart && key.time <= clip.sourceEnd {
                    let ticks = Double((key.time - clip.sourceStart).ticks) / clip.speed
                    let t = (clip.start + Time(ticks: Int64(ticks.rounded()))).snapped(to: rate)
                    if t == head {
                        here.append(Hit(clip: clip.id, property: property, key: key))
                    } else if t < head {
                        previous = Time.max(previous ?? t, t)
                    } else {
                        next = Time.min(next ?? t, t)
                    }
                }
            }
        }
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
        Task { await owner?.runTool("player.seek", .object(["time": .number(t.seconds)])) }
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
        let value = keys.here.first?.key.easing ?? new
        easing.selectedIndex = keys.here.allSatisfy { $0.key.easing == value } ? Keyframe.Easing.allCases.firstIndex(of: value) : nil
    }
}
