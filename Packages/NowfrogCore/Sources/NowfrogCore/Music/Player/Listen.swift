/// Listening rules (`SF/src/core/player/listen.ts`).
public enum AdvanceReason: String, Codable, Sendable { case ended, skip }

public enum Listen {
    public static let maxThresholdSec: Double = 30

    /// min(30, duration / 2); unknown duration (0) → 30.
    public static func threshold(durationSec: Int) -> Double {
        durationSec > 0 ? min(maxThresholdSec, Double(durationSec) / 2) : maxThresholdSec
    }

    public static func isCounted(listenedSec: Double, durationSec: Int) -> Bool { listenedSec >= threshold(durationSec: durationSec) }

    /// A skip before the threshold is a "negative" skip; reaching the end never is.
    public static func isSkip(listenedSec: Double, durationSec: Int, reason: AdvanceReason) -> Bool {
        reason == .skip && listenedSec < threshold(durationSec: durationSec)
    }
}
