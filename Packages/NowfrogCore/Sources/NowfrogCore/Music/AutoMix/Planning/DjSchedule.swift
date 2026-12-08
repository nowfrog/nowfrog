import Foundation

/// Validated DJ plan (normalizeDj): the plan's fields, in the outgoing track's time (SF `DjSpan`).
public struct DjSpan: Equatable, Sendable {
    /// Position of the outgoing track where the overlap starts (also for a late plan).
    public var outStartSec: Double
    /// Overlap length (s); ends by the end of the outgoing buffer.
    public var durationSec: Double
    /// Position of the incoming track heard at `outStartSec`.
    public var inOffsetSec: Double
    /// Speed of the incoming track during the overlap, within 1 ± djMaxRateDelta.
    public var rate: Double
    public var beatRatio: Double
    public var bars: Int
    /// Ramp from `rate` to 1 after the overlap (s); 0 if `rate` is 1, otherwise it contains the handoff.
    public var returnSec: Double
    /// Start of the bass swap (s from `outStartSec`, inside the overlap) and its length (s, > 0).
    public var bassSwapAtSec: Double
    public var bassSwapSec: Double
    public var outGain: Double
    public var inGain: Double
    public var outPeak: Double
    public var inPeak: Double

    public init(outStartSec: Double, durationSec: Double, inOffsetSec: Double, rate: Double, beatRatio: Double, bars: Int,
                returnSec: Double, bassSwapAtSec: Double, bassSwapSec: Double, outGain: Double, inGain: Double,
                outPeak: Double, inPeak: Double) {
        self.outStartSec = outStartSec; self.durationSec = durationSec; self.inOffsetSec = inOffsetSec; self.rate = rate
        self.beatRatio = beatRatio; self.bars = bars; self.returnSec = returnSec; self.bassSwapAtSec = bassSwapAtSec
        self.bassSwapSec = bassSwapSec; self.outGain = outGain; self.inGain = inGain; self.outPeak = outPeak
        self.inPeak = inPeak
    }
}

/// Clock times of the DJ transition (SF `DjTimes`, which extends TransitionTimes: the first six fields).
public struct DjTimes: Equatable, Sendable {
    public var startAt: Double
    public var midAt: Double
    public var doneAt: Double
    public var inStartAt: Double
    public var inOffsetSec: Double
    public var rampFrom: Double
    /// Heard position of the incoming track: starts at `inOffsetSec` at `inStartAt`.
    public var inModel: StretchModel
    /// Offset to pass to the incoming source's start (with the stretch, advanced by the stretcher's lag).
    public var inSourceOffsetSec: Double
    /// true if the incoming track plays stretched (rate ≠ 1).
    public var stretched: Bool
    /// Start of the handoff to the plain source; nil without stretch.
    public var handoffAt: Double?
    /// Point the plain source starts from (model position at `handoffAt`); 0 without handoff.
    public var handoffOffsetSec: Double
    /// Bass swap: start and end of the ramp.
    public var bassSwapAt: Double
    public var bassSwapEnd: Double
    /// The incoming track plays alone, at speed 1, on a plain source: end of the handoff, or `doneAt`.
    public var settledAt: Double

    /// The TransitionTimes part.
    public var transitionTimes: TransitionTimes {
        TransitionTimes(startAt: startAt, midAt: midAt, doneAt: doneAt, inStartAt: inStartAt, inOffsetSec: inOffsetSec,
                        rampFrom: rampFrom)
    }
}

/// A point of a sweep: filter frequency (Hz) at clock time `at` (SF `SweepPoint`).
public struct SweepPoint: Equatable, Sendable {
    public var at: Double
    public var hz: Double
    public init(at: Double, hz: Double) { self.at = at; self.hz = hz }
}

