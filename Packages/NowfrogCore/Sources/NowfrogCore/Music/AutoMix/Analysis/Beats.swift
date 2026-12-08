import Foundation

// Rhythm analysis for AutoMix DJ (SF src/core/automix/beats.ts): BPM, beat grid (with the downbeat) and phrase starts,
// estimated on a start region and an end region of the track. Streaming: push takes the channels in blocks and keeps
// only three energies per 10 ms window (low, mid, high), never the samples. The energies stay readable after closing
// (bands(), for the whole-track grid of AutoMixGrid) and the reduced (~11 kHz) signal is handed out in chunks
// (onReduced, for the chromagram) without being kept.
//
// Port notes: same arithmetic and summation order as the TS (scalar Double loops, Float32 stores where the TS stores
// into a Float32Array). SF's step-wise `finishSteps` is not ported: the app runs the analyzer in a background Task.

extension AutoMixBeats {
    /// Energy windows per second (10 ms).
    static let framesPerSec = 100
    /// Mid band (Hz): one-pole low-pass at midHighHz minus one-pole low-pass at midLowHz (snare, voices).
    static let midLowHz: Double = 300
    static let midHighHz: Double = 3000
    /// Reduced samples per chunk given to onReduced.
    static let reducedChunk = 2048

    /// Rate the signal is reduced to before the filters (Hz, about).
    private static let targetRate: Double = 11025
    /// Minimum accepted sample rate (Hz), as in AutoMixAnalysis.
    static let minSampleRate: Double = 8000
    private static let lowCutoffHz: Double = 150
    private static let highCutoffHz: Double = 2000
    /// Instant of an onset inside its window (fraction). Also grid.
    static let frameTimeOffset = 0.5
    /// Variance (s²) of the quantization of onsets to windows: (10 ms)² / 12. Also grid.
    static let quantizationVar = pow(1 / Double(framesPerSec), 2) / 12
    /// Local mean removed from the onset curve: ±0.5 s. Also grid.
    static let localMeanFrames = 50
    /// Extra windows per side around a region. Also grid.
    static let regionMarginFrames = framesPerSec
    /// Maximum rise (dB) per band between two windows. Also structure.
    static let maxRiseDb: Double = 24
    private static let floorRelative = 1e-6
    private static let floorAbsolute = 1e-12
    private static let tempoCenterBpm: Double = 120
    private static let tempoSigmaOctaves: Double = 1
    /// Search of the onset peak around each predicted beat: ±15% of the period. Also grid.
    static let searchFraction = 0.15
    /// Clear onset: at least minOnsetDb and at least mean + clearSigmas deviations. Also grid.
    static let minOnsetDb: Double = 2
    private static let clearSigmas: Double = 2
    /// RMS deviation at which the confidence goes to zero (s). Also grid.
    static let rmsLimitSec = 0.03
    private static let activeBeats = 2
    private static let minActiveShare = 0.5
    private static let edgeBeats = 16
    private static let attackFrames = 3
    private static let attackOverMedianDb = 3.5
    /// Anchor: blocks of 8 beats. Also grid.
    static let anchorBeats = 8
    private static let anchorRatio = 0.5
    private static let nearFrames = 2
    /// The slope is estimated only when the beats found span at least 8 beats. Also grid.
    static let minFitSpanBeats = 8
    /// Outliers: beyond max(15 ms, 3 robust deviations) from the line. Also grid.
    static let outlierMinSec = 0.015
    private static let outlierSigmas: Double = 3
    private static let downbeatTie = 0.9
    private static var phraseBeats: Int { phraseBars * beatsPerBar }
    /// Minimum region (s) to estimate the tempo. Also grid.
    static let minRegionSec = 4

    /// Per-window energies of the whole track (global indexes: window w = [w, w + 1) / framesPerSec s).
    public struct BandEnergies: Sendable {
        /// 10 ms windows (the incomplete last one does not count).
        public var count: Int
        /// Energies (mean of squares) of the three bands.
        public var low: [Double]
        public var mid: [Double]
        public var high: [Double]
        /// Floor of each band's energies (for dB levels).
        public var lowFloor: Double
        public var midFloor: Double
        public var highFloor: Double
    }

    /// Reduced mono signal (~11 kHz) in chunks of reducedChunk samples; the buffer is reused (do not keep it).
    public typealias ReducedHandler = (UnsafeBufferPointer<Float>, Double) -> Void

    static func createBeatAnalyzer(sampleRate: Double, durationSec: Double,
                                   onReduced: ReducedHandler? = nil) throws -> BeatAnalyzer {
        try BeatAnalyzer(sampleRate: sampleRate, durationSec: durationSec, onReduced: onReduced)
    }

