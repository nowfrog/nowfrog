import Foundation

extension AutoMixPlanShared {
    /// Loudness-levelling gains of the two tracks (SF `{ outGain, inGain }`).
    public struct Gains: Equatable, Sendable {
        public var outGain: Double
        public var inGain: Double
        public init(outGain: Double, inGain: Double) { self.outGain = outGain; self.inGain = inGain }
    }
}

/// Plan of the beat-matched DJ transition (Full AutoMix, SF `djPlan.ts`): exit on a phrase start of the current track,
/// entry on a downbeat of the next, length a number of bars of the outgoing track; the incoming track plays at `rate`
/// (within ±8%, pitch kept) so the beats stay on top of each other, then goes back to 1. planDjTransition returns nil
/// (and the planner does an AutoMix crossfade) without rhythm, with unsure grids, far tempos or no length that fits.
public enum AutoMixDjPlan {
    /// Largest speed deviation of the incoming track (±8%).
    public static let djMaxRateDelta: Double = 0.08
    /// Minimum reliability of both grids for the beat-matched mix.
    public static let djMinConfidence: Double = 0.5
    /// Possible lengths, in bars of the outgoing track.
    public static let djBars: [Int] = [4, 8, 16, 32]
    /// Length limits (s): the target goes from the first (all hard) to the second (all soft).
    public static let djMinSec: Double = 12
    public static let djMaxSec: Double = 45
    /// Minimum length of the return ramp to speed 1, in bars of the incoming track.
    public static let djReturnBars = 8
    /// Steepest return ramp (speed change per second).
    public static let djMaxRateSlope: Double = 0.005
    /// The incoming track is back at speed 1 at least this long before its effective end.
    public static let djMinTailSec: Double = 20
    /// Longest stretch (overlap + return, s).
    public static let djMaxStretchSec: Double = 60
    /// Accumulated drift (s) under which the speed stays 1: beats move by at most 5 ms.
    public static let rateSnapDriftSec: Double = 0.005

    /// Tolerance of comparisons between computed values: a limit reached exactly holds.
    private static let eps = 1e-9
    /// Ratios tried: outgoing beats per incoming beat (rate = outBpm / (inBpm · beatRatio)).
    private static let beatRatios: [Double] = [1, 2, 0.5]

    /// Speed of the incoming track so its beats fall on the outgoing ones: among the ratios 1, 2 and 0.5 the one with
    /// the smallest |rate - 1| wins; nil if beyond djMaxRateDelta or if a BPM is invalid.
    public static func tempoMatch(_ outBpm: Double, _ inBpm: Double) -> (rate: Double, beatRatio: Double)? {
        guard outBpm.isFinite, outBpm > 0, inBpm.isFinite, inBpm > 0 else { return nil }
        var best: (rate: Double, beatRatio: Double)?
        for beatRatio in beatRatios {
            let rate = outBpm / (inBpm * beatRatio)
            if best == nil || abs(rate - 1) < abs(best!.rate - 1) { best = (rate, beatRatio) }
        }
        guard let best, abs(best.rate - 1) <= djMaxRateDelta + eps else { return nil }
        return best
    }

    /// Position (s) of the incoming track where the speed is back to 1: entry + rate · overlap + return (linear ramp
    /// from rate to 1: mean speed (rate + 1) / 2).
    public static func djSettlePositionSec(inOffsetSec: Double, rate: Double, durationSec: Double, returnSec: Double) -> Double {
        inOffsetSec + rate * durationSec + (returnSec * (rate + 1)) / 2
    }

    /// djSettlePositionSec of a plan.
    public static func djSettlePositionSec(_ plan: DjTransitionPlan) -> Double {
        djSettlePositionSec(inOffsetSec: plan.inOffsetSec, rate: plan.rate, durationSec: plan.durationSec, returnSec: plan.returnSec)
    }

    static func reliable(_ g: BeatGrid?) -> BeatGrid? {
        guard let g, g.confidence >= djMinConfidence else { return nil }
        return g
    }

    private static func barSec(_ bpm: Double) -> Double { (Double(AutoMixBeats.beatsPerBar) * 60) / bpm }

