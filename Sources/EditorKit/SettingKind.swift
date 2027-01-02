import EditorCore
import Foundation

/// What one setting takes. It is read from the settings themselves, from the
/// type of each field and the rule beside it, so a window that shows them and
/// a tool that sets them never keep a list of their own.
public enum SettingKind: Equatable, Sendable {
    case flag
    /// `step` is what one press of an arrow key adds.
    case number(NumberRule, step: Double)
    case choice([String])
    case text
    /// A list, or values under names: written as JSON.
    case json

    /// What is wrong with a value, or nil when it can be set.
    public func refusal(_ v: JSONValue) -> String? {
        switch self {
        case .flag: return v.boolValue == nil ? "Must be true or false" : nil
        case .text: return v.stringValue == nil ? "Must be a text" : nil
        case .json: return nil
        case .choice(let all):
            return v.stringValue.map(all.contains) == true ? nil : "Must be one of \(all.joined(separator: ", "))"
        case .number(let rule, _):
            guard case .number(let n) = v else { return "Must be a number" }
            return rule.refusal(n)
        }
    }
}

/// Which numbers something takes. A command, a preset and the settings ask the same rule.
public struct NumberRule: Equatable, Sendable {
    public var range: ClosedRange<Double>
    /// The low end itself does not count: above 0.
    public var above = false
    public var whole = false
    public var even = false

    public func refusal(_ n: Double) -> String? {
        if even {
            return n == n.rounded() && n.truncatingRemainder(dividingBy: 2) == 0 && range.contains(n) ? nil
                : "Must be an even number from \(Self.plain(range.lowerBound)) to \(Self.plain(range.upperBound))"
        }
        if whole, n != n.rounded() { return "Must be a whole number" }
        if range.contains(n), !above || n > range.lowerBound { return nil }
        let low = Self.plain(range.lowerBound), high = Self.plain(range.upperBound)
        if above { return "Must be above \(low)" + (range.upperBound == .infinity ? "" : " and at most \(high)") }
        return range.upperBound == .infinity ? "Must be \(low) or more" : "Must be from \(low) to \(high)"
    }

    private static func plain(_ n: Double) -> String { n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n) }
}

/// Settings whose fields need more than their type says.
protocol SettingRules {
    /// By the name of the field.
    static var rules: [String: SettingRule] { get }
}

enum SettingRule {
    case number(NumberRule)
    case oneOf([String])

    static func within(_ r: ClosedRange<Double>) -> SettingRule { .number(NumberRule(range: r)) }
    static func atLeast(_ n: Double) -> SettingRule { within(n...Double.infinity) }
    static func above(_ n: Double, atMost high: Double) -> SettingRule { .number(NumberRule(range: n...high, above: true)) }
    static func even(_ r: ClosedRange<Double>) -> SettingRule { .number(NumberRule(range: r, whole: true, even: true)) }

    /// What is wrong with a number, as the end of a sentence that starts with its name.
    func problem(_ name: String, _ n: Double) -> String? {
        guard case .number(let rule) = self, let why = rule.refusal(n) else { return nil }
        return "\(name) \(why.prefix(1).lowercased() + why.dropFirst())"
    }
}

extension UserSettings {
    /// What the app remembers by itself. It is a setting to an agent, and only
    /// clutter to a person who looks for one.
    public static let remembered = ["recentProjects", "openSections", "timeline.heights"]

    /// What every value takes, by its dotted key.
    public func kinds() -> [String: SettingKind] {
        var out: [String: SettingKind] = [:]
        func walk(_ value: Any, _ path: String, _ rule: SettingRule?) {
            let mirror = Mirror(reflecting: value)
            if mirror.displayStyle == .optional {
                if let inner = mirror.children.first { walk(inner.value, path, rule) }
                return
            }
            switch value {
            case is Bool: out[path] = .flag
            case let n as Int: out[path] = Self.number(Double(n), rule, whole: true)
            case let n as Double: out[path] = Self.number(n, rule, whole: false)
            case let rate as FrameRate: out[path] = Self.number(Double(rate.fps), .atLeast(1), whole: true)
            case is String:
                if case .oneOf(let all) = rule { out[path] = .choice(all) } else { out[path] = .text }
            case let named as any CaseIterable & RawRepresentable:
                out[path] = .choice(Self.choices(named))
            case let table as [String: Any] where !table.isEmpty:
                for (k, v) in table { walk(v, "\(path).\(k)", nil) }
            default:
                guard mirror.displayStyle == .struct else { out[path] = .json; return }
                let rules = (type(of: value) as? any SettingRules.Type)?.rules ?? [:]
                for child in mirror.children {
                    guard let name = child.label else { continue }
                    walk(child.value, path.isEmpty ? name : "\(path).\(name)", rules[name])
                }
            }
        }
        walk(self, "", nil)
        out["mcp.token"] = nil
        return out
    }

