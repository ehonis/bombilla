// Commands on code layers, masks, anchors, credits and versions.

/// Replaces a layer's code, controls or finished file. Made by the tools that
/// store the files first.
public struct PutLayer: EditorCommand {
    public static let name = "layer.put"
    public static let spec = CommandSpec(short: "update code layer", badge: "Layer", "Replace what a layer is made of.", exposedAsTool: false)

    public var id: EntityID
    public var layer: CodeLayer
    public var info: MediaInfo
    public var name: String?

    public init(id: EntityID, layer: CodeLayer, info: MediaInfo, name: String? = nil) {
        self.id = id
        self.layer = layer
        self.info = info
        self.name = name
    }

    public func apply(to p: inout Project) throws {
        let i = try p.layerIndex(id)
        try layer.validate()
        var a = p.media[i]
        a.layer = layer
        a.info = info
        if let name { a.name = name }
        for t in p.tracks {
            for c in t.clips where c.asset == id {
                try p.checkAsset(a, fits: t.kind)
                if c.sourceEnd > info.duration {
                    throw EditorError(.conflict, "clip \(c.id) shows the layer up to \(c.sourceEnd.seconds) s; trim it before the layer gets shorter than that")
                }
            }
        }
        p.media[i] = a
    }
}

public struct SetLayerParams: EditorCommand {
    public static let name = "layer.setParams"
    public static let spec = CommandSpec(short: "adjust layer", badge: "Layer", "Set controls of a layer: text, numbers, colors, times, choices and files. Only this layer renders again.", [
        Parameter("id", .id, "Layer id", required: true),
        Parameter("values", .object, "New values by control name, for example {\"headline\": \"Hello\", \"size\": 120}", required: true),
    ])

    public var id: EntityID
    public var values: [String: ParamValue]

    public init(id: EntityID, values: [String: ParamValue]) {
        self.id = id
        self.values = values
    }

    public func apply(to p: inout Project) throws {
        let i = try p.layerIndex(id)
        var layer = p.media[i].layer!
        for (name, v) in values.sorted(by: { $0.key < $1.key }) {
            let k = try layer.paramIndex(name)
            layer.params[k].value = try layer.params[k].checked(v, files: layer.files)
            layer.params[k].marker = nil   // set by hand: it no longer follows
        }
        p.media[i].layer = layer
    }
}

public struct LinkLayerParam: EditorCommand {
    public static let name = "layer.linkParam"
    public static let spec = CommandSpec(short: "link layer control", badge: "Layer", "Make a time control of a layer follow a marker, so what happens at that time stays on the marker when it or the clip moves. Omit marker to let go; the time stays where it is.", [
        Parameter("id", .id, "Layer id", required: true),
        Parameter("param", .string, "Name of a time control", required: true),
        Parameter("marker", .id, "Marker id"),
    ])

    public var id: EntityID
    public var param: String
    public var marker: EntityID?

    public init(id: EntityID, param: String, marker: EntityID? = nil) {
        self.id = id
        self.param = param
        self.marker = marker
    }

    public func apply(to p: inout Project) throws {
        let i = try p.layerIndex(id)
        let k = try p.media[i].layer!.paramIndex(param)
        guard p.media[i].layer!.params[k].kind == .time else { throw EditorError.invalid("\(param) is not a time", parameter: "param") }
        if let marker, !p.markers.contains(where: { $0.id == marker }) { throw EditorError.notFound("marker", marker) }
        if marker == nil { p.media[i].layer!.params[k].value = p.resolvedParams(p.media[i])[k].value }
        p.media[i].layer!.params[k].marker = marker
    }
}

public struct SetMarker: EditorCommand {
    public static let name = "marker.set"
    public static let spec = CommandSpec(short: "update marker", badge: "Marker", "Move or rename a marker. Clips anchored to it move with it, and layer times that follow it change with it, so a sound and the animation it belongs to stay together.", [
        Parameter("id", .id, "Marker id", required: true),
        Parameter("time", .seconds, "New timeline time"),
        Parameter("name", .string, "New text"),
    ])

