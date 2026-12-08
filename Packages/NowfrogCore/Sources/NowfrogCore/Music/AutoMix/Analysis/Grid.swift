import Foundation

// Whole-track bar grid for smart AutoMix (SF src/core/automix/grid.ts): bars (downbeats) from start to end with a
// confidence per bar. Works on the per-window energies of AutoMixBeats (bands()) and keeps only per-window curves or
// per-beat data, never samples.
//
// - three-band onset curve (low, mid, high) on the whole track minus the local mean (AutoMixBeats.onsetCurves and
//   minusLocalMean, computed in chunks of chunkFrames windows as in SF);
// - tempo: period of every gridWindowSec window every gridHopSec (weighted autocorrelation), then the median of the
//   periods weighted by the autocorrelation at the period found;
// - anchor: the block of 8 beats (and phase) with the largest onset sum in the whole track;
// - following from the anchor toward the end and then toward the start with AutoMixBeats.findBeat, the line that
//   predicts the next beat fitted on the last gridLocalFitBeats beats found (follows slow drifts and tempo changes);
// - final position of each beat: line centred on the beats found within ±gridLocalFitBeats/2 (without outliers), or
//   the follower's prediction when none is around;
// - downbeat: the phase mod 4 with the largest sum of bass rises; on a tie a reliable edge grid decides;
// - barConfidence[i] = share of beats found among bars i-2...i+2 × (1 - local RMS deviation / 30 ms).
// SF runs this step-wise (songGridSteps); here it runs in one go.

public enum AutoMixGrid {
    /// Windows (s) the local tempo is estimated on and hop between them.
    public static let gridWindowSec = 30
    public static let gridHopSec = 15
    /// Beats found the local line is fitted on (follows slow drifts).
    public static let gridLocalFitBeats = 16
    /// Beats per step of SF songGridSteps (kept for reference: no steps here).
    public static let gridBeatsPerStep = 64

    private static let chunkFrames = 15 * AutoMixBeats.framesPerSec
    private static let meanMarginFrames = AutoMixBeats.localMeanFrames
    private static let outlierFrames = AutoMixBeats.outlierMinSec * Double(AutoMixBeats.framesPerSec)
    private static let confidenceBars = 2
    private static let edgeMatchBarFraction = 1.0 / 8
    private static let startToleranceFrames = 1

    private struct Line {
        var a: Double
        var b: Double
    }

    /// Grid of the whole track [startSec, endSec]; nil without onsets or tempo. Invalid bounds: error. `edges`: the
    /// rhythm at the edges (AutoMixBeats) for an uncertain downbeat.
    public static func songGrid(_ bands: AutoMixBeats.BandEnergies, startSec: Double, endSec: Double,
                                edges: RhythmAnalysis) throws -> SongGrid? {
        if !startSec.isFinite || !endSec.isFinite || endSec < startSec {
            throw AutoMixAnalysisError("invalid bounds: \(startSec)..\(endSec)")
        }
        return grid(bands, startSec, endSec, edges)
    }

    private static func grid(_ bands: AutoMixBeats.BandEnergies, _ startSec: Double, _ endSec: Double,
                             _ edges: RhythmAnalysis) -> SongGrid? {
        let fps = Double(AutoMixBeats.framesPerSec)
        let g0 = max(0, min(bands.count, Int(JSMath.round(startSec * fps))))
        let g1 = max(0, min(bands.count, Int(JSMath.round(endSec * fps))))
        if g1 - g0 < AutoMixBeats.minRegionSec * AutoMixBeats.framesPerSec { return nil }
        let e0 = max(0, g0 - AutoMixBeats.regionMarginFrames)
        let e1 = min(bands.count, g1 + AutoMixBeats.regionMarginFrames)
        let r0 = g0 - e0
        let r1 = g1 - e0

        let curves = curvesOf(bands, e0, e1)
        guard let attacks = attackCurve(curves.onset, r0, r1) else { return nil }
        let x = attacks.x, clear = attacks.clear
        guard let period = tempo(x, r0, r1) else { return nil }
        guard let anchor = anchorOf(x, r0, r1, period) else { return nil }

        let isAttack = AutoMixBeats.attackTest(curves, true)
        let track = follow(x, r0, r1, period, anchor, clear, isAttack)
        let beats = settle(track, period, bands, e0)

        let phase = downbeatPhase(beats, track.nMin, period, e0, edges)
        let count = beats.t.count
        let toSec = { (frame: Double) in (frame + Double(e0) + AutoMixBeats.frameTimeOffset) / fps }
        var barBeats: [Int] = []
        var bars: [Double] = []
        let fromSec = max(0, startSec - Double(startToleranceFrames) / fps)
        var j = AutoMixBeats.mod(phase - track.nMin, AutoMixBeats.beatsPerBar)
        while j < count {
            let sec = toSec(beats.t[j])
            if sec >= fromSec && sec < endSec {
                barBeats.append(j)
                bars.append(sec)
            }
            j += AutoMixBeats.beatsPerBar
        }
        if bars.isEmpty { return nil }

        var foundSum = [Double](repeating: 0, count: count + 1)
        var sqSum = [Double](repeating: 0, count: count + 1)
        for j in 0..<count {
            foundSum[j + 1] = foundSum[j] + Double(beats.inlier[j])
            sqSum[j + 1] = sqSum[j] + beats.sqResidual[j]
        }
        let nb = bars.count
        var barConfidence: [Double] = []
        barConfidence.reserveCapacity(nb)
        var total = 0.0
        for i in 0..<nb {
            let from = barBeats[max(0, i - confidenceBars)]
            let to = min(count, barBeats[min(nb - 1, i + confidenceBars)] + AutoMixBeats.beatsPerBar)
            let found = foundSum[to] - foundSum[from]
            var c = 0.0
            if found > 0 {
                let variance = (sqSum[to] - sqSum[from]) / found / pow(fps, 2) - AutoMixBeats.quantizationVar
                let rmsSec = max(0, variance).squareRoot()
                c = max(0, min(1, (found / Double(to - from)) * (1 - rmsSec / AutoMixBeats.rmsLimitSec)))
            }
            barConfidence.append(c)
            total += c
        }
        let bpm = nb >= 2
            ? (60 * Double(AutoMixBeats.beatsPerBar) * Double(nb - 1)) / (bars[nb - 1] - bars[0])
            : (60 * fps) / period
        return SongGrid(bpm: bpm, confidence: total / Double(nb), bars: bars, barConfidence: barConfidence)
    }