    /// SF `BeatAnalyzer`.
    final class BeatAnalyzer {
        private let factor: Int
        let rate: Double
        private let lowAlpha: Double
        private let highAlpha: Double
        private let midLowAlpha: Double
        private let midHighAlpha: Double
        private let onReduced: ReducedHandler?
        private let reducedBuf: UnsafeMutableBufferPointer<Float>

        private var lowEnergy = AutoMixGrowable()
        private var midEnergy = AutoMixGrowable()
        private var highEnergy = AutoMixGrowable()
        private var channels = 0
        private var closed = false
        private var closedBands: BandEnergies?
        private var groupSum = 0.0
        private var groupCount = 0
        private var lowState = 0.0
        private var highState = 0.0
        private var midLowState = 0.0
        private var midHighState = 0.0
        private var lowSq = 0.0
        private var midSq = 0.0
        private var highSq = 0.0
        private var reduced = 0
        private var windowStart = 0
        private var windowEnd = 0
        private var lowTotal = 0.0
        private var midTotal = 0.0
        private var highTotal = 0.0
        private var chunkFill = 0

        init(sampleRate: Double, durationSec: Double, onReduced: ReducedHandler?) throws {
            if !sampleRate.isFinite || sampleRate < AutoMixBeats.minSampleRate {
                throw AutoMixAnalysisError("invalid sampleRate (minimum \(Int(AutoMixBeats.minSampleRate)) Hz): \(sampleRate)")
            }
            if !durationSec.isFinite || durationSec <= 0 { throw AutoMixAnalysisError("invalid durationSec: \(durationSec)") }
            factor = max(1, Int(JSMath.round(sampleRate / AutoMixBeats.targetRate)))
            rate = sampleRate / Double(factor)
            lowAlpha = 1 - exp((-2 * Double.pi * AutoMixBeats.lowCutoffHz) / rate)
            highAlpha = 1 - exp((-2 * Double.pi * AutoMixBeats.highCutoffHz) / rate)
            midLowAlpha = 1 - exp((-2 * Double.pi * AutoMixBeats.midLowHz) / rate)
            midHighAlpha = 1 - exp((-2 * Double.pi * AutoMixBeats.midHighHz) / rate)
            self.onReduced = onReduced
            reducedBuf = .allocate(capacity: AutoMixBeats.reducedChunk)
            reducedBuf.initialize(repeating: 0)
            windowEnd = bound(1)
        }

        deinit { reducedBuf.deallocate() }

        /// First reduced sample of window w (at 11025 Hz a window is 110.25 samples).
        private func bound(_ w: Int) -> Int { Int(JSMath.round((Double(w) * rate) / Double(AutoMixBeats.framesPerSec))) }

        func push(_ left: [Float], _ right: [Float]? = nil) throws {
            try left.withUnsafeBufferPointer { l in
                if let right {
                    try right.withUnsafeBufferPointer { r in try push(l, r) }
                } else {
                    try push(l, nil)
                }
            }
        }

