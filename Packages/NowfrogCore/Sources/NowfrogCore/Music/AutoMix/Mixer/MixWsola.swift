import Foundation

/// Time stretch with the pitch kept (SF `pitchCorrection`: WSOLA), for the incoming track of a DJ mix. The source is
/// in memory, so the stretcher reads it at random and needs no lag: output frame o of a stretched source plays,
/// within ±`tolerance`, the frame the speed integral α(o) asks for (the "heard position" of SF's tempo model).
///
/// Overlap-add of segments of 2·hop frames with a periodic Hann window (two halves always sum to 1): segment k covers
/// output [k·hop, (k+2)·hop) and starts near α((k+1)·hop) − hop in the input, at the point whose first half best
/// resembles what follows segment k−1 (normalized cross-correlation). At speed 1 that point is the natural
/// continuation itself, so the output is the input unchanged.
public enum MixWsola {
    /// Hop (output frames): ~23 ms (1024 at 44.1 kHz).
    public static func hop(_ sampleRate: Double) -> Int { max(64, Int((0.0232 * sampleRate).rounded())) }
    /// Search range around the ideal start (frames): ±8 ms, the largest offset of the beats from the grid.
    public static func tolerance(_ sampleRate: Double) -> Int { max(8, Int((0.008 * sampleRate).rounded())) }

    /// Periodic Hann window of 2·hop points: w(j) + w(j + hop) = 1.
    public static func window(hop: Int) -> [Float] {
        let n = 2 * hop
        return (0..<n).map { j in
            let s = sin(Double.pi * Double(j) / Double(n))
            return Float(s * s)
        }
    }

    /// Start of the next segment: the candidate in ideal ± tolerance whose first `hop` frames best match the `hop`
    /// frames from `natural` (the continuation of the previous segment); `natural` itself when it is in range.
    public static func bestStart(_ b: MixBuffer, natural: Int, ideal: Int, hop: Int, tolerance: Int) -> Int {
        if abs(natural - ideal) <= tolerance { return natural }
        let mono: (Int) -> Float = { b.sample($0, 0) + b.sample($0, 1) }
        func score(_ c: Int, _ stride: Int) -> Double {
            var dot = 0.0, energy = 1e-9
            var j = 0
            while j < hop {
                let x = Double(mono(c + j))
                dot += Double(mono(natural + j)) * x
                energy += x * x
                j += stride
            }
            return dot / energy.squareRoot()
        }
        var best = ideal
        var bestScore = -Double.infinity
        var c = ideal - tolerance
        while c <= ideal + tolerance {
            let s = score(c, 4)
            if s > bestScore { bestScore = s; best = c }
            c += 2
        }
        let coarse = best
        bestScore = -Double.infinity
        for c in (coarse - 1)...(coarse + 1) {
            let s = score(c, 2)
            if s > bestScore { bestScore = s; best = c }
        }
        return best
    }
}