    /// Three-band curves on windows [e0, e1), in chunks of chunkFrames (same numbers as the whole curve).
    private static func curvesOf(_ bands: AutoMixBeats.BandEnergies, _ e0: Int, _ e1: Int) -> AutoMixBeats.RegionCurves {
        let n = e1 - e0
        var curves = AutoMixBeats.RegionCurves(onset: [], lowDb: [], midDb: [], highDb: [])
        for keyPath in [\AutoMixBeats.RegionCurves.onset, \.lowDb, \.midDb, \.highDb] {
            curves[keyPath: keyPath].reserveCapacity(n)
        }
        var s = 0
        while s < n {
            let part = AutoMixBeats.onsetCurves(bands, e0 + s, e0 + min(n, s + chunkFrames), true)
            curves.onset.append(contentsOf: part.onset)
            curves.lowDb.append(contentsOf: part.lowDb)
            curves.midDb.append(contentsOf: part.midDb)
            curves.highDb.append(contentsOf: part.highDb)
            s += chunkFrames
        }
        return curves
    }

    /// Onset curve minus the local mean (in chunks, as SF) and clear-onset threshold on [r0, r1); nil if no onset
    /// reaches minOnsetDb.
    private static func attackCurve(_ onset: [Double], _ r0: Int, _ r1: Int) -> (x: [Double], clear: Double)? {
        let n = onset.count
        var x = [Double](repeating: 0, count: n)
        var sum = 0.0, sq = 0.0
        var anyOnset = false
        var s = 0
        while s < n {
            let t = min(n, s + chunkFrames)
            let lo = max(0, s - meanMarginFrames)
            let hi = min(n, t + meanMarginFrames)
            let part = AutoMixBeats.minusLocalMean(Array(onset[lo..<hi]))
            for w in s..<t { x[w] = part[w - lo] }
            var w = max(s, r0)
            while w < min(t, r1) {
                let v = x[w] > 0 ? x[w] : 0
                sum += v
                sq += v * v
                if v >= AutoMixBeats.minOnsetDb { anyOnset = true }
                w += 1
            }
            s += chunkFrames
        }
        if !anyOnset { return nil }
        return (x, AutoMixBeats.clearLevel(sum, sq, r1 - r0))
    }

    /// Period (windows) of the track: weighted median of the periods of the gridWindowSec windows.
    private static func tempo(_ x: [Double], _ r0: Int, _ r1: Int) -> Double? {
        let size = gridWindowSec * AutoMixBeats.framesPerSec
        let hop = gridHopSec * AutoMixBeats.framesPerSec
        var starts: [Int] = []
        if r1 - r0 <= size {
            starts.append(r0)
        } else {
            var s = r0
            while s + size <= r1 { starts.append(s); s += hop }
            if starts[starts.count - 1] + size < r1 { starts.append(r1 - size) }
        }
        var periods: [Double] = []
        var weights: [Double] = []
        for s in starts {
            let e = min(r1, s + size)
            if let p = AutoMixBeats.period(x, s, e) {
                let w = lagScore(x, s, e, Int(JSMath.round(p)))
                if w > 0 {
                    periods.append(p)
                    weights.append(w)
                }
            }
        }
        return weightedMedian(periods, weights)
    }