        /// Adds a piece of the track (channels fixed by the first push; arrays not kept).
        func push(_ left: UnsafeBufferPointer<Float>, _ right: UnsafeBufferPointer<Float>?) throws {
            if closed { throw AutoMixAnalysisError("analysis already closed") }
            if let right, right.count != left.count { throw AutoMixAnalysisError("channels of different length") }
            let pushChannels = right != nil ? 2 : 1
            if channels == 0 {
                channels = pushChannels
            } else if pushChannels != channels {
                throw AutoMixAnalysisError("channel count changed: from \(channels) to \(pushChannels)")
            }
            let d = factor
            let scale = 1 / Double(d * pushChannels)
            let la = lowAlpha, ha = highAlpha, mla = midLowAlpha, mha = midHighAlpha
            let buf = reducedBuf, give = onReduced, r = rate
            var acc = groupSum, cnt = groupCount
            var lp = lowState, hp = highState, mlp = midLowState, mhp = midHighState
            var ls = lowSq, ms = midSq, hs = highSq
            var m = reduced, start = windowStart, end = windowEnd
            var lt = lowTotal, mt = midTotal, ht = highTotal
            var fill = chunkFill
            let len = left.count
            var from = 0
            var carry = acc
            let chunk = AutoMixBeats.reducedChunk
            for i in 0..<len {
                if let right { acc += Double(left[i]) + Double(right[i]) } else { acc += Double(left[i]) }
                cnt += 1
                if cnt == d {
                    if acc - acc != 0 { acc = finiteSum(carry, left, right, from, i + 1) }
                    let x = acc * scale
                    acc = 0
                    cnt = 0
                    carry = 0
                    from = i + 1
                    lp += la * (x - lp)
                    ls += lp * lp
                    hp += ha * (x - hp)
                    let h = x - hp
                    hs += h * h
                    mlp += mla * (x - mlp)
                    mhp += mha * (x - mhp)
                    let md = mhp - mlp
                    ms += md * md
                    buf[fill] = Float(x)
                    fill += 1
                    if fill == chunk {
                        fill = 0
                        if let give { give(UnsafeBufferPointer(buf), r) }
                    }
                    m += 1
                    if m == end {
                        let n = Double(end - start)
                        let le = ls / n
                        let me = ms / n
                        let he = hs / n
                        lowEnergy.push(le)
                        midEnergy.push(me)
                        highEnergy.push(he)
                        lt += le
                        mt += me
                        ht += he
                        ls = 0
                        ms = 0
                        hs = 0
                        start = end
                        end = bound(lowEnergy.length + 1)
                    }
                }
            }
            if acc - acc != 0 { acc = finiteSum(carry, left, right, from, len) }
            groupSum = acc; groupCount = cnt
            lowState = lp; highState = hp; midLowState = mlp; midHighState = mhp
            lowSq = ls; midSq = ms; highSq = hs
            reduced = m; windowStart = start; windowEnd = end
            lowTotal = lt; midTotal = mt; highTotal = ht
            chunkFill = fill
        }

        /// Closes the analysis on the effective bounds of the track (startSec/endSec of TrackAnalysis). Invalid bounds:
        /// error (the analysis stays open). Afterwards push is an error; finish can be called again (same result). At the
        /// first valid call the last reduced chunk, if any, goes to onReduced.
        func finish(startSec: Double, endSec: Double) throws -> RhythmAnalysis {
            try AutoMixBeats.analyze(close(startSec: startSec, endSec: endSec), startSec, endSec)
        }

        /// Validates the bounds and closes (once): flushes the reduced signal and freezes the energies.
        func close(startSec: Double, endSec: Double) throws -> BandEnergies {
            if !startSec.isFinite || !endSec.isFinite || endSec < startSec {
                throw AutoMixAnalysisError("invalid bounds: \(startSec)..\(endSec)")
            }
            closed = true
            if chunkFill > 0 {
                let rest = UnsafeBufferPointer(rebasing: reducedBuf[0..<chunkFill])
                chunkFill = 0
                if let onReduced { onReduced(rest, rate) }
            }
            if let closedBands { return closedBands }
            let count = lowEnergy.length
            let b = BandEnergies(count: count, low: lowEnergy.view(), mid: midEnergy.view(), high: highEnergy.view(),
                                 lowFloor: AutoMixBeats.floorOf(lowTotal, count),
                                 midFloor: AutoMixBeats.floorOf(midTotal, count),
                                 highFloor: AutoMixBeats.floorOf(highTotal, count))
            closedBands = b
            return b
        }

        /// Per-window energies of the three bands, after finish (before: error "analysis not closed").
        func bands() throws -> BandEnergies {
            guard let closedBands else { throw AutoMixAnalysisError("analysis not closed") }
            return closedBands
        }
    }

    /// `start` plus the mono sum of samples [from, to), non-finite values counted as 0 (same order as push).
    private static func finiteSum(_ start: Double, _ left: UnsafeBufferPointer<Float>, _ right: UnsafeBufferPointer<Float>?,
                                  _ from: Int, _ to: Int) -> Double {
        var sum = start
        var i = from
        while i < to {
            var l = Double(left[i])
            if l - l != 0 { l = 0 }
            if let right {
                var r = Double(right[i])
                if r - r != 0 { r = 0 }
                sum += l + r
            } else {
                sum += l
            }
            i += 1
        }
        return sum
    }

    private static func floorOf(_ total: Double, _ count: Int) -> Double {
        max(floorAbsolute, (count > 0 ? total / Double(count) : 0) * floorRelative)
    }

    /// Level (dB) of an energy above its band's floor. Also structure.
    static func toDb(_ e: Double, _ floor: Double) -> Double { 10 * log10(e + floor) }

    @inline(__always) private static func positive(_ v: Double) -> Double { v > 0 ? v : 0 }