    private static func number(_ n: Double, _ rule: SettingRule?, whole: Bool) -> SettingKind {
        var r = NumberRule(range: -Double.infinity...Double.infinity)
        if case .number(let own) = rule { r = own }
        if whole { r.whole = true }
        return .number(r, step: r.even ? 2 : whole || abs(n) >= 10 ? 1 : abs(n) >= 1 && r.range.upperBound != 1 ? 0.1 : 0.01)
    }

    private static func choices<T: CaseIterable & RawRepresentable>(_ v: T) -> [String] {
        T.allCases.compactMap { $0.rawValue as? String }
    }
}

// MARK: the rules

extension UserSettings: SettingRules {
    static let rules: [String: SettingRule] = ["undoDepth": .atLeast(1)]
}

extension UserSettings.MCP: SettingRules {
    static let rules: [String: SettingRule] = ["port": .within(1...65_535)]
}

extension UserSettings.CutRules: SettingRules {
    static let rules: [String: SettingRule] = [
        "talkingHeadSpeed": .within(0.1...10), "joinFade": .atLeast(0), "voiceLoudnessLUFS": .within(-70...0), "voicePeakCeilingDB": .within(-60...0),
    ]
}

extension SilenceRules: SettingRules {
    static let rules: [String: SettingRule] = [
        "speechPercentile": .within(0...100), "silenceBelowSpeechDB": .atLeast(0), "quietTailBelowSilenceDB": .atLeast(0),
        "clickMaxSeconds": .atLeast(0), "minPause": .atLeast(0), "keepAfterWord": .atLeast(0), "keepBeforeWord": .atLeast(0),
    ]
}

extension ExportOptions: SettingRules {
    static let rules: [String: SettingRule] = ["segmentSeconds": .within(0.1...600), "parallelSegments": .within(1...16), "stallSeconds": .atLeast(1)]
}

extension ExportPreset: SettingRules {
    static let rules: [String: SettingRule] = [
        "width": .even(16...8192), "height": .even(16...8192), "videoBitrateMbps": .above(0, atMost: 1000), "audioBitrateKbps": .within(64...512),
    ]
}

extension ProjectSettings: SettingRules {
    private static let size = SettingRule.even(Double(sizes.lowerBound)...Double(sizes.upperBound))
    static let rules: [String: SettingRule] = ["width": size, "height": size]
}

extension UserSettings.HyperFramesSettings: SettingRules {
    static let rules: [String: SettingRule] = [
        "sliceSeconds": .within(0.1...600), "parallelSlices": .within(1...32), "quality": .oneOf(["draft", "looks", "standard", "high"]),
        "sliceQuality": .within(0...1), "retries": .within(0...20),
    ]
}

extension UserSettings.LayerSettings: SettingRules {
    static let rules: [String: SettingRule] = [
        "chunkSeconds": .within(0.1...600), "parallel": .within(1...32), "quality": .within(0...1), "timeoutSeconds": .atLeast(1), "cacheGB": .atLeast(0),
    ]
}

extension UserSettings.MatteSettings: SettingRules {
    static let rules: [String: SettingRule] = [
        "quality": .oneOf(["fast", "balanced", "accurate"]), "cutWith": .oneOf(["tight", "wide"]),
        "maxSize": .within(64...8192), "chunkSeconds": .within(0.1...600), "parallelChunks": .within(1...32),
        "closeSeconds": .atLeast(0), "growSeconds": .atLeast(0), "fileQuality": .within(0...1), "cutSoftness": .atLeast(0),
        "motionThreshold": .within(0...255), "motionReach": .atLeast(0), "visionFps": .atLeast(0),
    ]
}

extension UserSettings.EdgeSettings: SettingRules {
    static let rules: [String: SettingRule] = [
        "referenceWidth": .atLeast(1), "peakRadius": .atLeast(0), "restRadius": .atLeast(0), "riseSeconds": .atLeast(0),
        "settleSeconds": .atLeast(0), "fadeOutSeconds": .atLeast(0), "blinkFps": .atLeast(1), "softness": .atLeast(0),
    ]
}

extension UserSettings.ShadowSettings: SettingRules {
    static let rules: [String: SettingRule] = ["opacity": .within(0...1), "blur": .atLeast(0), "from": .oneOf(["back", "front", "both"])]
}

extension UserSettings.VoiceSettings: SettingRules {
    static let rules: [String: SettingRule] = ["sampleRate": .within(8000...192_000), "channels": .within(1...2), "bitrateKbps": .within(32...512)]
}

extension UserSettings.FootageSettings: SettingRules {
    static let rules: [String: SettingRule] = ["previewSize": .within(64...8192), "previewMbps": .above(0, atMost: 1000), "parallel": .within(1...32)]
}