    /// Mean autocorrelation of the curve in [r0, r1) at `lag`.
    private static func lagScore(_ x: [Double], _ r0: Int, _ r1: Int, _ lag: Int) -> Double {
        var s = 0.0
        var i = r0
        while i < r1 - lag { s += x[i] * x[i + lag]; i += 1 }
        return r1 - lag > r0 ? s / Double(r1 - lag - r0) : 0
    }

    /// Weighted median (the first value, ascending, where the cumulative weights reach half); nil if empty.
    private static func weightedMedian(_ values: [Double], _ weights: [Double]) -> Double? {
        if values.isEmpty { return nil }
        // stable ascending order, as JS Array.prototype.sort
        let order = values.indices.sorted { values[$0] < values[$1] || (values[$0] == values[$1] && $0 < $1) }
        var total = 0.0
        for w in weights { total += w }
        var acc = 0.0
        for i in order {
            acc += weights[i]
            if acc >= total / 2 { return values[i] }
        }
        return values[order[order.count - 1]]
    }

    /// Anchor: blocks of anchorBeats beats from r0; the best block of the whole track (the first on a tie).
    private static func anchorOf(_ x: [Double], _ r0: Int, _ r1: Int, _ period: Double) -> Double? {
        let span = Double(AutoMixBeats.anchorBeats) * period
        let blocks = max(1, Int((Double(r1 - r0) / span).rounded(.down)))
        let phases = max(1, Int(period.rounded(.down)))
        var best = 0.0
        var frame = -1.0
        for b in 0..<blocks {
            let blockStart = Double(r0) + Double(b) * span
            for phase in 0..<phases {
                var s = 0.0
                for k in 0..<AutoMixBeats.anchorBeats {
                    s += AutoMixBeats.maxNear(x, blockStart + Double(phase) + Double(k) * period, r0, r1)
                }
                if s > best {
                    best = s
                    frame = blockStart + Double(phase)
                }
            }
        }
        return best > 0 ? frame : nil
    }

    /// Beats of the follower, by index j = n - nMin (n: beat relative to the anchor).
    private struct Track {
        var nMin: Int
        /// Predicted position (windows) and period of the line that predicted it.
        var pred: [Double]
        var slope: [Double]
        /// Position of the onset found (windows, fractional); NaN if not found.
        var found: [Double]
    }

    private struct Walk {
        var pred: [Double] = []
        var slope: [Double] = []
        var found: [Double] = []
    }

    /// Following from the anchor: toward the end (n = 0, 1, ...), then toward the start (n = -1, -2, ...).
    private static func follow(_ x: [Double], _ r0: Int, _ r1: Int, _ period: Double, _ anchor: Double, _ clear: Double,
                               _ isAttack: (Int) -> Bool) -> Track {
        func walk(_ dir: Int, _ ns: inout [Int], _ ts: inout [Double], _ start: Line, _ out: inout Walk) {
            var line = start
            var n = dir == 1 ? 0 : -1
            while true {
                let p = line.a + line.b * Double(n)
                if p < Double(r0 - startToleranceFrames) || p >= Double(r1) { return }
                let f = AutoMixBeats.findBeat(x, p, line.b, r0, r1, clear, isAttack)
                out.pred.append(p)
                out.slope.append(line.b)
                out.found.append(f)
                if f == f {
                    ns.append(n)
                    ts.append(f)
                    line = fitRange(ns, ts, max(0, ns.count - gridLocalFitBeats), ns.count, line.b, period)
                }
                n += dir
            }
        }
        var forward = Walk()
        var fns: [Int] = []
        var fts: [Double] = []
        walk(1, &fns, &fts, Line(a: anchor, b: period), &forward)
        let seed = min(fns.count, gridLocalFitBeats)
        var bns = Array(fns[0..<seed].reversed())
        var bts = Array(fts[0..<seed].reversed())
        let backStart = seed > 0 ? fitRange(bns, bts, 0, seed, period, period) : Line(a: anchor, b: period)
        var backward = Walk()
        walk(-1, &bns, &bts, backStart, &backward)

        let nb = backward.pred.count
        return Track(nMin: -nb,
                     pred: backward.pred.reversed() + forward.pred,
                     slope: backward.slope.reversed() + forward.slope,
                     found: backward.found.reversed() + forward.found)
    }

