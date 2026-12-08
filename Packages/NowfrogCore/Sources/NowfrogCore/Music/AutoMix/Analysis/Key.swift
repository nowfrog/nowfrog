import Foundation

// Key of the track from the chromagram (SF src/core/automix/key.ts, `estimateKey`; the Camelot wheel and the
// compatibility are in AnalysisTypes.swift). The energy-weighted mean chroma (chromaOver) is compared with the
// Krumhansl-Kessler profiles rotated over the 24 keys. The score is the Pearson correlation times how far the chroma
// stands from flat (|c - mean| / |c|). confidence = gap between the best and the best non-relative key ×
// keyConfidenceGain, clamped to 0...1.

extension AutoMixKey {
    /// Krumhansl-Kessler profiles (from the tonic up, one semitone per value).
    private static let kkMajor = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let kkMinor = [6.33, 2.68, 3.52, 5.38, 2.6, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    /// Centred unit-norm profiles, one per key: key index (major 0...11, minor 12...23) × 12 + class.
    private static let profiles: [Double] = {
        var out = [Double](repeating: 0, count: 24 * 12)
        for (m, profile) in [kkMajor, kkMinor].enumerated() {
            var total = 0.0
            for v in profile { total += v }
            let mean = total / 12
            var sq = 0.0
            for v in profile { sq += (v - mean) * (v - mean) }
            let norm = sq.squareRoot()
            for t in 0..<12 {
                for p in 0..<12 { out[(m * 12 + t) * 12 + p] = (profile[(p - t + 12) % 12] - mean) / norm }
            }
        }
        return out
    }()

    /// Index (0...23) of the relative key: major t ↔ minor t + 9.
    private static func relativeOf(_ i: Int) -> Int { i < 12 ? 12 + ((i + 9) % 12) : (i - 12 + 3) % 12 }

    /// Key of the frames centred in [fromSec, toSec); nil for an empty chroma.
    static func estimateKey(_ c: AutoMixChroma.ChromaFrames, _ fromSec: Double, _ toSec: Double) -> KeyEstimate? {
        let chroma = AutoMixChroma.chromaOver(c, fromSec, toSec)
        var norm = 0.0
        for p in 0..<12 { norm += chroma[p] * chroma[p] }
        if !(norm > 0) { return nil }
        norm = norm.squareRoot()
        var scores = [Double](repeating: 0, count: 24)
        var best = 0
        for i in 0..<24 {
            var s = 0.0
            for p in 0..<12 { s += chroma[p] * profiles[i * 12 + p] }
            scores[i] = s / norm
            if scores[i] > scores[best] { best = i }
        }
        let relative = relativeOf(best)
        var rival = -Double.infinity
        for i in 0..<24 where i != best && i != relative && scores[i] > rival { rival = scores[i] }
        let confidence = min(1, max(0, (scores[best] - rival) * keyConfidenceGain))
        return KeyEstimate(tonic: best % 12, mode: best < 12 ? .major : .minor, confidence: confidence)
    }
}