    static func analyze(_ track: BandEnergies, _ startSec: Double, _ endSec: Double) -> RhythmAnalysis {
        let introTo = min(endSec, startSec + rhythmRegionSec)
        let outroFrom = max(startSec, endSec - rhythmRegionSec)
        let intro = region(track, startSec, introTo, .start)
        let outro = region(track, outroFrom, endSec, .end)
        return RhythmAnalysis(intro: intro?.grid, outro: outro?.grid, introPhrases: intro?.phrases ?? [],
                              outroPhrases: outro?.phrases ?? [])
    }

    enum Edge: Sendable { case start, end }

    /// Curves of a stretch, in local indexes (window e0 = 0). For grid.
    struct RegionCurves {
        /// Onsets: sum over the bands of the dB rises clamped to maxRiseDb (local mean not yet removed).
        var onset: [Double]
        var lowDb: [Double]
        var midDb: [Double]
        var highDb: [Double]
    }

    /// Levels and onsets on windows [e0, e1). Before window 0 of the track there is silence. For grid.
    static func onsetCurves(_ bands: BandEnergies, _ e0: Int, _ e1: Int, _ threeBands: Bool) -> RegionCurves {
        let n = e1 - e0
        var out = [Double](repeating: 0, count: n)
        var lowDb = [Double](repeating: 0, count: n)
        var midDb = [Double](repeating: 0, count: n)
        var highDb = [Double](repeating: 0, count: n)
        let lowFloor = bands.lowFloor, midFloor = bands.midFloor, highFloor = bands.highFloor
        var prevLow = e0 > 0 ? toDb(bands.low[e0 - 1], lowFloor) : toDb(0, lowFloor)
        var prevMid = e0 > 0 ? toDb(bands.mid[e0 - 1], midFloor) : toDb(0, midFloor)
        var prevHigh = e0 > 0 ? toDb(bands.high[e0 - 1], highFloor) : toDb(0, highFloor)
        for w in e0..<max(e0, e1) {
            let l = toDb(bands.low[w], lowFloor)
            let md = toDb(bands.mid[w], midFloor)
            let h = toDb(bands.high[w], highFloor)
            let dl = l - prevLow
            let dh = h - prevHigh
            let rl = dl > 0 ? (dl < maxRiseDb ? dl : maxRiseDb) : 0
            let rh = dh > 0 ? (dh < maxRiseDb ? dh : maxRiseDb) : 0
            if threeBands {
                let dm = md - prevMid
                let rm = dm > 0 ? (dm < maxRiseDb ? dm : maxRiseDb) : 0
                out[w - e0] = rl + rm + rh
            } else {
                out[w - e0] = rl + rh
            }
            lowDb[w - e0] = l
            midDb[w - e0] = md
            highDb[w - e0] = h
            prevLow = l
            prevMid = md
            prevHigh = h
        }
        return RegionCurves(onset: out, lowDb: lowDb, midDb: midDb, highDb: highDb)
    }

    /// Onset, not a recovery: after the rise the level exceeds the band's median over ±localMeanFrames by at least
    /// attackOverMedianDb, in at least one band of the curve (mids only with threeBands). For grid.
    static func attackTest(_ curves: RegionCurves, _ threeBands: Bool) -> (Int) -> Bool {
        var scratch = [Double](repeating: 0, count: 2 * localMeanFrames + 1)
        let n = curves.lowDb.count
        func rises(_ db: [Double], _ k: Int) -> Bool {
            var level = -Double.infinity
            var w = k
            while w < min(n, k + attackFrames) {
                if db[w] > level { level = db[w] }
                w += 1
            }
            let lo = max(0, k - localMeanFrames)
            let hi = min(n, k + localMeanFrames + 1)
            let count = hi - lo
            return scratch.withUnsafeMutableBufferPointer { s -> Bool in
                for j in 0..<count { s[j] = db[lo + j] }
                var window = UnsafeMutableBufferPointer(rebasing: s[0..<count])
                window.sort()
                return level - window[count >> 1] >= attackOverMedianDb
            }
        }
        let lowDb = curves.lowDb, midDb = curves.midDb, highDb = curves.highDb
        if threeBands { return { k in rises(lowDb, k) || rises(highDb, k) || rises(midDb, k) } }
        return { k in rises(lowDb, k) || rises(highDb, k) }
    }

    /// Curve minus its mean over the nearby windows (±localMeanFrames, truncated at the edges). For grid.
    static func minusLocalMean(_ x: [Double]) -> [Double] {
        let n = x.count
        var out = [Double](repeating: 0, count: n)
        var sum = 0.0
        var lo = 0
        var hi = 0
        for w in 0..<n {
            let wantHi = min(n, w + localMeanFrames + 1)
            while hi < wantHi { sum += x[hi]; hi += 1 }
            let wantLo = max(0, w - localMeanFrames)
            while lo < wantLo { sum -= x[lo]; lo += 1 }
            out[w] = x[w] - sum / Double(hi - lo)
        }
        return out
    }