    /// Bars to try: the closest to the target (on a tie the smaller), then the smaller ones in descending order.
    private static func barsToTry(_ outBar: Double, _ maxSec: Double, _ targetSec: Double) -> [Int] {
        let fitting = djBars.filter { Double($0) * outBar >= djMinSec - eps && Double($0) * outBar <= maxSec + eps }
        var best: Int?
        for b in fitting {
            if best == nil || abs(Double(b) * outBar - targetSec) < abs(Double(best!) * outBar - targetSec) - eps { best = b }
        }
        guard let chosen = best else { return [] }
        return [chosen] + fitting.filter { $0 < chosen }.sorted(by: >)
    }

    /// Entry point: the first phrase >= startSec, otherwise the first downbeat of the grid >= startSec.
    private static func entryPoint(_ startSec: Double, _ grid: BeatGrid, _ phrases: [Double]) -> Double {
        if let phrase = phrases.first(where: { $0 >= startSec }) { return phrase }
        let bar = barSec(grid.bpm)
        let k = ((startSec - grid.downbeatSec) / bar - eps).rounded(.up)
        return grid.downbeatSec + k * bar
    }

    /// Exit: the last phrase p with p >= notBefore, p >= fromSec and p + length <= endSec; nil if none.
    private static func exitPoint(_ phrases: [Double], _ notBefore: Double, _ fromSec: Double, _ endSec: Double,
                                  _ durationSec: Double) -> Double? {
        for p in phrases.reversed() where p >= notBefore && p >= fromSec && p + durationSec <= endSec + eps { return p }
        return nil
    }

    /// Input of djPlanAt (SF `DjPlanAtInput`).
    public struct DjPlanAtInput: Sendable {
        /// Start of the transition in the outgoing track (s) and length in its bars.
        public var outStartSec: Double
        public var bars: Int
        /// BPM of the two tracks in the overlap.
        public var outBpm: Double
        public var inBpm: Double
        /// Position (s) of the incoming track heard at outStartSec.
        public var inOffsetSec: Double
        /// Effective end of the outgoing track, already within the buffer: the overlap does not pass it.
        public var outEndSec: Double
        /// Effective end of the incoming track, within the buffer (tail djMinTailSec).
        public var inEndSec: Double
        public var gains: AutoMixPlanShared.Gains
        public var outPeak: Double
        public var inPeak: Double

        public init(outStartSec: Double, bars: Int, outBpm: Double, inBpm: Double, inOffsetSec: Double, outEndSec: Double,
                    inEndSec: Double, gains: AutoMixPlanShared.Gains, outPeak: Double, inPeak: Double) {
            self.outStartSec = outStartSec; self.bars = bars; self.outBpm = outBpm; self.inBpm = inBpm
            self.inOffsetSec = inOffsetSec; self.outEndSec = outEndSec; self.inEndSec = inEndSec; self.gains = gains
            self.outPeak = outPeak; self.inPeak = inPeak
        }
    }

    /// DJ plan at given points: tempoMatch, length in bars, snap to 1, ramp, stretch limit, tail, bass. nil if the
    /// tempos are too far, the overlap passes outEndSec, the stretch passes djMaxStretchSec or the incoming track is not
    /// back at speed 1 at least djMinTailSec before inEndSec. Exit, entry and bars are the caller's.
    public static func djPlanAt(_ p: DjPlanAtInput) -> DjTransitionPlan? {
        guard let match = tempoMatch(p.outBpm, p.inBpm) else { return nil }
        let outStartSec = p.outStartSec
        let bars = p.bars
        let inOffsetSec = p.inOffsetSec
        if !(outStartSec >= 0) || !(inOffsetSec >= 0) || !(bars > 0) { return nil }
        let outBar = barSec(p.outBpm)
        let durationSec = Double(bars) * outBar
        if outStartSec + durationSec > p.outEndSec + eps { return nil }

        var rate = match.rate
        var returnSec = 0.0
        if abs(rate - 1) * durationSec <= rateSnapDriftSec {
            rate = 1
        } else {
            returnSec = max(Double(djReturnBars) * barSec(p.inBpm), abs(rate - 1) / djMaxRateSlope)
            if durationSec + returnSec > djMaxStretchSec + eps { return nil }
        }
        if djSettlePositionSec(inOffsetSec: inOffsetSec, rate: rate, durationSec: durationSec, returnSec: returnSec)
            > p.inEndSec - djMinTailSec + eps {
            return nil
        }

        return DjTransitionPlan(
            outStartSec: outStartSec, durationSec: durationSec, inOffsetSec: inOffsetSec, rate: rate,
            beatRatio: match.beatRatio, bars: bars, returnSec: returnSec,
            bassSwapAtSec: JSMath.round(durationSec / 2 / outBar) * outBar, bassSwapSec: 60 / p.outBpm,
            outGain: p.gains.outGain, inGain: p.gains.inGain, outPeak: p.outPeak, inPeak: p.inPeak)
    }

