import Foundation

/// Normalized transition, in the outgoing track's time (SF `TransitionSpan`).
public struct TransitionSpan: Equatable, Sendable {
    public enum Kind: String, Sendable { case gapless, crossfade }
    public var kind: Kind
    /// Position of the outgoing track where the transition starts (gapless: the end of the buffer).
    public var outStartSec: Double
    /// Length (s); 0 gapless. The transition always ends by the end of the outgoing buffer.
    public var durationSec: Double
    /// Point (s) of the new track it starts from.
    public var inOffsetSec: Double
    public var outGain: Double
    public var inGain: Double
    /// Full AutoMix crossfade only: echo out (validated with validEcho).
    public var echo: EchoOut?
    /// Full AutoMix crossfade only: DJ trick, only if the transition starts as planned.
    public var trick: DjTrick?

    public init(kind: Kind, outStartSec: Double, durationSec: Double, inOffsetSec: Double, outGain: Double, inGain: Double,
                echo: EchoOut? = nil, trick: DjTrick? = nil) {
        self.kind = kind; self.outStartSec = outStartSec; self.durationSec = durationSec; self.inOffsetSec = inOffsetSec
        self.outGain = outGain; self.inGain = inGain; self.echo = echo; self.trick = trick
    }
}

/// The outgoing source plays position `offsetSec` at clock time `ctxTime` (SF `SourceAnchor`).
public struct SourceAnchor: Equatable, Sendable {
    public var ctxTime: Double
    public var offsetSec: Double
    public init(ctxTime: Double, offsetSec: Double) { self.ctxTime = ctxTime; self.offsetSec = offsetSec }
}

/// Clock times of a transition (SF `TransitionTimes`).
public struct TransitionTimes: Equatable, Sendable {
    /// Start, middle and end of the transition (gapless: all at the end of the outgoing buffer).
    public var startAt: Double
    public var midAt: Double
    public var doneAt: Double
    /// Start of the new track's source and the point it starts from.
    public var inStartAt: Double
    public var inOffsetSec: Double
    /// Progress of the curves (0...1) when the new source starts: 0 if the transition has not started yet, the part
    /// already played when resuming mid-transition. The ramps go from inStartAt to doneAt.
    public var rampFrom: Double

    public init(startAt: Double, midAt: Double, doneAt: Double, inStartAt: Double, inOffsetSec: Double, rampFrom: Double) {
        self.startAt = startAt; self.midAt = midAt; self.doneAt = doneAt; self.inStartAt = inStartAt
        self.inOffsetSec = inOffsetSec; self.rampFrom = rampFrom
    }
}

/// Phase of a transition (SF `TransitionPhase`).
public enum TransitionPhase: String, Sendable { case pending, start, mid, done }

/// Scheduling of a transition on the audio clock (SF `schedule.ts`). Pure logic: the engine applies the times and
/// curves computed here. A transition is described in the outgoing track's time (seconds of its buffer), so it does not
/// depend on when it was scheduled.
public enum AutoMixSchedule {
    /// Late plan: if less than this is left of the transition, it is dropped (normal end of the track).
    public static let minLateTransitionSec: Double = 0.5
    /// Points of the equal-power curves (linear ramps between points).
    public static let curvePoints = 64
    /// Lead (s) with which the engine starts a source on the clock (start(now + lead)).
    public static let startLeadSec: Double = 0.05

    private static func validGain(_ g: Double) -> Bool { g.isFinite && g >= 0 }

