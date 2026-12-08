import Foundation

/// Spectrum analysis for the Cover Pulse and Sound Waves effects (SF `src/core/visual/spectrum.ts`): from the 128
/// analyser bins (0...255, low to high) to bar levels and beats. Runs on the main actor in the display-link loop.
public enum Spectrum {
    /// Minimum gap between two beats (ms): above 240 BPM no music has denser ones.
    public static let beatMinGapMs: Double = 250
    /// Fraction of the bands (lowest first) that counts as bass for the beats.
    static let bassFraction = 0.25
    /// Time constant (ms) of the bass moving average.
    static let averageMs: Double = 1000
    /// Beat: bass above the average by beatJump, never more than beatHeadroom of the room left up to 1.
    static let beatJump = 0.05
    static let beatHeadroom = 0.5
    /// After a beat the next one counts only once the bass went below average + half the margin (hysteresis).
    static let rearmFraction = 0.5
    /// Below this bass average (about −73 dB) no beats: silence, start of the track, background noise.
    static let beatMinAverage = 0.1
    /// Bar normalisation: peak decays toward the value over peakDecayMs, floor rises over floorRiseMs, span ≥ minSpan.
    static let peakDecayMs: Double = 1500
    static let floorRiseMs: Double = 3000
    static let minSpan = 0.1
    /// Share of the absolute level in the result; the rest is the normalised movement.
    static let absWeight = 0.3
    /// Largest time step between two reads taken into account (ms).
    static let maxDtMs: Double = 1000
    /// Bar time constants (ms): up fast, down slowly.
    static let attackMs: Double = 25
    static let releaseMs: Double = 300
    /// Closer than this to the target a bar reaches it (bars at rest stay exactly at 0).
    static let snap = 0.001

    static func clamp01(_ v: Double) -> Double { v > 1 ? 1 : v > 0 ? v : 0 }

    /// Edges of `bands` log bands over `binCount` bins: `bands + 1` indexes from 0 to binCount, band i spans
    /// edges[i] (included) to edges[i + 1] (excluded). Every band has at least one bin when there are enough bins.
    public static func bandEdges(_ binCount: Int, _ bands: Int) -> [Int] {
        let n = max(0, binCount)
        let b = max(0, bands)
        if let cached = edgesCache.get(n, b) { return cached }
        var edges = [0]
        if b > 1 {
            for i in 1..<b {
                if n < b {
                    edges.append((i * n) / b)
                    continue
                }
                let raw = Int(JSMath.round(pow(Double(n), Double(i) / Double(b))))
                // at least one bin for this band and one for each of the following
                edges.append(min(max(raw, edges[i - 1] + 1), n - (b - i)))
            }
        }
        if b > 0 { edges.append(n) }
        edgesCache.set(n, b, edges)
        return edges
    }

