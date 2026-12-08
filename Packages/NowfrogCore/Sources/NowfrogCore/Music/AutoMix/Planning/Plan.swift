import Foundation

/// Plan of the transition between the current track and the next (SF `plan.ts`): gapless, crossfade, DJ or none, with
/// start time, length, entry point and loudness-levelling gains.
public enum AutoMixPlan {
    /// Loudness levelling: reference (LUFS) and largest correction (dB, up or down).
    public static let loudnessTargetLufs: Double = -14
    public static let maxGainDb: Double = 6
    /// Highest peak after the gain (1 = full scale).
    public static let maxPeak: Double = 1
    /// AutoMix without the analysis of one of the tracks: a crossfade of this length (s).
    public static let automixFallbackSec: Double = 4
    /// The new track never enters past this fraction of its length.
    public static let maxInOffsetFraction: Double = 0.5
    /// AutoMix length range (s): from all "hard" to all "soft" (automixSoftness).
    public static let automixMinSec: Double = 1
    public static let automixMaxSec: Double = 10
}