    /// Maximum of the (rectified) curve between windows round(p) ± nearFrames, inside [lo, hi). For grid.
    static func maxNear(_ x: [Double], _ p: Double, _ lo: Int, _ hi: Int) -> Double {
        let c = Int(JSMath.round(p))
        var best = 0.0
        var w = max(lo, c - nearFrames)
        while w <= min(hi - 1, c + nearFrames) {
            if x[w] > best { best = x[w] }
            w += 1
        }
        return best
    }

    /// Bass onset around global window p: maximum rise of the amplitude (RMS) within ±nearFrames. For grid.
    static func bassRiseNear(_ track: BandEnergies, _ p: Double) -> Double {
        let c = Int(JSMath.round(p))
        var best = 0.0
        var w = max(1, c - nearFrames)
        while w <= min(track.count - 1, c + nearFrames) {
            let rise = track.low[w].squareRoot() - track.low[w - 1].squareRoot()
            if rise > best { best = rise }
            w += 1
        }
        return best
    }

    /// Offset (-0.5...0.5) of the vertex of the parabola through three values around a maximum y0. Also grid.
    static func parabolicOffset(_ ym: Double, _ y0: Double, _ yp: Double) -> Double {
        let denom = ym - 2 * y0 + yp
        return denom < 0 ? max(-0.5, min(0.5, (0.5 * (ym - yp)) / denom)) : 0
    }

    /// Clear-onset threshold from the sums of the rectified curve over `frames` windows. Also grid.
    static func clearLevel(_ sum: Double, _ sq: Double, _ frames: Int) -> Double {
        let mean = sum / Double(frames)
        let std = max(0, sq / Double(frames) - mean * mean).squareRoot()
        return max(minOnsetDb, mean + clearSigmas * std)
    }

    /// Beat around predicted position p (windows) with `period`: the curve's peak within ±searchFraction of the period
    /// inside [r0, r1); if it is a clear onset, its position with parabolic interpolation, otherwise NaN. Also grid.
    static func findBeat(_ x: [Double], _ p: Double, _ period: Double, _ r0: Int, _ r1: Int, _ clear: Double,
                         _ isAttack: (Int) -> Bool) -> Double {
        let reach = searchFraction * period
        let lo = max(r0, Int((p - reach).rounded(.up)))
        let hi = min(r1 - 1, Int((p + reach).rounded(.down)))
        var k = -1
        var peak = clear
        var w = lo
        while w <= hi {
            if x[w] >= peak && (k < 0 || x[w] > peak) {
                peak = x[w]
                k = w
            }
            w += 1
        }
        if k < 0 || !isAttack(k) { return .nan }
        let ym = k > 0 ? positive(x[k - 1]) : 0
        let yp = k + 1 < x.count ? positive(x[k + 1]) : 0
        return Double(k) + parabolicOffset(ym, peak, yp)
    }

    /// Candidate downbeat phases from the per-phase sums of bass rises: those within downbeatTie of the best (all if
    /// the bass is silent). Also grid.
    static func downbeatCandidates(_ sums: [Double]) -> [Bool] {
        var top = -Double.infinity
        for v in sums {
            if v.isNaN || top.isNaN { top = .nan } else if v > top { top = v }
        }
        return sums.map { !(top > 0) || $0 >= downbeatTie * top }
    }

    /// Log-normal tempo weight for a lag of `lag` windows.
    private static func tempoWeight(_ lag: Int) -> Double {
        let octaves = log2(Double(60 * framesPerSec) / Double(lag) / tempoCenterBpm) / tempoSigmaOctaves
        return exp(-0.5 * octaves * octaves)
    }