    private final class EdgesCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int: [Int: [Int]]] = [:]
        func get(_ n: Int, _ b: Int) -> [Int]? { lock.lock(); defer { lock.unlock() }; return values[n]?[b] }
        func set(_ n: Int, _ b: Int, _ e: [Int]) { lock.lock(); defer { lock.unlock() }; values[n, default: [:]][b] = e }
    }
    private static let edgesCache = EdgesCache()

    /// Levels 0...1 of `bands` log bands: mean of each band's bins.
    public static func bandLevels(_ bins: [UInt8], _ bands: Int) -> [Double] {
        var out: [Double] = []
        bandLevels(bins, bands, into: &out)
        return out
    }

    /// Same, written into `out` (resized to the band count) without a new allocation per frame.
    public static func bandLevels(_ bins: [UInt8], _ bands: Int, into out: inout [Double]) {
        let edges = bandEdges(bins.count, bands)
        let count = max(0, edges.count - 1)
        if out.count != count { out = [Double](repeating: 0, count: count) }
        for i in 0..<count {
            let lo = edges[i], hi = edges[i + 1]
            if bins.isEmpty {
                out[i] = 0
            } else if hi <= lo {
                out[i] = Double(bins[min(lo, bins.count - 1)]) / 255
            } else {
                var sum = 0.0
                for k in lo..<hi { sum += Double(bins[k]) }
                out[i] = sum / Double(hi - lo) / 255
            }
        }
    }

    static func mean(_ values: [Double], _ from: Int, _ to: Int) -> Double {
        var sum = 0.0
        if to > from { for i in from..<to { sum += values[i] } }
        return to > from ? sum / Double(to - from) : 0
    }

    /// How far above the average `average` the bass must go for a beat: the threshold stays below 1.
    public static func beatMargin(_ average: Double) -> Double { min(beatJump, (1 - average) * beatHeadroom) }

    /// A smoothed value: toward `next` with attackMs going up, releaseMs going down, over `dtMs`. Within `snap` of the
    /// target it reaches it exactly.
    public static func smoothValue(_ prev: Double, _ next: Double, _ dtMs: Double) -> Double {
        let dt = dtMs.isFinite && dtMs > 0 ? dtMs : 0
        let k = 1 - exp(-dt / (next > prev ? attackMs : releaseMs))
        let v = prev + (next - prev) * k
        return abs(next - v) < snap ? next : v
    }

    /// Smoothed bars (smoothValue for each): the result has `next`'s length; bars missing in `prev` start at 0.
    public static func smoothBars(_ prev: [Double], _ next: [Double], _ dtMs: Double) -> [Double] {
        next.indices.map { smoothValue($0 < prev.count ? prev[$0] : 0, next[$0], dtMs) }
    }

    /// Should the read loop run? Only if someone needs it, with the app active and music playing.
    public static func shouldRun(consumers: Int, appActive: Bool, playing: Bool) -> Bool {
        consumers > 0 && appActive && playing
    }
}

/// Beats from one read per frame (SF `createBeatTracker`): moving average of the bass (averageMs); a beat when the bass
/// goes above the average by the margin, not sooner than beatMinGapMs after the previous one. The first read sets the
/// average and never beats.
public struct BeatTracker: Sendable {
    private var average: Double?
    private var lastT: Double?
    private var lastBeat: Double?
    /// Ready for a beat: false from a beat until the bass goes below average + half the margin.
    private var armed = true

    public init() {}

    public mutating func push(_ levels: [Double], _ tMs: Double) -> Bool {
        if levels.isEmpty { return false }
        let bassCount = max(1, Int(JSMath.round(Double(levels.count) * Spectrum.bassFraction)))
        let bass = Spectrum.clamp01(Spectrum.mean(levels, 0, bassCount))
        let dt = lastT.map { min(Spectrum.maxDtMs, max(0, tMs - $0)) } ?? 0
        lastT = tMs
        guard var avg = average else {
            average = bass
            return false
        }
        let margin = Spectrum.beatMargin(avg)
        if !armed && bass < avg + margin * Spectrum.rearmFraction { armed = true }
        let beat = armed && avg >= Spectrum.beatMinAverage && bass > avg + margin
            && (lastBeat == nil || tMs - lastBeat! >= Spectrum.beatMinGapMs)
        if beat {
            lastBeat = tMs
            armed = false
        }
        avg += (bass - avg) * (1 - exp(-dt / Spectrum.averageMs))
        average = avg
        return beat
    }
}

/// Bar normaliser, one per consumer (SF `createBarNormalizer`): each band between its recent floor and peak.
public struct BarNormalizer: Sendable {
    private var peaks: [Double] = []
    private var floors: [Double] = []

    public init() {}