/// Scheduling of the DJ transition on the audio clock (Full AutoMix, SF `djSchedule.ts`): times, speed model, gain
/// curves, bass swap and filter sweeps. The outgoing track stays at speed 1 (its seconds are clock seconds); the
/// incoming one plays at `rate` during the overlap, then ramps back to 1 over `returnSec`, with a handoff to a plain
/// source just before the end of the ramp.
public enum AutoMixDjSchedule {
    /// Crossfade (s) between the stretched source and the plain one (handoff).
    public static let handoffSec: Double = 0.02
    /// The handoff ends this long before the end of the ramp: the stretched source never reaches 1.
    public static let handoffMarginSec: Double = 0.01
    /// Frequency (Hz) of the lowshelf filter that cuts the bass.
    public static let bassShelfHz: Double = 180
    /// Gain (dB) of the filter with the bass cut; 0 dB = transparent.
    public static let bassCutDb: Double = -30
    /// Outgoing high-pass at rest (Hz): 0 = transparent.
    public static let sweepHpIdleHz: Double = 0
    /// Outgoing high-pass sweep (Hz): from an inaudible cut to ~2.2 kHz.
    public static let sweepOutFromHz: Double = 20
    public static let sweepOutToHz: Double = 2200
    /// The outgoing sweep starts at this fraction of the overlap and ends at the end.
    public static let sweepOutStartFraction: Double = 0.5
    /// The incoming low-pass starts here (Hz) and opens up to Nyquist.
    public static let sweepInFromHz: Double = 200
    /// The incoming low-pass is fully open at this fraction of the overlap.
    public static let sweepInEndFraction: Double = 0.5
    /// Q (dB, as in the Web Audio API for high-pass and low-pass) of the two sweep filters.
    public static let sweepQDb: Double = 3

    private static let eps = 1e-9

    /// djTimes was called with the anchor past the end of the overlap (SF RangeError).
    public struct AnchorPastOverlapError: Error, Equatable {
        public var offsetSec: Double
        public var overlapEndSec: Double
    }

    private static func nonNegative(_ n: Double) -> Bool { n.isFinite && n >= 0 }

    /// Validates a DJ plan against the current position of the outgoing track; nil = no DJ transition (invalid or out
    /// of domain values, transition past either buffer, late plan with less than minLateTransitionSec of overlap
    /// left). A rate that is exactly 1 in float32 becomes 1 (no stretch, no return), as does one whose speed at the end
    /// of the handoff is 1 in float32. Unlike the crossfade `outStartSec` does not move: a late plan is aligned like a
    /// resume (djTimes with the anchor inside the overlap).
    public static func normalizeDj(_ plan: DjTransitionPlan, _ positionSec: Double, _ outDurationSec: Double,
                                   _ inDurationSec: Double) -> DjSpan? {
        if !(outDurationSec.isFinite && outDurationSec > 0) || !(inDurationSec.isFinite && inDurationSec > 0) { return nil }
        if !positionSec.isFinite { return nil }
        let outStartSec = plan.outStartSec, durationSec = plan.durationSec, inOffsetSec = plan.inOffsetSec
        let beatRatio = plan.beatRatio, bars = plan.bars, bassSwapAtSec = plan.bassSwapAtSec, bassSwapSec = plan.bassSwapSec
        let numbers = [outStartSec, durationSec, inOffsetSec, plan.rate, plan.returnSec, bassSwapAtSec, bassSwapSec]
        if !numbers.allSatisfy(\.isFinite) { return nil }
        if ![plan.outGain, plan.inGain, plan.outPeak, plan.inPeak].allSatisfy(nonNegative) { return nil }
        if beatRatio != 0.5 && beatRatio != 1 && beatRatio != 2 { return nil }
        if outStartSec < 0 || !(durationSec > 0) || inOffsetSec < 0 || !(bars > 0) { return nil }
        if !(abs(plan.rate - 1) <= AutoMixDjPlan.djMaxRateDelta + eps) { return nil }
        // speed 1: nothing to bring back. Also a rate that is 1 in float32 (the native playbackRate is a float), or
        // whose speed at the end of the handoff is 1 in float32
        let r32 = JSMath.fround(plan.rate)
        let handoffEndRate = JSMath.fround(1 + ((r32 - 1) * handoffMarginSec) / plan.returnSec)
        let rate = r32 == 1 || handoffEndRate == 1 ? 1 : plan.rate
        let returnSec = rate == 1 ? 0 : plan.returnSec
        if rate != 1 && !(returnSec > handoffSec + handoffMarginSec) { return nil }
        // the stretch (overlap + return) stays within the plan's limit
        if rate != 1 && durationSec + returnSec > AutoMixDjPlan.djMaxStretchSec + eps { return nil }
        // the bass swap ends inside the overlap
        if bassSwapAtSec < 0 || !(bassSwapSec > 0) || bassSwapAtSec + bassSwapSec > durationSec + eps { return nil }

        let endSec = outStartSec + durationSec
        if endSec > outDurationSec + eps { return nil }
        // the incoming track is back at speed 1 at least djMinTailSec before the end of its buffer (as in the plan)
        let settleSec = AutoMixDjPlan.djSettlePositionSec(inOffsetSec: inOffsetSec, rate: rate, durationSec: durationSec,
                                                          returnSec: returnSec)
        if settleSec > inDurationSec - AutoMixDjPlan.djMinTailSec + eps { return nil }
        if positionSec > outStartSec && endSec - positionSec < AutoMixSchedule.minLateTransitionSec { return nil }

        return DjSpan(outStartSec: outStartSec, durationSec: durationSec, inOffsetSec: inOffsetSec, rate: rate,
                      beatRatio: beatRatio, bars: bars, returnSec: returnSec, bassSwapAtSec: bassSwapAtSec,
                      bassSwapSec: bassSwapSec, outGain: plan.outGain, inGain: plan.inGain, outPeak: plan.outPeak,
                      inPeak: plan.inPeak)
    }