    /// Period (windows, fractional) from the weighted autocorrelation of the curve in [r0, r1); nil if not estimable.
    /// SF `periodSteps` without the yields. For grid.
    static func period(_ xs: [Double], _ r0: Int, _ r1: Int) -> Double? {
        let minLag = Int(JSMath.round(Double(60 * framesPerSec) / maxBpm))
        let maxLag = Int(JSMath.round(Double(60 * framesPerSec) / minBpm))
        if r1 - r0 <= maxLag + 4 { return nil }
        var scores = [Double](repeating: 0, count: maxLag + 5)
        xs.withUnsafeBufferPointer { x in
            var lag = minLag - 1
            while lag <= maxLag + 1 {
                var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0
                let common = r1 - lag - 3
                var i = r0
                var j = r0 + lag
                while i < common {
                    let v = x[i]
                    s0 += v * x[j]
                    s1 += v * x[j + 1]
                    s2 += v * x[j + 2]
                    s3 += v * x[j + 3]
                    i += 1
                    j += 1
                }
                i = common
                while i < r1 - lag { s0 += x[i] * x[i + lag]; i += 1 }
                i = common
                while i < r1 - lag - 1 { s1 += x[i] * x[i + lag + 1]; i += 1 }
                i = common
                while i < r1 - lag - 2 { s2 += x[i] * x[i + lag + 2]; i += 1 }
                scores[lag] = (s0 / Double(r1 - lag - r0)) * tempoWeight(lag)
                scores[lag + 1] = (s1 / Double(r1 - lag - 1 - r0)) * tempoWeight(lag + 1)
                scores[lag + 2] = (s2 / Double(r1 - lag - 2 - r0)) * tempoWeight(lag + 2)
                scores[lag + 3] = (s3 / Double(r1 - lag - 3 - r0)) * tempoWeight(lag + 3)
                lag += 4
            }
        }
        var best = minLag
        for lag in (minLag + 1)...maxLag where scores[lag] > scores[best] { best = lag }
        if !(scores[best] > 0) { return nil }
        let delta = parabolicOffset(scores[best - 1], scores[best], scores[best + 1])
        return max(Double(minLag), min(Double(maxLag), Double(best) + delta))
    }

    /// Grid anchor: blocks of anchorBeats beats from the edge inward; in each block the phase with the largest onset
    /// sum. The first block from the edge with at least anchorRatio of the best score wins; nil without onsets.
    private static func findAnchor(_ x: [Double], _ r0: Int, _ r1: Int, _ period: Double, _ edge: Edge) -> Double? {
        let span = Double(anchorBeats) * period
        let blocks = max(1, Int((Double(r1 - r0) / span).rounded(.down)))
        let phases = max(1, Int(period.rounded(.down)))
        var found: [(score: Double, frame: Double)] = []
        var bestScore = 0.0
        for b in 0..<blocks {
            let blockStart = edge == .start ? Double(r0) + Double(b) * span : Double(r1) - Double(b + 1) * span
            var score = 0.0
            var frame = blockStart
            for phase in 0..<phases {
                var s = 0.0
                for k in 0..<anchorBeats { s += maxNear(x, blockStart + Double(phase) + Double(k) * period, r0, r1) }
                if s > score {
                    score = s
                    frame = blockStart + Double(phase)
                }
            }
            found.append((score, frame))
            if score > bestScore { bestScore = score }
        }
        if !(bestScore > 0) { return nil }
        for f in found where f.score >= anchorRatio * bestScore { return f.frame }
        return nil
    }

    /// Beats found: index relative to the anchor and instant (windows, fractional).
    private struct Beats {
        var ns: [Int] = []
        var ts: [Double] = []
    }

    private struct Line {
        var a: Double
        var b: Double
    }

    /// Line t = a + b n by least squares on the chosen beats; with a short span the slope stays `period`.
    private static func fitLine(_ beats: Beats, _ keep: (Int) -> Bool, _ period: Double) -> Line? {
        var count = 0
        var sn = 0.0, st = 0.0
        var nMin = Double.infinity, nMax = -Double.infinity
        for i in beats.ns.indices {
            if !keep(i) { continue }
            count += 1
            let n = Double(beats.ns[i])
            sn += n
            st += beats.ts[i]
            if n < nMin { nMin = n }
            if n > nMax { nMax = n }
        }
        if count == 0 { return nil }
        let nMean = sn / Double(count)
        let tMean = st / Double(count)
        if nMax - nMin < Double(minFitSpanBeats) { return Line(a: tMean - period * nMean, b: period) }
        var sxx = 0.0, sxy = 0.0
        for i in beats.ns.indices {
            if !keep(i) { continue }
            let dn = Double(beats.ns[i]) - nMean
            sxx += dn * dn
            sxy += dn * (beats.ts[i] - tMean)
        }
        let b = sxy / sxx
        if !(b > period * (1 - searchFraction) && b < period * (1 + searchFraction)) {
            return Line(a: tMean - period * nMean, b: period)
        }
        return Line(a: tMean - b * nMean, b: b)
    }