    public mutating func apply(_ levels: [Double], _ dtMs: Double, into out: inout [Double]) {
        let dt = dtMs.isFinite && dtMs > 0 ? min(dtMs, Spectrum.maxDtMs) : 0
        let peakK = 1 - exp(-dt / Spectrum.peakDecayMs)
        let floorK = 1 - exp(-dt / Spectrum.floorRiseMs)
        let n = levels.count
        if out.count != n { out = [Double](repeating: 0, count: n) }
        for i in 0..<n {
            let v = Spectrum.clamp01(levels[i])
            var peak = i < peaks.count ? peaks[i] : v
            var floor = i < floors.count ? floors[i] : v
            peak = v > peak ? v : peak + (v - peak) * peakK
            floor = v < floor ? v : floor + (v - floor) * floorK
            if i < peaks.count { peaks[i] = peak } else { peaks.append(peak) }
            if i < floors.count { floors[i] = floor } else { floors.append(floor) }
            let moving = Spectrum.clamp01((v - floor) / max(Spectrum.minSpan, peak - floor))
            out[i] = Spectrum.absWeight * v + (1 - Spectrum.absWeight) * moving
        }
    }
}

/// Emulation of Web Audio's AnalyserNode.getByteFrequencyData as Spotifrog configures it (fftSize 256, smoothing 0.5,
/// minDecibels −80, maxDecibels −10; dossier §8.5): Blackman window (a = 0.16), |FFT|/N, smoothing on every read,
/// dB, then bytes. The FFT magnitudes are injected (vDSP in the app, a plain DFT in tests).
public struct SpectrumAnalyser: Sendable {
    public static let fftSize = 256
    public static let bins = fftSize / 2
    public static let smoothing = 0.5
    public static let minDecibels = -80.0
    public static let maxDecibels = -10.0

    private var smoothed = [Double](repeating: 0, count: SpectrumAnalyser.bins)
    private let window = SpectrumAnalyser.blackman(SpectrumAnalyser.fftSize)

    public init() {}

    /// Forgets the smoothing history (the analysis was switched off).
    public mutating func reset() { smoothed = [Double](repeating: 0, count: Self.bins) }

    /// Blackman window of Web Audio: a0 − a1·cos(2πn/N) + a2·cos(4πn/N), a = 0.16.
    public static func blackman(_ n: Int) -> [Float] {
        let a = 0.16, a0 = (1 - a) / 2, a1 = 0.5, a2 = a / 2
        return (0..<n).map { i in
            let x = Double(i) / Double(n)
            return Float(a0 - a1 * cos(2 * .pi * x) + a2 * cos(4 * .pi * x))
        }
    }

    /// Byte of a dB value: floor(255 / (max − min) · (dB − min)), clamped to 0...255.
    public static func byte(fromDb db: Double) -> UInt8 {
        let v = (255 / (maxDecibels - minDecibels) * (db - minDecibels)).rounded(.down)
        if !(v > 0) { return 0 }
        return v >= 255 ? 255 : UInt8(v)
    }

    /// Reference magnitudes |X[k]| (k = 0..<N/2, not scaled) by a direct DFT: tests and a fallback.
    @Sendable public static func dftMagnitudes(_ x: [Float]) -> [Double] {
        let n = x.count
        return (0..<(n / 2)).map { k in
            var re = 0.0, im = 0.0
            for i in 0..<n {
                let angle = -2 * Double.pi * Double(k) * Double(i) / Double(n)
                re += Double(x[i]) * cos(angle)
                im += Double(x[i]) * sin(angle)
            }
            return (re * re + im * im).squareRoot()
        }
    }

    /// Bytes of the last `fftSize` mono samples of the mix; `magnitudes` gets the windowed samples and returns the
    /// unscaled |X[k]| for k = 0..<N/2.
    public mutating func byteFrequencyData(_ samples: [Float], magnitudes: ([Float]) -> [Double]) -> [UInt8] {
        let n = Self.fftSize
        var windowed = [Float](repeating: 0, count: n)
        let offset = max(0, samples.count - n)
        for i in 0..<min(n, samples.count) { windowed[i] = samples[offset + i] * window[i] }
        let mags = magnitudes(windowed)
        var out = [UInt8](repeating: 0, count: Self.bins)
        for k in 0..<Self.bins {
            let m = k < mags.count ? mags[k] / Double(n) : 0
            smoothed[k] = Self.smoothing * smoothed[k] + (1 - Self.smoothing) * (m.isFinite ? m : 0)
            out[k] = Self.byte(fromDb: 20 * log10(smoothed[k]))
        }
        return out
    }
}