    /// Clock times of the DJ transition given the start point of the outgoing source (as transitionTimes for start,
    /// middle and end). With the anchor inside the overlap the incoming track starts with the anchor from the point it
    /// would have reached; the curves resume from the same fraction. Speed model: [inStartAt, rate] → [doneAt, rate] →
    /// [doneAt + returnSec, 1]. Precondition: the anchor is not past the end of the overlap (throws otherwise).
    public static func djTimes(_ span: DjSpan, _ anchor: SourceAnchor,
                               lagSec: Double = AutoMixTempo.stretchLagSec) throws -> DjTimes {
        let overlapEnd = span.outStartSec + span.durationSec
        if !(anchor.offsetSec <= overlapEnd + eps) {
            throw AnchorPastOverlapError(offsetSec: anchor.offsetSec, overlapEndSec: overlapEnd)
        }
        let base = AutoMixSchedule.transitionTimes(
            TransitionSpan(kind: .crossfade, outStartSec: span.outStartSec, durationSec: span.durationSec,
                           inOffsetSec: span.inOffsetSec, outGain: span.outGain, inGain: span.inGain),
            anchor)
        let rate = span.rate
        // seconds of the overlap already played at the anchor (as in transitionTimes)
        let elapsed = anchor.offsetSec <= span.outStartSec ? 0 : min(anchor.offsetSec - span.outStartSec, span.durationSec)
        let inOffsetSec = span.inOffsetSec + rate * elapsed
        let inModel = StretchModel(startAt: base.inStartAt, offsetSec: inOffsetSec, points: [
            RatePoint(at: base.inStartAt, rate: rate),
            RatePoint(at: base.doneAt, rate: rate),
            RatePoint(at: base.doneAt + span.returnSec, rate: 1),
        ])
        let stretched = rate != 1
        let handoffAt: Double? = stretched ? base.doneAt + span.returnSec - handoffSec - handoffMarginSec : nil
        let bassSwapAt = base.startAt + span.bassSwapAtSec
        return DjTimes(
            startAt: base.startAt, midAt: base.midAt, doneAt: base.doneAt, inStartAt: base.inStartAt,
            inOffsetSec: inOffsetSec, rampFrom: base.rampFrom, inModel: inModel,
            inSourceOffsetSec: AutoMixTempo.stretchSourceOffset(inModel, lagSec), stretched: stretched,
            handoffAt: handoffAt, handoffOffsetSec: handoffAt.map { AutoMixTempo.heardPositionAt(inModel, $0) } ?? 0,
            bassSwapAt: bassSwapAt, bassSwapEnd: bassSwapAt + span.bassSwapSec,
            settledAt: handoffAt.map { $0 + handoffSec } ?? base.doneAt)
    }

