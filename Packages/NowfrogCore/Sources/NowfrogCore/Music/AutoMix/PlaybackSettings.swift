import Foundation

/// Off = no transition, Crossfade = fixed length, AutoMix = length and point chosen for each track, Full AutoMix (DJ) =
/// aligned beats and adapted speed when both grids allow it (SF `TransitionMode`, settings.ts). With v3 analyses
/// 'automix' is Safe AutoMix and 'dj' Full AutoMix (`transitionLevel`).
public enum TransitionMode: String, Sendable, CaseIterable, Codable { case off, fade, automix, dj }

/// Smart AutoMix level (v3 analyses): safe = mixes only when it will sound right, full = always (SF `MixLevel`).
public enum MixLevel: String, Sendable { case safe, full }

/// Playback settings (SF `PlaybackSettings`): transition mode and crossfade length.
public struct PlaybackSettings: Equatable, Sendable {
    public var transition: TransitionMode
    /// Crossfade length in seconds, an integer in fadeSecMin...fadeSecMax.
    public var fadeSec: Int

    public init(transition: TransitionMode, fadeSec: Int) {
        self.transition = transition; self.fadeSec = fadeSec
    }

    public static let defaults = PlaybackSettings(transition: .automix, fadeSec: 6)
}

/// Pure rules of the Playback settings (SF `src/core/automix/settings.ts`); the app_state reads and writes are in the
/// app's store.
public enum AutoMixSettings {
    public static let settingTransition = "playback.transition"
    public static let settingFadeSec = "playback.fadeSec"
    /// app_state keys of the Playback settings (all in the backup whitelist).
    public static let keys = [settingTransition, settingFadeSec]
    public static let fadeSecMin = 1
    public static let fadeSecMax = 12

    /// Saved values: automix = safe, dj = full; off and fade: nil.
    public static func transitionLevel(_ mode: TransitionMode) -> MixLevel? {
        switch mode {
        case .automix: .safe
        case .dj: .full
        case .off, .fade: nil
        }
    }

    /// Seconds: rounded and clamped to 1-12; a non-finite value counts as the default.
    public static func clampFadeSec(_ n: Double) -> Int {
        guard n.isFinite else { return PlaybackSettings.defaults.fadeSec }
        return Int(min(Double(fadeSecMax), max(Double(fadeSecMin), JSMath.round(n))))
    }

    /// Settings from the saved values (`playback.*` keys); invalid values give the defaults.
    public static func parse(_ raw: [String: String]) -> PlaybackSettings {
        let transition = raw[settingTransition].flatMap(TransitionMode.init(rawValue:)) ?? PlaybackSettings.defaults.transition
        let fadeSec: Int
        if let f = raw[settingFadeSec], !f.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fadeSec = clampFadeSec(jsNumber(f))
        } else {
            fadeSec = PlaybackSettings.defaults.fadeSec
        }
        return PlaybackSettings(transition: transition, fadeSec: fadeSec)
    }

    /// JS `Number(string)` for the values a setting can hold: trimmed decimal or exponent notation, ±Infinity; anything
    /// else NaN.
    static func jsNumber(_ s: String) -> Double {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return 0 }
        switch t {
        case "Infinity", "+Infinity": return .infinity
        case "-Infinity": return -.infinity
        default: break
        }
        // Double(String) also accepts "inf", "nan" and hex floats, which Number() does not
        let allowed = Set("0123456789.eE+-")
        guard t.allSatisfy({ allowed.contains($0) }), let v = Double(t) else { return .nan }
        return v
    }
}