    public var id: EntityID
    public var time: Time?
    public var name: String?

    public init(id: EntityID, time: Time? = nil, name: String? = nil) {
        self.id = id
        self.time = time
        self.name = name
    }

    public mutating func prepare(in p: Project) throws {
        if let time { self.time = try p.snap(time, "time") }
    }

    public func apply(to given: inout Project) throws {
        var p = given
        guard let i = p.markers.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("marker", id) }
        if let name { p.markers[i].name = name }
        if let time {
            // Clips stand on the frame grid; a marker set before the frame
            // rate changed may not.
            let by = (time - p.markers[i].time).snapped(to: p.settings.frameRate)
            var m = p.markers.remove(at: i)
            m.time = time
            p.markers.insert(m, at: p.markers.firstIndex { $0.time > time } ?? p.markers.count)
            for t in p.tracks.indices {
                let moved = p.tracks[t].clips.filter { $0.anchor == id }
                guard !moved.isEmpty, by != .zero else { continue }
                try p.tracks[t].ensureUnlocked()
                p.tracks[t].remove(Set(moved.map(\.id)), ripple: false)
                for var c in moved {
                    c.start = c.start + by
                    guard c.start >= .zero else { throw EditorError.invalid("clip \(c.id) is anchored to the marker and would start before 0 s", parameter: "time") }
                    try p.tracks[t].place(c)
                }
            }
        }
        given = p
    }
}

public struct SetClipAnchor: EditorCommand {
    public static let name = "clip.setAnchor"
    public static let spec = CommandSpec(short: "anchor clip", badge: "Anchor", "Anchor clips to a marker: when the marker moves, they move with it. Omit marker to let them go.", [
        Parameter("ids", .array(.id), "Clip ids", required: true),
        Parameter("marker", .id, "Marker id"),
    ])

    public var ids: [EntityID]
    public var marker: EntityID?

    public init(ids: [EntityID], marker: EntityID? = nil) {
        self.ids = ids
        self.marker = marker
    }

    public func apply(to p: inout Project) throws {
        if let marker, !p.markers.contains(where: { $0.id == marker }) { throw EditorError.notFound("marker", marker) }
        for (t, indexes) in try p.clipsByTrack(ids) {
            try p.tracks[t].ensureUnlocked()
            for i in indexes { p.tracks[t].clips[i].anchor = marker }
        }
    }
}

public struct SetClipMask: EditorCommand {
    public static let name = "clip.setMask"
    public static let spec = CommandSpec(short: "edit mask", badge: "Mask", "Show only part of clips' pictures through a shape on the canvas. Omitted values stay as they are; the first mask of a clip starts as the whole canvas.", [
        Parameter("ids", .array(.id), "Clip ids", required: true),
        Parameter("shape", .oneOf(Mask.Shape.allCases.map(\.rawValue)), "rectangle or ellipse"),
        Parameter("x", .number, "Center across the canvas, 0 to 1"),
        Parameter("y", .number, "Center down the canvas, 0 to 1"),
        Parameter("width", .number, "Fraction of the canvas width"),
        Parameter("height", .number, "Fraction of the canvas height"),
        Parameter("radius", .number, "Corner radius, as a fraction of the shorter side, 0 to 0.5"),
        Parameter("feather", .number, "Width of the soft edge, as a fraction of the canvas width, 0 to 1"),
        Parameter("invert", .boolean, "Hide the inside instead"),
        Parameter("remove", .boolean, "true: take the mask away"),
    ])

    public var ids: [EntityID]
    public var shape: Mask.Shape?
    public var x: Double?
    public var y: Double?
    public var width: Double?
    public var height: Double?
    public var radius: Double?
    public var feather: Double?
    public var invert: Bool?
    public var remove: Bool?

    public init(ids: [EntityID]) { self.ids = ids }