    /// Least-squares line t = a + b n on beats [from, to) of ns/ts (at least one). With a span below
    /// minFitSpanBeats, or a slope outside ±searchFraction of `period`, the slope is `fallback`.
    private static func fitRange(_ ns: [Int], _ ts: [Double], _ from: Int, _ to: Int, _ fallback: Double,
                                 _ period: Double) -> Line {
        var sn = 0.0, st = 0.0
        var nMin = Double.infinity, nMax = -Double.infinity
        for i in from..<to {
            let n = Double(ns[i])
            sn += n
            st += ts[i]
            if n < nMin { nMin = n }
            if n > nMax { nMax = n }
        }
        let count = Double(to - from)
        let nMean = sn / count
        let tMean = st / count
        var b = fallback
        if nMax - nMin >= Double(AutoMixBeats.minFitSpanBeats) {
            var sxx = 0.0, sxy = 0.0
            for i in from..<to {
                let dn = Double(ns[i]) - nMean
                sxx += dn * dn
                sxy += dn * (ts[i] - tMean)
            }
            let s = sxy / sxx
            if s > period * (1 - AutoMixBeats.searchFraction) && s < period * (1 + AutoMixBeats.searchFraction) { b = s }
        }
        return Line(a: tMean - b * nMean, b: b)
    }

    /// Final positions of the beats and, for each, found on the line (0/1), squared residual; bass rises per phase.
    private struct Settled {
        var t: [Double]
        var inlier: [UInt8]
        var sqResidual: [Double]
        var bass: [Double]
    }

    private static func settle(_ track: Track, _ period: Double, _ bands: AutoMixBeats.BandEnergies, _ e0: Int) -> Settled {
        let pred = track.pred, slope = track.slope, found = track.found, nMin = track.nMin
        let count = pred.count
        let half = gridLocalFitBeats / 2
        var t = [Double](repeating: 0, count: count)
        var inlier = [UInt8](repeating: 0, count: count)
        var sqResidual = [Double](repeating: 0, count: count)
        var bass = [0.0, 0, 0, 0]
        var ns: [Int] = []
        var ts: [Double] = []
        ns.reserveCapacity(2 * half + 1)
        ts.reserveCapacity(2 * half + 1)
        for j in 0..<count {
            let lo = max(0, j - half)
            let hi = min(count - 1, j + half)
            ns.removeAll(keepingCapacity: true)
            ts.removeAll(keepingCapacity: true)
            for m in lo...hi where found[m] == found[m] {
                ns.append(m)
                ts.append(found[m])
            }
            var pos = pred[j]
            if !ns.isEmpty {
                let first = fitRange(ns, ts, 0, ns.count, slope[j], period)
                var kept = 0
                for i in ns.indices where abs(ts[i] - (first.a + first.b * Double(ns[i]))) <= outlierFrames {
                    ns[kept] = ns[i]
                    ts[kept] = ts[i]
                    kept += 1
                }
                let line = kept > 0 ? fitRange(ns, ts, 0, kept, slope[j], period) : first
                pos = line.a + line.b * Double(j)
            }
            if j > 0 && !(pos - t[j - 1] >= 0.5 * slope[j]) { pos = t[j - 1] + slope[j] }
            t[j] = pos
        }
        for j in 0..<count {
            let r = found[j] - t[j]
            if abs(r) <= outlierFrames {
                inlier[j] = 1
                sqResidual[j] = r * r
            }
            bass[AutoMixBeats.mod(j + nMin, AutoMixBeats.beatsPerBar)] += AutoMixBeats.bassRiseNear(bands, t[j] + Double(e0))
        }
        return Settled(t: t, inlier: inlier, sqResidual: sqResidual, bass: bass)
    }

    /// Downbeat: the phase (n mod 4) with the largest sum of bass rises; with several candidates, the one with a bar
    /// within edgeMatchBarFraction of a bar from the downbeatSec of a reliable edge grid (intro first, then outro).
    private static func downbeatPhase(_ beats: Settled, _ nMin: Int, _ period: Double, _ e0: Int,
                                      _ edges: RhythmAnalysis) -> Int {
        let bass = beats.bass, t = beats.t
        var best = 0
        for p in 1..<AutoMixBeats.beatsPerBar where bass[p] > bass[best] { best = p }
        let candidate = AutoMixBeats.downbeatCandidates(bass)
        if candidate.filter({ $0 }).count < 2 { return best }
        let reach = edgeMatchBarFraction * Double(AutoMixBeats.beatsPerBar) * period
        for edge in [edges.intro, edges.outro] {
            guard let edge, edge.confidence >= AutoMixBeats.reliableConfidence else { continue }
            let target = edge.downbeatSec * Double(AutoMixBeats.framesPerSec) - AutoMixBeats.frameTimeOffset - Double(e0)
            var nearest = -1
            for j in t.indices where nearest < 0 || abs(t[j] - target) < abs(t[nearest] - target) { nearest = j }
            if nearest < 0 || !(abs(t[nearest] - target) < reach) { continue }
            let phase = AutoMixBeats.mod(nearest + nMin, AutoMixBeats.beatsPerBar)
            if candidate[phase] { return phase }
        }
        return best
    }
}
