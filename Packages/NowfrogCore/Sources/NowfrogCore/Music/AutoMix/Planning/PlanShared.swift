import Foundation

/// Rules shared by the AutoMix planner (AutoMixPlan) and the DJ planner (AutoMixDjPlan): duration cap, track length
/// and softness of the transition (SF `planShared.ts`).
public enum AutoMixPlanShared {
    /// Longest transition: fraction of the shorter track (Crossfade and DJ too), on the buffer length (`durationSec`).
    public static let maxDurationFraction: Double = 0.3
    /// Energies (dBFS) worth "soft" (0) and "strong" (1): see energyStrength.
    public static let energySoftDbfs: Double = -30
    public static let energyStrongDbfs: Double = -12

    static func isKnown(_ n: Double) -> Bool { n.isFinite && n > 0 }
    static func clamp(_ n: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, n)) }

    /// Linear RMS energy -> 0 (soft) ... 1 (strong); a non-finite value is 0.5 (neutral).
    public static func energyStrength(_ rms: Double) -> Double {
        guard rms.isFinite else { return 0.5 }
        let dbfs = 20 * log10(max(rms, 1e-6))
        return clamp((dbfs - energySoftDbfs) / (energyStrongDbfs - energySoftDbfs), 0, 1)
    }

    /// Softness of the transition, 0 (hard) ... 1 (soft): mean of the exit (1 if the outro fades, else 1 - energy of
    /// the end) and the entry (1 - energy of the start of the new track).
    public static func automixSoftness(_ out: TrackAnalysis, _ inc: TrackAnalysis) -> Double {
        let outSoft = out.outroShape == .fade ? 1 : 1 - energyStrength(out.outroEnergy)
        let inSoft = 1 - energyStrength(inc.introEnergy)
        return (outSoft + inSoft) / 2
    }

    /// Useful length (s): the buffer's, or the effective end if the length is unknown; nil if neither.
    public static func trackLengthSec(_ track: PlanTrack) -> Double? {
        if isKnown(track.durationSec) { return track.durationSec }
        if let a = track.analysis, isKnown(a.endSec) { return a.endSec }
        return nil
    }
}
