import Foundation

/// The dotted path stays searchable and is still the key used to write.
struct SettingName {
    let group: String
    let label: String
    let unit: String

    init(_ path: String) {
        let parts = path.split(separator: ".").map(String.init)
        let key = parts.last ?? path
        let groups = ["cutRules": "Editing", "cutRules.silence": "Removing pauses", "mcp": "Agent connection",
                      "voice": "Voice recording", "hyperframes": "HyperFrames", "matte.edge": "Matte edge",
                      "matte.shadow": "Matte shadow"]
        let section = parts.dropLast().joined(separator: ".")
        group = groups[section] ?? (section.isEmpty ? "General" : parts.dropLast().map(Self.words).joined(separator: " · "))
        let names = ["segmentSeconds": "Export segment length", "chunkSeconds": "Cached section length", "sliceSeconds": "Rendered slice length",
                     "closeSeconds": "Fill gaps up to", "growSeconds": "Extend motion by", "from": "Layers casting shadows",
                     "cutWith": "Matte for cutout", "heights": "Track heights", "ssh": "SSH address",
                     "clickMaxSeconds": "Longest click to ignore", "minPause": "Minimum pause", "joinFade": "Fade between clips",
                     "quietTailBelowSilenceDB": "Quiet word endings below silence", "silenceBelowSpeechDB": "Silence below speech",
                     "talkingHeadSpeed": "Talking head speed", "previewMbps": "Preview bit rate", "stallSeconds": "Stop after no progress",
                     "parallel": "Parallel jobs", "speedOverQuality": "Favor speed over quality", "undoDepth": "Undo steps",
                     "bitrateKbps": "Bit rate", "videoBitrateMbps": "Video bit rate", "audioBitrateKbps": "Audio bit rate",
                     "macs": "Other Macs", "landing": "When placing clips", "follow": "Titles and sounds move with their shot", "visionFps": "Analysis rate", "blinkFps": "Blink rate"]
        let units = ["blur": "px", "offsetX": "px", "offsetY": "px", "peakRadius": "px", "restRadius": "px",
                     "cutInset": "px", "motionReach": "px", "joinFade": "s", "minPause": "s", "keepBeforeWord": "s", "keepAfterWord": "s", "talkingHeadSpeed": "×",
                     "speechPercentile": "%", "sampleRate": "Hz", "frameRate": "fps", "width": "px", "height": "px",
                     "previewSize": "px", "referenceWidth": "px", "maxSize": "px"]
        let suffix = ["Seconds", "LUFS", "DB", "Mbps", "Kbps", "GB", "Fps"].first { key.hasSuffix($0) } ?? ""
        unit = units[key] ?? ["Seconds": "s", "DB": "dB", "Kbps": "kbps", "Fps": "fps"][suffix] ?? suffix
        label = names[key] ?? Self.words(String(key.dropLast(suffix.count)))
    }

    /// The groups people look for first; the others follow by name.
    static let first = ["Timeline", "Editing", "Removing pauses", "Preview", "Footage", "Voice recording", "Export", "General"]

    var place: (Int, String) { (Self.first.firstIndex(of: group) ?? Self.first.count, group) }

    /// A choice as it is read, where its own word would not do.
    static func choice(_ raw: String) -> String {
        ["auto": "Automatic", "project": "As the project", "sdr": "SDR", "hlg": "HDR (HLG)", "hevc": "HEVC", "h264": "H.264",
         "prores422hq": "ProRes 422 HQ", "prores4444": "ProRes 4444", "aac": "AAC", "pcm": "PCM", "mp4": "MP4", "mov": "MOV",
         "back": "Behind the person", "front": "In front of the person"][raw] ?? words(raw)
    }

    static func words(_ name: String) -> String {
        if name == "youtube" { return "YouTube" }
        var out = ""
        for c in name {
            if out.isEmpty { out += c.uppercased() }
            else if c.isUppercase { out += " " + c.lowercased() }
            else { out.append(c) }
        }
        return out
    }
}
