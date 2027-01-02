/// The accent in the film: the colors of layers that follow it.
extension Project {
    /// A color of a layer that is the accent, and what it holds now.
    public struct AccentUse: Equatable, Sendable {
        public var layer: EntityID, param: String, color: String
    }

    /// Every color control named `accent`, and every one that holds a color of
    /// the accent saved now.
    public var accentUses: [AccentUse] {
        media.flatMap { a in
            (a.layer?.params ?? []).compactMap { p in
                guard p.kind == .color, let c = p.value.string, p.isAccent || accent?.place(of: c) != nil else { return nil }
                return AccentUse(layer: a.id, param: p.name, color: c)
            }
        }
    }

    /// How many layers have a color that follows the accent.
    public var accentLayers: Int { Set(accentUses.map(\.layer)).count }

    /// The color most of those controls hold, for a first pick when none is
    /// saved: the film may have its accent before anybody named it.
    public var accentInFilm: String? {
        var count: [String: Int] = [:], order: [String] = []
        for u in accentUses {
            guard let c = RGBA(u.color) else { continue }
            let hex = Accent.hex(c.r * 255, c.g * 255, c.b * 255)
            if count[hex] == nil { order.append(hex) }
            count[hex, default: 0] += 1
        }
        return order.max { (count[$0]!, order.firstIndex(of: $1)!) < (count[$1]!, order.firstIndex(of: $0)!) }
    }

    /// How many layers would get another color from it.
    public func recolored(_ new: Accent) -> Int {
        var p = self
        p.recolor(from: accent, to: new)
        return zip(media, p.media).filter { $0.layer != $1.layer }.count
    }

    /// Gives every one of them the color of `new` in its place. A color that is
    /// partly see-through stays so.
    mutating func recolor(from old: Accent?, to new: Accent) {
        for i in media.indices {
            guard var layer = media[i].layer else { continue }
            for k in layer.params.indices where layer.params[k].kind == .color {
                guard let held = layer.params[k].value.string else { continue }
                let place = old?.place(of: held) ?? (layer.params[k].isAccent ? 0 : nil)
                guard let place, var c = RGBA([new.acc, new.acc2, new.c3][place]) else { continue }
                c.a = RGBA(held)?.a ?? 1
                layer.params[k].value = .text(c.hex)
            }
            media[i].layer = layer
        }
    }
}

extension LayerParam {
    var isAccent: Bool { kind == .color && name.lowercased() == "accent" }
}

extension Accent {
    /// Which of its colors this is, whatever its opacity.
    func place(of color: String) -> Int? {
        guard let c = RGBA(color) else { return nil }
        let hex = Self.hex(c.r * 255, c.g * 255, c.b * 255)
        return used.firstIndex { $0.uppercased() == hex }
    }
}