    /// Follows the grid from the anchor: first toward the edge, then inward.
    private static func followGrid(_ x: [Double], _ r0: Int, _ r1: Int, _ period: Double, _ anchor: Double, _ clear: Double,
                                   _ edge: Edge, _ isAttack: (Int) -> Bool) -> Beats {
        var beats = Beats()
        var line = Line(a: anchor, b: period)
        func visit(_ n: Int) -> Bool {
            let p = line.a + line.b * Double(n)
            if p < Double(r0) || p >= Double(r1) { return false }
            let t = findBeat(x, p, line.b, r0, r1, clear, isAttack)
            if t == t {
                beats.ns.append(n)
                beats.ts.append(t)
                line = fitLine(beats, { _ in true }, period) ?? line
            }
            return true
        }
        let outward = edge == .start ? -1 : 1
        _ = visit(0)
        var n = outward
        while visit(n) { n += outward }
        n = -outward
        while visit(n) { n -= outward }
        return beats
    }

    /// Final line without outliers (two passes): line and kept beats.
    private static func robustFit(_ beats: Beats, _ period: Double, _ anchor: Double) -> (line: Line, keep: [Bool]) {
        var line = fitLine(beats, { _ in true }, period) ?? Line(a: anchor, b: period)
        var keep = beats.ns.map { _ in true }
        var pass = 0
        while pass < 2 && !beats.ns.isEmpty {
            let fit = line
            let residuals = beats.ns.indices.map { i in abs(beats.ts[i] - (fit.a + fit.b * Double(beats.ns[i]))) }
            let sorted = residuals.sorted()
            let mad = sorted[sorted.count / 2]
            let limit = max(outlierMinSec * Double(framesPerSec), outlierSigmas * 1.4826 * mad)
            keep = residuals.map { $0 <= limit }
            let kept = keep
            line = fitLine(beats, { kept[$0] }, period) ?? line
            pass += 1
        }
        return (line, keep)
    }

    /// Non-negative modulo (also for negative k).
    static func mod(_ k: Int, _ m: Int) -> Int { ((k % m) + m) % m }

    private typealias RegionResult = (grid: BeatGrid, phrases: [Double])

    /// Grid and phrases of a region: first with the two-band curve; if nil or below reliableConfidence, again with the
    /// three-band curve, and the more reliable one wins (the first on a tie).
    private static func region(_ data: BandEnergies, _ fromSec: Double, _ toSec: Double, _ edge: Edge) -> RegionResult? {
        let first = regionAttempt(data, fromSec, toSec, edge, false)
        if let first, first.grid.confidence >= reliableConfidence { return first }
        let second = regionAttempt(data, fromSec, toSec, edge, true)
        if let second, first == nil || second.grid.confidence > first!.grid.confidence { return second }
        return first
    }

