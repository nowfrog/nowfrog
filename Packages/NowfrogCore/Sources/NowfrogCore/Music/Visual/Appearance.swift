import Foundation

/// Appearance settings (SF `core/visual/appearance.ts`): flags and intensity under `appearance.*` in app_state.
public struct Appearance: Equatable, Sendable {
    public var aurora: Bool
    public var glass: Bool
    public var coverPulse: Bool
    public var waves: Bool
    /// Now Playing with the full-width cover faded into the page colour (like albums).
    public var fullCover: Bool
    /// 0 = Sober, 1 = Spectacular.
    public var intensity: Double

    public init(aurora: Bool, glass: Bool, coverPulse: Bool, waves: Bool, fullCover: Bool, intensity: Double) {
        self.aurora = aurora; self.glass = glass; self.coverPulse = coverPulse; self.waves = waves
        self.fullCover = fullCover; self.intensity = intensity
    }

    public static let defaults = Appearance(aurora: true, glass: true, coverPulse: false, waves: false, fullCover: false, intensity: 0.5)

    public enum Flag: String, CaseIterable, Sendable { case aurora, glass, coverPulse, waves, fullCover }
    public static func key(_ flag: Flag) -> String { "appearance." + flag.rawValue }
    public static let intensityKey = "appearance.intensity"
    /// All keys (every one is in the backup whitelist).
    public static let keys: [String] = Flag.allCases.map(key) + [intensityKey]

    public subscript(flag: Flag) -> Bool {
        get {
            switch flag { case .aurora: aurora; case .glass: glass; case .coverPulse: coverPulse; case .waves: waves; case .fullCover: fullCover }
        }
        set {
            switch flag {
            case .aurora: aurora = newValue
            case .glass: glass = newValue
            case .coverPulse: coverPulse = newValue
            case .waves: waves = newValue
            case .fullCover: fullCover = newValue
            }
        }
    }

    private static func flag(_ raw: String?, _ fallback: Bool) -> Bool { raw == "1" ? true : raw == "0" ? false : fallback }

    /// A number in 0...1; anything else (missing, not numeric, out of range) is the default.
    public static func parseIntensity(_ raw: String?) -> Double {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let n = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), n.isFinite, n >= 0, n <= 1 else { return defaults.intensity }
        return n
    }

    /// Saved values; invalid ones give the defaults.
    public static func parse(_ raw: [String: String?]) -> Appearance {
        func v(_ k: String) -> String? { raw[k] ?? nil }
        var a = defaults
        for f in Flag.allCases { a[f] = flag(v(key(f)), defaults[f]) }
        a.intensity = parseIntensity(v(intensityKey))
        return a
    }

    /// Stored intensity: clamped to 0...1, two decimals, as JS `String(Math.round(v * 100) / 100)`.
    public static func intensityValue(_ n: Double) -> String {
        let v = n.isFinite ? min(1, max(0, n)) : defaults.intensity
        let r = (v * 100).rounded(.toNearestOrAwayFromZero) / 100
        return r == r.rounded() ? String(Int(r)) : String(r)
    }
}

/// iOS Reduce Motion and Low Power Mode.
public struct EffectsEnv: Equatable, Sendable {
    public var reduceMotion: Bool
    public var lowPower: Bool
    public init(reduceMotion: Bool, lowPower: Bool) { self.reduceMotion = reduceMotion; self.lowPower = lowPower }
}

/// `full`: springs and movement; `fade`: opacity only.
public enum Transitions: String, Sendable { case full, fade }

public struct Effects: Equatable, Sendable {
    public var auroraAnimated: Bool
    public var auroraVisible: Bool
    public var glassInteractive: Bool
    public var coverPulse: Bool
    public var waves: Bool
    public var fullCover: Bool
    public var intensity: Double
    public var transitions: Transitions
    public init(auroraAnimated: Bool, auroraVisible: Bool, glassInteractive: Bool, coverPulse: Bool, waves: Bool, fullCover: Bool,
                intensity: Double, transitions: Transitions) {
        self.auroraAnimated = auroraAnimated; self.auroraVisible = auroraVisible; self.glassInteractive = glassInteractive
        self.coverPulse = coverPulse; self.waves = waves; self.fullCover = fullCover; self.intensity = intensity; self.transitions = transitions
    }
}

public func transitionsFor(_ env: EffectsEnv) -> Transitions { env.reduceMotion || env.lowPower ? .fade : .full }

/// Reduce Motion and Low Power stop the continuous animations; the full cover stays (it does not move).
public func effectiveEffects(_ a: Appearance, _ env: EffectsEnv) -> Effects {
    let calm = env.reduceMotion || env.lowPower
    return Effects(auroraAnimated: a.aurora && !calm, auroraVisible: a.aurora, glassInteractive: a.glass, coverPulse: a.coverPulse && !calm,
                   waves: a.waves && !calm, fullCover: a.fullCover, intensity: a.intensity, transitions: transitionsFor(env))
}

/// Aurora speed (0...1) from the intensity: 0.25 + 0.75 × intensity.
public func auroraSpeed(_ intensity: Double) -> Double {
    let i = intensity.isFinite ? min(1, max(0, intensity)) : Appearance.defaults.intensity
    return 0.25 + 0.75 * i
}