    public func apply(to p: inout Project) throws {
        for (v, name) in [(x, "x"), (y, "y"), (width, "width"), (height, "height"), (radius, "radius"), (feather, "feather")] {
            if let v { try ClipLimits.mask(v, name) }
        }
        for (t, indexes) in try p.clipsByTrack(ids) {
            try p.tracks[t].ensureUnlocked()
            guard p.tracks[t].kind != .audio else { throw EditorError.invalid("clips on audio tracks have no picture") }
            for i in indexes {
                if remove == true { p.tracks[t].clips[i].mask = nil; continue }
                var m = p.tracks[t].clips[i].mask ?? Mask()
                if let shape { m.shape = shape }
                if let x { m.x = x }
                if let y { m.y = y }
                if let width { m.width = width }
                if let height { m.height = height }
                if let radius { m.radius = radius }
                if let feather { m.feather = feather }
                if let invert { m.invert = invert }
                p.tracks[t].clips[i].mask = m
            }
        }
    }
}

public struct SetMediaCredit: EditorCommand {
    public static let name = "media.setCredit"
    public static let spec = CommandSpec(short: "update credit", badge: "Credit", "Write down where a music track, sound or stock clip came from and its license. Omitted values stay; an empty text clears one.", [
        Parameter("id", .id, "Media asset id", required: true),
        Parameter("title", .string, "Title of the work"),
        Parameter("author", .string, "Who made it"),
        Parameter("source", .string, "Where it was found, usually a link"),
        Parameter("license", .string, "For example CC BY 4.0, or the plan it is licensed under"),
        Parameter("note", .string, "Anything else, for example the text that must appear in the post"),
    ])

    public var id: EntityID
    public var title: String?
    public var author: String?
    public var source: String?
    public var license: String?
    public var note: String?

    public init(id: EntityID, title: String? = nil, author: String? = nil, source: String? = nil, license: String? = nil, note: String? = nil) {
        self.id = id
        self.title = title
        self.author = author
        self.source = source
        self.license = license
        self.note = note
    }

    public func apply(to p: inout Project) throws {
        guard let i = p.media.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("media asset", id) }
        var c = p.media[i].credit ?? Credit()
        func set(_ key: WritableKeyPath<Credit, String?>, _ v: String?) { if let v { c[keyPath: key] = v.isEmpty ? nil : v } }
        set(\.title, title); set(\.author, author); set(\.source, source); set(\.license, license); set(\.note, note)
        p.media[i].credit = c.isEmpty ? nil : c
    }
}

// MARK: versions

public struct AddVersion: EditorCommand {
    public static let name = "version.add"
    public static let spec = CommandSpec(short: "add version", badge: "Version", "Make another version of the edit (A, B, C...) and go on in it. It starts as a copy; timeline, markers, looks, canvas and layer settings are its own, imported files are shared. Nothing is rendered or copied on disk.", [
        Parameter("name", .string, "Name; default the next letter"),
        Parameter("id", .id, "Id for the new version; one is made if omitted"),
    ])

    public var name: String?
    public var id: EntityID?
    /// Becomes `Version.made`. Always drawn anew, whatever a caller sent: done twice, only what is applied counts.
    public var idSeed: String?
    /// Id of the version the edit so far becomes, the first time. One that was left of others keeps its own.
    private func firstID(_ id: EntityID) -> EntityID { EntityID(id.raw + "_before") }

    public init(name: String? = nil, id: EntityID? = nil) {
        self.name = name
        self.id = id
    }

    public mutating func prepare(in p: Project) throws {
        if let id {
            // Only asked here, so that a journal from before replays as it was.
            guard !id.raw.hasSuffix("_before") else { throw EditorError.invalid("an id that ends in _before is kept for the version the edit so far becomes; choose another or leave it out", parameter: "id") }
            try requireUnusedID(id, in: p)
        } else { id = .random("version") }
        if p.versions.isEmpty, p.lastVersion == nil { try requireUnusedID(firstID(id!), in: p) }
        idSeed = IDGenerator.newSeed()
    }

