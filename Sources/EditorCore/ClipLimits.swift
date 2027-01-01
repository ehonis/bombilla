/// What the values of a clip may be: asked by the commands that set one of
/// them, and by `clip.paste`, which takes whole clips.
enum ClipLimits {
    static func speed(_ v: Double) throws {
        guard (0.05...100).contains(v) else { throw EditorError.invalid("speed must be between 0.05 and 100", parameter: "speed") }
    }

    static func gain(_ v: Double) throws {
        guard (-60...24).contains(v) else { throw EditorError.invalid("gainDB must be between -60 and 24", parameter: "gainDB") }
    }

    static func fades(of c: Clip) throws {
        guard c.fadeIn.ticks >= 0, c.fadeOut.ticks >= 0, c.fadeIn + c.fadeOut <= c.duration else {
            throw EditorError.invalid("fades of clip \(c.id) must not be negative or longer than the clip together (\(c.duration.seconds) s)")
        }
    }

    static func scale(_ v: Double) throws {
        guard (0.01...100).contains(v) else { throw EditorError.invalid("scale must be between 0.01 and 100", parameter: "scale") }
    }

    static func opacity(_ v: Double) throws {
        guard (0...1).contains(v) else { throw EditorError.invalid("opacity must be between 0 and 1", parameter: "opacity") }
    }

    static func crop(_ v: Double, _ name: String) throws {
        guard (0..<1).contains(v) else { throw EditorError.invalid("\(name) must be at least 0 and below 1", parameter: name) }
    }

    static func crops(_ t: Transform, of clip: EntityID) throws {
        guard t.cropLeft + t.cropRight < 1, t.cropTop + t.cropBottom < 1 else { throw EditorError.invalid("the crop would leave nothing of clip \(clip)") }
    }

    private static let mask: [String: ClosedRange<Double>] = ["x": -4...5, "y": -4...5, "width": 0.001...8, "height": 0.001...8, "radius": 0...0.5, "feather": 0...1]

    static func mask(_ v: Double, _ name: String) throws {
        let range = mask[name]!
        guard range.contains(v) else { throw EditorError.invalid("\(name) must be between \(range.lowerBound) and \(range.upperBound)", parameter: name) }
    }

    static func mask(_ m: Mask) throws {
        for (v, name) in [(m.x, "x"), (m.y, "y"), (m.width, "width"), (m.height, "height"), (m.radius, "radius"), (m.feather, "feather")] { try mask(v, name) }
    }

    static func effect(_ e: EffectInstance) throws {
        if e.kind != .filter, (e.duration?.ticks ?? 0) <= 0 { throw EditorError.invalid("\(e.kind.rawValue) effects need a duration", parameter: "duration") }
    }

    /// Sorted keyframes of one property.
    static func keyframes(_ ks: [Keyframe], of property: KeyframeProperty) throws {
        for k in ks {
            guard k.value.isFinite else { throw EditorError.invalid("keyframe values must be numbers", parameter: "keyframes") }
            switch property {
            case .scale where k.value <= 0: throw EditorError.invalid("scale must be above 0", parameter: "keyframes")
            case .opacity where k.value < 0 || k.value > 1: throw EditorError.invalid("opacity is 0 to 1", parameter: "keyframes")
            default: break
            }
        }
        for (a, b) in zip(ks, ks.dropFirst()) where a.time == b.time {
            throw EditorError.invalid("two keyframes at \(a.time.seconds) s (source time)", parameter: "keyframes")
        }
    }
}

extension Clip {
    /// Without what only a picture has. A sound track shows none of it, but a
    /// clip that was moved there still carries it.
    var soundOnly: Clip {
        var c = self
        (c.transform, c.opacity, c.look, c.effects, c.keyframes, c.mask, c.uncovered) = (.identity, 1, nil, [], [:], nil, false)
        return c
    }
}

extension Project {
    /// A clip that comes in whole follows the same rules as one made step by
    /// step: whoever sends it may have written it by hand.
    func checkWhole(_ c: Clip, on track: Track) throws {
        do {
            let a = try asset(c.asset), frame = settings.frameRate.frameDuration
            try checkAsset(a, fits: track.kind)
            guard c.start >= .zero else { throw EditorError.invalid("it would start before 0 s") }
            guard c.duration >= frame else { throw EditorError.invalid("it is shorter than one frame") }
            // A clip may show the last frame of a file a little longer than it is.
            guard c.sourceStart >= .zero, c.sourceDuration > .zero, c.sourceEnd <= a.info.duration + frame else {
                throw EditorError.invalid("\(c.sourceStart.seconds)-\(c.sourceEnd.seconds) s is not inside \(a.name), which is \(a.info.duration.seconds) s long")
            }
            try ClipLimits.gain(c.gainDB)
            try ClipLimits.fades(of: c)
            if track.kind == .audio, c != c.soundOnly {
                throw EditorError.invalid("\(track.name) is a sound track: leave out its transform, opacity, look, effects, keyframes, mask and uncovered, or paste it on a picture track")
            }
            let t = c.transform
            try ClipLimits.opacity(c.opacity)
            try ClipLimits.scale(t.scale)
            guard t.x.isFinite, t.y.isFinite, t.rotation.isFinite else { throw EditorError.invalid("x, y and rotation must be numbers") }
            for (v, name) in [(t.cropLeft, "cropLeft"), (t.cropTop, "cropTop"), (t.cropRight, "cropRight"), (t.cropBottom, "cropBottom")] { try ClipLimits.crop(v, name) }
            try ClipLimits.crops(t, of: c.id)
            if let m = c.mask { try ClipLimits.mask(m) }
            for e in c.effects {
                try ClipLimits.effect(e)
                guard e.params.values.allSatisfy(\.isFinite) else { throw EditorError.invalid("the values of effect \(e.effect) must be numbers") }
            }
            for (name, ks) in c.keyframes {
                guard let property = KeyframeProperty(rawValue: name) else { throw EditorError.invalid("there is no property \(name) to animate; they are \(KeyframeProperty.allCases.map(\.rawValue).joined(separator: ", "))") }
                guard !ks.isEmpty, zip(ks, ks.dropFirst()).allSatisfy({ $0.time <= $1.time }) else { throw EditorError.invalid("keyframes of \(name) must be in order of time, at least one") }
                try ClipLimits.keyframes(ks, of: property)
            }
        } catch var e as EditorError {
            e.message = "clip \(c.id): \(e.message)"
            throw e
        }
    }

    /// Adds a look that comes in whole, from a profile or with a clip. It may
    /// have been edited by hand: the same rules as for the sliders and colors
    /// set one by one.
    mutating func addLook(_ l: Look, taken: (EntityID) -> Bool) throws {
        for id in [l.id] + l.picked.map(\.id) {
            try checkNewID(id)
            if taken(id) { throw EditorError(.conflict, "id \(id) is already used", parameter: "id") }
        }
        try l.checkWhole()
        looks.append(l)
    }
}