    /// Normalizes a plan against the current position of the outgoing track. nil = no transition (invalid values,
    /// gapless with the track already over, late plan with less than minLateTransitionSec left, `.none` and `.dj`
    /// plans: the DJ is normalized with AutoMixDjSchedule.normalizeDj). The echo passes only if valid; the trick only if
    /// valid and with the transition as planned (not late, not cut).
    public static func normalizeTransition(_ plan: TransitionPlan, _ positionSec: Double, _ outDurationSec: Double,
                                           _ inDurationSec: Double) -> TransitionSpan? {
        switch plan {
        case .none, .dj: return nil
        default: break
        }
        if !(outDurationSec.isFinite && outDurationSec > 0) || !(inDurationSec.isFinite && inDurationSec > 0) { return nil }
        if !positionSec.isFinite || !validGain(plan.outGain) || !validGain(plan.inGain) { return nil }
        let pos = max(0, positionSec)

        guard case let .crossfade(p) = plan else {
            // gapless
            if pos >= outDurationSec { return nil }
            return TransitionSpan(kind: .gapless, outStartSec: outDurationSec, durationSec: 0, inOffsetSec: 0,
                                  outGain: plan.outGain, inGain: plan.inGain)
        }

        if !p.outStartSec.isFinite || !p.durationSec.isFinite || !p.inOffsetSec.isFinite { return nil }
        let inOffsetSec = max(0, p.inOffsetSec)
        if inOffsetSec >= inDurationSec { return nil }
        var outStartSec = min(max(0, p.outStartSec), outDurationSec)
        let endSec = min(outStartSec + p.durationSec, outDurationSec)
        if !(endSec > outStartSec) { return nil }
        let plannedStart = outStartSec
        let plannedDuration = endSec - outStartSec
        if pos > outStartSec {
            if endSec - pos < minLateTransitionSec { return nil }
            outStartSec = pos
        }
        var span = TransitionSpan(kind: .crossfade, outStartSec: outStartSec, durationSec: endSec - outStartSec,
                                  inOffsetSec: inOffsetSec, outGain: p.outGain, inGain: p.inGain)
        if let echo = p.echo, AutoMixEcho.validEcho(echo) { span.echo = echo }
        // the trick holds only as planned: a late plan, or one cut by the end of the buffer, is a plain crossfade
        let intact = outStartSec == plannedStart && abs(plannedDuration - p.durationSec) < 1e-9
        if let trick = p.trick, intact, AutoMixTricks.validTrick(trick, span.durationSec, span.outStartSec) { span.trick = trick }
        return span
    }

    /// Clock times of the transition given the start point of the outgoing source: position τ of the outgoing track
    /// plays at `anchor.ctxTime + (τ - anchor.offsetSec)`. If the anchor is already inside the transition (resume after
    /// a pause), the new track starts with the outgoing one, ahead by the same amount, and the curves resume from the
    /// same fraction.
    public static func transitionTimes(_ span: TransitionSpan, _ anchor: SourceAnchor) -> TransitionTimes {
        let at: (Double) -> Double = { anchor.ctxTime + ($0 - anchor.offsetSec) }
        let startAt = at(span.outStartSec)
        let doneAt = at(span.outStartSec + span.durationSec)
        let midAt = at(span.outStartSec + span.durationSec / 2)
        if anchor.offsetSec <= span.outStartSec {
            return TransitionTimes(startAt: startAt, midAt: midAt, doneAt: doneAt, inStartAt: startAt,
                                   inOffsetSec: span.inOffsetSec, rampFrom: 0)
        }
        let elapsed = min(anchor.offsetSec - span.outStartSec, span.durationSec)
        return TransitionTimes(startAt: startAt, midAt: midAt, doneAt: doneAt, inStartAt: anchor.ctxTime,
                               inOffsetSec: span.inOffsetSec + elapsed,
                               rampFrom: span.durationSec > 0 ? elapsed / span.durationSec : 1)
    }

    /// Direction of an equal-power curve.
    public enum CurveDirection: Sendable { case `in`, out }

    /// Equal-power curve from `from` (0...1) to the end: out = cos(t·π/2), in = sin(t·π/2), times `gain`.
    public static func equalPowerCurve(_ dir: CurveDirection, _ gain: Double, from: Double = 0,
                                       points: Int = curvePoints) -> [Float] {
        let n = max(2, points)
        let start = min(1, max(0, from))
        var curve = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = start + ((1 - start) * Double(i)) / Double(n - 1)
            let angle = (t * Double.pi) / 2
            curve[i] = Float(gain * (dir == .out ? cos(angle) : sin(angle)))
        }
        return curve
    }

    /// Phase of the transition at clock time `nowCtx` (the last one reached).
    public static func phaseAt(startAt: Double, midAt: Double, doneAt: Double, _ nowCtx: Double) -> TransitionPhase {
        if nowCtx >= doneAt { return .done }
        if nowCtx >= midAt { return .mid }
        if nowCtx >= startAt { return .start }
        return .pending
    }

    /// Phase of the transition at clock time `nowCtx` (the last one reached).
    public static func phaseAt(_ times: TransitionTimes, _ nowCtx: Double) -> TransitionPhase {
        phaseAt(startAt: times.startAt, midAt: times.midAt, doneAt: times.doneAt, nowCtx)
    }
}