    /// Gain curves from `from` (0...1) to the end: equal power for a pointwise headroom h = min(1, 1 / (outGain·outPeak·cos
    /// + inGain·inPeak·sin)), so the sum of the peaks never passes 1. The ends are exactly `outGain` (start of the exit)
    /// and `inGain` (end of the entry).
    public static func djGainCurves(_ span: DjSpan, _ from: Double) -> (out: [Float], in: [Float]) {
        let n = AutoMixSchedule.curvePoints
        let start = min(1, max(0, from))
        var out = [Float](repeating: 0, count: n)
        var inc = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = start + ((1 - start) * Double(i)) / Double(n - 1)
            let angle = (t * Double.pi) / 2
            let c = cos(angle)
            let s = sin(angle)
            let h = min(1, 1 / (span.outGain * span.outPeak * c + span.inGain * span.inPeak * s))
            out[i] = Float(span.outGain * c * h)
            inc[i] = Float(span.inGain * s * h)
        }
        if start == 0 { out[0] = Float(span.outGain) }
        inc[n - 1] = Float(span.inGain)
        return (out, inc)
    }

    /// A point of the bass filter gain (dB) at clock time `at`.
    public struct BassPoint: Equatable, Sendable {
        public var at: Double
        public var db: Double
        public init(at: Double, db: Double) { self.at = at; self.db = db }
    }

    /// Role of a source in the DJ transition.
    public enum Role: Sendable { case out, `in` }

    /// Gain (dB) of the bass filter from `inStartAt` (start or resume): the incoming track stays at bassCutDb until
    /// `bassSwapAt`, then a ramp brings it to 0 by `bassSwapEnd`; the outgoing one does the opposite. Points in time
    /// order, linear ramps between them; a resume during or after the swap starts from that instant's value.
    public static func djBassPoints(_ times: DjTimes, _ role: Role) -> [BassPoint] {
        let before = role == .in ? bassCutDb : 0
        let after = role == .in ? 0 : bassCutDb
        let s = times.inStartAt, a = times.bassSwapAt, b = times.bassSwapEnd
        if s >= b { return [BassPoint(at: s, db: after)] }
        if s >= a { return [BassPoint(at: s, db: before + ((after - before) * (s - a)) / (b - a)), BassPoint(at: b, db: after)] }
        return [BassPoint(at: s, db: before), BassPoint(at: a, db: before), BassPoint(at: b, db: after)]
    }

    /// Frequency (Hz) of the sweep filters from `inStartAt` (start or resume):
    /// - out (outgoing high-pass): sweepHpIdleHz until startAt + sweepOutStartFraction · length, then from sweepOutFromHz
    ///   to sweepOutToHz on a log scale until `doneAt`;
    /// - in (incoming low-pass): sweepInFromHz from `inStartAt`, then on a log scale up to `openHz` (Nyquist) at startAt +
    ///   sweepInEndFraction · length.
    /// Points in time order (curvePoints in the sweep), linear ramps between them. A resume during the sweep starts from
    /// that instant's value and goes on with the later points; after the sweep a single point.
    public static func djSweepPoints(_ times: DjTimes, _ role: Role, _ openHz: Double) -> [SweepPoint] {
        let span = times.doneAt - times.startAt
        let from = role == .out ? sweepOutFromHz : sweepInFromHz
        let to = role == .out ? sweepOutToHz : openHz
        let before = role == .out ? sweepHpIdleHz : sweepInFromHz
        let a = role == .out ? times.startAt + sweepOutStartFraction * span : times.startAt
        let b = role == .out ? times.doneAt : times.startAt + sweepInEndFraction * span
        let s = times.inStartAt
        // frequency of the sweep at fraction f (0...1): log scale between `from` and `to`
        let hzAt: (Double) -> Double = { from * pow(to / from, min(1, max(0, $0))) }
        if !(b > a) || s >= b { return [SweepPoint(at: s, hz: to)] }
        let n = AutoMixSchedule.curvePoints
        let step = (b - a) / Double(n - 1)
        var sweep: [SweepPoint] = []
        sweep.reserveCapacity(n)
        for i in 0..<n {
            sweep.append(SweepPoint(at: a + Double(i) * step, hz: i == 0 ? before : hzAt(Double(i) / Double(n - 1))))
        }
        sweep[n - 1] = SweepPoint(at: b, hz: to)
        if s < a { return [SweepPoint(at: s, hz: before)] + sweep }
        // resume with the sweep under way: from the current value, then the later points
        return [SweepPoint(at: s, hz: hzAt((s - a) / (b - a)))] + sweep.filter { $0.at > s + eps }
    }
}