    /// DJ plan between the current track and the next, or nil (AutoMix does it). `gains` are the loudness-levelling
    /// gains, computed by the caller as for the crossfade.
    public static func planDjTransition(_ input: PlanInput, _ gains: AutoMixPlanShared.Gains) -> DjTransitionPlan? {
        guard let next = input.next else { return nil }
        let current = input.current
        guard let out = current.analysis, let inc = next.analysis, let outRhythm = out.rhythm, let incRhythm = inc.rhythm
        else { return nil }
        guard let outGrid = reliable(outRhythm.outro), let inGrid = reliable(incRhythm.intro) else { return nil }
        if tempoMatch(outGrid.bpm, inGrid.bpm) == nil { return nil }
        guard let outLen = AutoMixPlanShared.trackLengthSec(current), let inLen = AutoMixPlanShared.trackLengthSec(next)
        else { return nil }

        let outBar = barSec(outGrid.bpm)
        let maxSec = min(djMaxSec, AutoMixPlanShared.maxDurationFraction * min(outLen, inLen))
        let targetSec = djMinSec + (djMaxSec - djMinSec) * AutoMixPlanShared.automixSoftness(out, inc)
        // the effective end, never past the buffer
        let outEnd = min(out.endSec, outLen)
        let notBefore: Double = input.notBeforeSec.flatMap { $0.isFinite ? $0 : nil } ?? -.infinity
        let inOffsetSec = entryPoint(inc.startSec, inGrid, incRhythm.introPhrases)
        let inEnd = min(inc.endSec, inLen)

        for bars in barsToTry(outBar, maxSec, targetSec) {
            let durationSec = Double(bars) * outBar
            guard let outStartSec = exitPoint(outRhythm.outroPhrases, notBefore, outGrid.fromSec, outEnd, durationSec)
            else { continue }
            guard let plan = djPlanAt(DjPlanAtInput(
                outStartSec: outStartSec, bars: bars, outBpm: outGrid.bpm, inBpm: inGrid.bpm, inOffsetSec: inOffsetSec,
                outEndSec: outEnd, inEndSec: inEnd, gains: gains, outPeak: out.peak, inPeak: inc.peak))
            else { continue }
            // the part of the incoming track played in the overlap stays inside the intro grid
            if plan.inOffsetSec + plan.rate * plan.durationSec > inGrid.toSec + eps { continue }
            return plan
        }
        return nil
    }

    /// Why the beat-matched mix is not done (for the Queue, when planDjTransition gives nil), in the order of the checks.
    public static func djRejectReason(_ input: PlanInput) -> DjReject {
        let current = input.current
        guard let next = input.next, let outRhythm = current.analysis?.rhythm, let incRhythm = next.analysis?.rhythm
        else { return .analysis }
        guard let outGrid = reliable(outRhythm.outro), let inGrid = reliable(incRhythm.intro) else { return .beat }
        if tempoMatch(outGrid.bpm, inGrid.bpm) == nil { return .tempo(outBpm: outGrid.bpm, inBpm: inGrid.bpm) }
        if AutoMixPlanShared.trackLengthSec(current) == nil || AutoMixPlanShared.trackLengthSec(next) == nil { return .analysis }
        return .fit
    }
}