    /// One attempt on a region [fromSec, toSec]; nil without onsets or tempo. Works only on the region's windows plus
    /// regionMarginFrames per side (local indexes: window e0 = 0).
    private static func regionAttempt(_ data: BandEnergies, _ fromSec: Double, _ toSec: Double, _ edge: Edge,
                                      _ threeBands: Bool) -> RegionResult? {
        let fps = Double(framesPerSec)
        let g0 = max(0, min(data.count, Int(JSMath.round(fromSec * fps))))
        let g1 = max(0, min(data.count, Int(JSMath.round(toSec * fps))))
        if g1 - g0 < minRegionSec * framesPerSec { return nil }
        let e0 = max(0, g0 - regionMarginFrames)
        let e1 = min(data.count, g1 + regionMarginFrames)
        let r0 = g0 - e0
        let r1 = g1 - e0
        let curves = onsetCurves(data, e0, e1, threeBands)
        let x = minusLocalMean(curves.onset)

        var sum = 0.0, sq = 0.0
        var anyOnset = false
        for w in r0..<r1 {
            let v = positive(x[w])
            sum += v
            sq += v * v
            if v >= minOnsetDb { anyOnset = true }
        }
        if !anyOnset { return nil }
        let clear = clearLevel(sum, sq, r1 - r0)

        guard let period = period(x, r0, r1) else { return nil }
        guard let anchor = findAnchor(x, r0, r1, period, edge) else { return nil }

        let beats = followGrid(x, r0, r1, period, anchor, clear, edge, attackTest(curves, threeBands))
        let (line, keep) = robustFit(beats, period, anchor)
        let a = line.a, b = line.b

        let nLo = Int(((Double(r0) - a) / b).rounded(.up))
        let nHi = Int(((Double(r1) - a) / b).rounded(.up)) - 1
        let expected = max(0, nHi - nLo + 1)
        var onGrid = [UInt8](repeating: 0, count: expected)
        var inliers = 0
        var sqRes = 0.0
        for i in beats.ns.indices {
            if !keep[i] || beats.ns[i] < nLo || beats.ns[i] > nHi { continue }
            let r = beats.ts[i] - (a + b * Double(beats.ns[i]))
            onGrid[beats.ns[i] - nLo] = 1
            inliers += 1
            sqRes += r * r
        }
        var isActive = [UInt8](repeating: 0, count: expected)
        var active = 0
        for k in 0..<expected {
            var j = max(0, k - activeBeats)
            while j <= min(expected - 1, k + activeBeats) {
                if onGrid[j] != 0 {
                    isActive[k] = 1
                    active += 1
                    break
                }
                j += 1
            }
        }
        let edgeFrom = edge == .start ? 0 : max(0, expected - edgeBeats)
        let edgeTo = edge == .start ? min(expected, edgeBeats) : expected
        var edgeActive = 0
        var k = edgeFrom
        while k < edgeTo { edgeActive += Int(isActive[k]); k += 1 }
        let edgeShare = edgeTo > edgeFrom ? Double(edgeActive) / Double(edgeTo - edgeFrom) : 0
        let variance = inliers > 0 ? sqRes / Double(inliers) / pow(fps, 2) - quantizationVar : pow(rmsLimitSec, 2)
        let rmsSec = max(0, variance).squareRoot()
        let share = min(1, Double(inliers) / max(1, Double(active), (minActiveShare * Double(expected)).rounded(.up)))
        let confidence = max(0, min(1, share * edgeShare * (1 - rmsSec / rmsLimitSec)))

        let global = Line(a: a + Double(e0), b: b)
        let (phase, phraseShift) = downbeatAndPhrases(data, global, nLo, nHi)
        let first = nLo + mod(phase - nLo, beatsPerBar)
        let time = { (k: Int) in (global.a + b * Double(k) + frameTimeOffset) / fps }
        var phrases: [Double] = []
        var p = nLo + mod(phraseShift - nLo, phraseBeats)
        while p <= nHi {
            phrases.append(time(p))
            p += phraseBeats
        }
        let grid = BeatGrid(bpm: (60 * fps) / b, downbeatSec: time(first), confidence: confidence, fromSec: fromSec, toSec: toSec)
        return (grid, phrases)
    }

    /// Downbeat and phrases (beat indexes of `line`, in global windows, between nLo and nHi).
    private static func downbeatAndPhrases(_ data: BandEnergies, _ line: Line, _ nLo: Int, _ nHi: Int) -> (phase: Int, phraseShift: Int) {
        let a = line.a, b = line.b
        var bars = [0.0, 0, 0, 0]
        if nLo <= nHi { for k in nLo...nHi { bars[mod(k, beatsPerBar)] += bassRiseNear(data, a + b * Double(k)) } }
        let candidate = downbeatCandidates(bars)

        let frameOf = { (k: Int) in Int(JSMath.round(a + b * Double(k))) }
        let f0 = max(0, frameOf(nLo - beatsPerBar))
        let f1 = min(data.count, frameOf(nHi + beatsPerBar))
        var lowSum = [Double](repeating: 0, count: max(0, f1 - f0) + 1)
        var highSum = [Double](repeating: 0, count: max(0, f1 - f0) + 1)
        var w = f0
        while w < f1 {
            lowSum[w - f0 + 1] = lowSum[w - f0] + data.low[w]
            highSum[w - f0 + 1] = highSum[w - f0] + data.high[w]
            w += 1
        }
        func level(_ k: Int) -> (Double, Double)? {
            let s = frameOf(k)
            let e = frameOf(k + beatsPerBar)
            if s < f0 || e > f1 || e <= s { return nil }
            let n = Double(e - s)
            return (toDb((lowSum[e - f0] - lowSum[s - f0]) / n, data.lowFloor),
                    toDb((highSum[e - f0] - highSum[s - f0]) / n, data.highFloor))
        }
        var scores = [Double](repeating: 0, count: phraseBeats)
        if nLo <= nHi {
            for k in nLo...nHi {
                if let before = level(k - beatsPerBar), let after = level(k) {
                    scores[mod(k, phraseBeats)] += abs(after.0 - before.0) + abs(after.1 - before.1)
                }
            }
        }
        var phraseShift = -1
        for s in 0..<phraseBeats {
            if !candidate[s % beatsPerBar] { continue }
            if phraseShift < 0 || scores[s] > scores[phraseShift] { phraseShift = s }
        }
        // SF: phraseShift % 4 (−1 when no phase is a candidate, which cannot happen: the best phase always is)
        return (phraseShift % beatsPerBar, phraseShift)
    }
}
