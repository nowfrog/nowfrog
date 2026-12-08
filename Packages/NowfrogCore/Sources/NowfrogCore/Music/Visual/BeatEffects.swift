import Foundation

/// Effects in time with the music (SF `src/core/visual/beatEffects.ts`): Cover Pulse (pulse and glow of the big
/// cover) and Sound Waves (bars in the mini player and in Now Playing). When a spectrum consumer is on and how strong
/// the effects are.
public enum BeatEffects {
    /// Largest cover pulse (Intensity = Spectacular): scale up to 1.04.
    public static let coverPulseMax = 0.04
    /// Glow opacity at the beat: from glowMin (Subtle) to glowMin + glowRange (Spectacular).
    static let glowMin = 0.35
    static let glowRange = 0.45
    /// One full turn of the rainbow waves' colours (ms).
    public static let rainbowCycleMs: Double = 2400
    /// Part of the colour wheel spread over the bars.
    public static let rainbowSpread = 0.6
    /// Rainbow fade in and out at the start and end of a transition (ms).
    public static let rainbowFadeMs: Double = 500

    static func clamp01(_ v: Double) -> Double { v > 1 ? 1 : v > 0 ? v : 0 }

    /// Valid intensity (0...1); a non-finite value counts as Subtle (0).
    static func safeIntensity(_ intensity: Double) -> Double { intensity.isFinite ? clamp01(intensity) : 0 }

    /// Cover scale at the beat: 1 + 0.04 × intensity.
    public static func coverPulseScale(_ intensity: Double) -> Double { 1 + coverPulseMax * safeIntensity(intensity) }

    /// Glow opacity at the peak of the beat, from the Intensity.
    public static func coverGlowPeak(_ intensity: Double) -> Double { glowMin + glowRange * safeIntensity(intensity) }

    /// Glow opacity now: the beat (0...1, up at the beat and down by itself) times the Intensity's peak.
    public static func coverGlowOpacity(_ beat: Double, _ intensity: Double) -> Double {
        let b = beat.isFinite ? clamp01(beat) : 0
        return b * coverGlowPeak(intensity)
    }

    /// Does the beat pulse the cover? Not if the target scale does not exceed 1 (Intensity Subtle): glow only.
    public static func pulseVisible(_ peak: Double) -> Bool { peak > 1 }

    /// The pulse with the flight from the mini player: while the fake cover flies (`flying` = 1) the real one stays 1.
    public static func pulseWhileFlying(_ pulse: Double, _ flying: Double) -> Double { 1 + (pulse - 1) * (1 - clamp01(flying)) }

    /// Height of a Sound Waves bar (pt) from its level 0...1: from `min` (bar at rest) to `max`.
    public static func waveBarHeight(_ level: Double, _ min: Double, _ max: Double) -> Double {
        let l = level.isFinite ? clamp01(level) : 0
        return min + (max - min) * l
    }

    /// Hue (degrees 0..<360) of bar `index` of `count` in the rainbow waves at `phase` (turns, also beyond 1).
    public static func rainbowHue(_ phase: Double, _ index: Double, _ count: Double) -> Double {
        if !phase.isFinite || !index.isFinite || !(count > 0) { return 0 }
        let along = count > 1 ? index / (count - 1) : 0
        let turns = phase + along * rainbowSpread
        let frac = turns - turns.rounded(.down)
        return frac * 360
    }

    /// Vertical scale of a bar `max` tall so that it shows waveBarHeight(level, min, max). Invalid `max` = 1.
    public static func waveBarScale(_ level: Double, _ min: Double, _ max: Double) -> Double {
        if !(max > 0) || !max.isFinite { return 1 }
        return waveBarHeight(level, min, max) / max
    }

    /// Cover Pulse: the big cover's spectrum consumer is on only with the effect, music playing, Now Playing in
    /// front and the big cover on screen (not with the Lyrics view).
    public static func coverPulseActive(coverPulse: Bool, playing: Bool, focused: Bool, lyricsOpen: Bool) -> Bool {
        coverPulse && playing && focused && !lyricsOpen
    }

    /// Sound Waves (Now Playing and mini player): effect on, music playing and screen in front.
    public static func wavesActive(waves: Bool, playing: Bool, focused: Bool) -> Bool { waves && playing && focused }
}