    public func apply(to p: inout Project) throws {
        if p.versions.isEmpty {
            p.versions = [Version(id: p.lastVersion ?? firstID(id!), made: p.lastMade, name: "A", state: p.versionState)]
            (p.version, p.lastVersion, p.lastMade) = (p.versions[0].id, nil, nil)
        }
        guard p.versions.count < 26 else { throw EditorError.invalid("a project holds up to 26 versions; remove one first") }
        let used = Set(p.versions.map(\.name))
        let letter = (0..<26).map { String(UnicodeScalar(65 + UInt8($0))) }.first { !used.contains($0) }
        p.keepVersion()
        p.versions.append(Version(id: id!, made: idSeed, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? letter ?? "New", state: p.versionState))
        p.version = id
    }
}

public struct SwitchVersion: EditorCommand {
    public static let name = "version.switch"
    public static let spec = CommandSpec(short: "switch version", badge: "Version", "Go to another version of the edit. The one left stays as it is.", [
        Parameter("id", .id, "Version id", required: true),
    ])

    public var id: EntityID

    public init(id: EntityID) { self.id = id }

    public func apply(to p: inout Project) throws {
        guard let v = p.versions.first(where: { $0.id == id }) else { throw EditorError.notFound("version", id) }
        guard id != p.version else { return }
        p.keepVersion()
        p.versionState = v.state
        p.version = id
    }
}

public struct RenameVersion: EditorCommand {
    public static let name = "version.rename"
    public static let spec = CommandSpec(short: "rename version", badge: "Version", "Rename a version.", [
        Parameter("id", .id, "Version id", required: true),
        Parameter("name", .string, "New name", required: true),
    ])

    public var id: EntityID
    public var name: String

    public init(id: EntityID, name: String) {
        self.id = id
        self.name = name
    }

    public func apply(to p: inout Project) throws {
        guard let i = p.versions.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("version", id) }
        guard !name.isEmpty else { throw EditorError.invalid("a version needs a name", parameter: "name") }
        p.versions[i].name = name
    }
}

public struct RemoveVersion: EditorCommand {
    public static let name = "version.remove"
    public static let spec = CommandSpec(short: "remove version", badge: "Version", "Remove a version other than the one being edited.", [
        Parameter("id", .id, "Version id", required: true),
    ])

    public var id: EntityID

    public init(id: EntityID) { self.id = id }

    public func apply(to p: inout Project) throws {
        guard let i = p.versions.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("version", id) }
        guard id != p.version else { throw EditorError.invalid("this version is being edited; go to another one first", parameter: "id") }
        p.versions.remove(at: i)
        if p.versions.count == 1 { (p.versions, p.version, p.lastVersion, p.lastMade) = ([], nil, p.version, p.openCut.made) }
    }
}

extension Project {
    /// Writes the edit as it is now into its version.
    mutating func keepVersion() {
        guard let i = versions.firstIndex(where: { $0.id == version }) else { return }
        versions[i].state = versionState
    }

    /// The states of the versions not being edited.
    public var otherStates: [Version.State] { versions.lazy.filter { $0.id != version }.map(\.state) }

    func layerIndex(_ id: EntityID) throws -> Int {
        guard let i = media.firstIndex(where: { $0.id == id }) else { throw EditorError.notFound("layer", id) }
        guard media[i].layer != nil else { throw EditorError.invalid("media \(id) is not a layer made by code", parameter: "id") }
        return i
    }
}

extension CodeLayer {
    func paramIndex(_ name: String) throws -> Int {
        guard let i = params.firstIndex(where: { $0.name == name }) else {
            throw EditorError.invalid("the layer has no control \"\(name)\"; it has: \(params.map(\.name).joined(separator: ", "))", parameter: name)
        }
        return i
    }
}
