import Foundation

/// Plan of the transition between the current track and the next (SF `plan.ts`): gapless, crossfade, DJ or none, with
/// start time, length, entry point and loudness-levelling gains.
///
/// With Safe ('automix') and Full ('dj') AutoMix and v3 analyses of both tracks the plan is the candidate one of
/// AutoMixMixPlan (planSmartTransition). Without v3 analyses the plan of phase 5/7 stays as a provisional plan: AutoMix
/// = the AutoMix crossfade; Full AutoMix = the 'dj' plan (AutoMixDjPlan) when the grids allow it, otherwise the AutoMix
/// crossfade with an echo out or a trick. Fade never has the echo. Used only when a track ends by itself.
///
/// Contract with the caller: `currentGain` is always `outGain` when given; `albumRunGain` is the gain of the first track
/// of the run in an album played in order; `wrapsAround` = the next track starts the queue again (Repeat All); `next`
/// nil if there is none or it is not loaded yet; `notBeforeSec` = the transition does not start before this position;
/// `nextFromUpNext`, `mixMemory`, `seed`: v3 plan only.
public enum AutoMixPlan {
    /// Loudness levelling: reference (LUFS) and largest correction (dB, up or down).
    public static let loudnessTargetLufs: Double = -14
    public static let maxGainDb: Double = 6
    /// Highest peak after the gain (1 = full scale).
    public static let maxPeak: Double = 1
    /// AutoMix without the analysis of one of the tracks: a crossfade of this length (s).
    public static let automixFallbackSec: Double = 4
    /// The new track never enters past this fraction of its length.
    public static let maxInOffsetFraction: Double = 0.5
    /// AutoMix length range (s): from all "hard" to all "soft" (automixSoftness). The transition ends at the effective
    /// end of the current track and starts `length` seconds before; the new track enters from its effective start.
    public static let automixMinSec: Double = 1
    public static let automixMaxSec: Double = 10

    private static func clamp(_ n: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, n)) }

    /// Caps a gain so the track's peak does not pass maxPeak. Without a valid peak (not analysed yet) the peak counts as
    /// full scale: the gain does not pass maxPeak (1), never a blind boost.
    public static func capToPeak(_ gain: Double, _ analysis: TrackAnalysis?) -> Double {
        guard let analysis, analysis.peak.isFinite, analysis.peak > 0 else { return min(gain, maxPeak) }
        return min(gain, maxPeak / analysis.peak)
    }

    /// Linear gain that brings the track to loudnessTargetLufs, within ±maxGainDb and with the peak <= maxPeak.
    public static func gainFor(_ analysis: TrackAnalysis?) -> Double {
        guard let analysis, analysis.loudnessLufs.isFinite, analysis.peak.isFinite else { return 1 }
        let gainDb = clamp(loudnessTargetLufs - analysis.loudnessLufs, -maxGainDb, maxGainDb)
        // the peak cap wins over the ±6 dB: never clip, even if the peak is already above 1
        return capToPeak(pow(10, gainDb / 20), analysis)
    }

    /// AutoMix length (s) before the limits.
    public static func automixDurationSec(_ out: TrackAnalysis, _ inc: TrackAnalysis) -> Double {
        automixMinSec + (automixMaxSec - automixMinSec) * AutoMixPlanShared.automixSoftness(out, inc)
    }

    /// Album played in order: album context, shuffle off, the queue does not start again (`wrapsAround`) and the next
    /// track is from the same album. If the current track has an albumId, the next must have the same; the other known
    /// ids (of the context) must match; without ids the album context is enough.
    public static func isAlbumInOrder(_ context: PlanContext, _ current: PlanTrack, _ next: PlanTrack,
                                      wrapsAround: Bool = false) -> Bool {
        if context.type != "album" || context.shuffle || wrapsAround { return false }
        if current.albumId != nil && next.albumId != current.albumId { return false }
        let ids = [context.albumId, current.albumId, next.albumId].compactMap { $0 }
        return ids.allSatisfy { $0 == ids[0] }
    }

    /// Full AutoMix echo out: adds `echo` (from the outgoing track's analysis) to a crossfade; other plans stay as they
    /// are. The controller also uses it when the engine refuses the dj plan and falls back on the AutoMix crossfade.
    public static func withEchoOut(_ plan: TransitionPlan, _ current: PlanTrack) -> TransitionPlan {
        guard case var .crossfade(p) = plan else { return plan }
        p.echo = AutoMixEcho.echoOutFor(current.analysis)
        return .crossfade(p)
    }

    /// The plan of the transition (see the type's documentation).
    public static func planTransition(_ input: PlanInput) -> TransitionPlan {
        let mode = input.mode, current = input.current, context = input.context
        guard let next = input.next, context.repeatMode != .one else { return .none }

        if isAlbumInOrder(context, current, next, wrapsAround: input.wrapsAround) {
            // gapless always holds, even with Off (which does not level the loudness)
            if mode == .off { return .gapless(GaplessPlan(outGain: input.currentGain ?? 1, inGain: 1)) }
            // gain of the run for both, but never past each track's peak (without analysis at most 1)
            let runGain = input.albumRunGain ?? gainFor(current.analysis)
            return .gapless(GaplessPlan(outGain: input.currentGain ?? capToPeak(runGain, current.analysis),
                                        inGain: capToPeak(runGain, next.analysis)))
        }
        if mode == .off { return .none }

        let outGain = input.currentGain ?? gainFor(current.analysis)
        let inGain = gainFor(next.analysis)
        let gains = AutoMixPlanShared.Gains(outGain: outGain, inGain: inGain)
        // Safe/Full AutoMix with v3 analyses of both: the candidate plan
        if let level = AutoMixSettings.transitionLevel(mode),
           let smart = AutoMixMixPlan.planSmartTransition(input, level, gains) {
            return smart
        }
        // phase-5/7 plan (provisional with v1/v2 analyses)
        if mode == .dj {
            // without reliable grids or with far BPMs it falls back on AutoMix. Provisional Full AutoMix: the exit at
            // most maxExitBeforeEndSec before the end, as in the v3 plan
            if let dj = AutoMixDjPlan.planDjTransition(withExitLimit(input), gains) { return .dj(dj) }
        }
        let crossfade = basicCrossfade(input, mode == .automix || mode == .dj)
        // Full AutoMix without a beat-matched mix: the same AutoMix crossfade, with the outgoing track's echo or a trick
        guard mode == .dj, case let .crossfade(cf) = crossfade else { return crossfade }
        guard let currentLen = AutoMixPlanShared.trackLengthSec(current), let nextLen = AutoMixPlanShared.trackLengthSec(next)
        else { return crossfade }
        let reason = AutoMixDjPlan.djRejectReason(input)
        var plan = djTrickPlan(cf, input, currentLen, nextLen)
        plan.djReason = reason
        return .crossfade(plan)
    }

    /// `input` with notBeforeSec raised to at least the effective end of the outgoing track - maxExitBeforeEndSec;
    /// without analysis or length it stays as it is.
    private static func withExitLimit(_ input: PlanInput) -> PlanInput {
        guard let out = input.current.analysis, out.endSec.isFinite, let len = AutoMixPlanShared.trackLengthSec(input.current)
        else { return input }
        let floor = min(out.endSec, len) - AutoMixMixPoints.maxExitBeforeEndSec
        var copy = input
        if let nb = input.notBeforeSec, nb.isFinite { copy.notBeforeSec = max(nb, floor) } else { copy.notBeforeSec = floor }
        return copy
    }

    /// Full AutoMix without a beat-matched mix: the AutoMix crossfade becomes a DJ exit (AutoMixTricks.chooseTrick):
    /// riser and dive = the same crossfade with the echo, fadeTrickMinSec...fadeTrickMaxSec long, with the filter; cut
    /// tricks end at the effective end (from a bar start if the grid gives it), then the attack of the new track; echo =
    /// the AutoMix crossfade with the echo. Within maxDurationFraction and the outgoing buffer; if the trick does not fit
    /// the echo stays.
    private static func djTrickPlan(_ crossfade: CrossfadePlan, _ input: PlanInput, _ currentLen: Double,
                                    _ nextLen: Double) -> CrossfadePlan {
        let out = input.current.analysis
        let inc = input.next?.analysis
        var echoed = crossfade
        echoed.echo = AutoMixEcho.echoOutFor(input.current.analysis)
        let exitKind = AutoMixTricks.chooseTrick(out, inc, currentLen, nextLen)
        guard case let .trick(kind) = exitKind, let out, let inc else { return echoed }
        let limit = AutoMixPlanShared.maxDurationFraction * min(currentLen, nextLen)
        let outEnd = out.endSec.isFinite ? min(out.endSec, currentLen) : currentLen
        let outMin = out.startSec.isFinite ? min(out.startSec, outEnd) : 0

        if kind == .riser || kind == .dive {
            let durationSec = min(max(crossfade.durationSec, AutoMixTricks.fadeTrickMinSec), AutoMixTricks.fadeTrickMaxSec,
                                  limit, outEnd - outMin)
            if !(durationSec > 0) { return echoed }
            var plan = echoed
            plan.outStartSec = outEnd - durationSec
            plan.durationSec = durationSec
            plan.trick = .fade(kind: kind == .riser ? .riser : .dive)
            return plan
        }

        guard let cutKind = CutTrickKind(rawValue: kind.rawValue) else { return echoed }
        let needsBeat = AutoMixTricks.needsBeat.contains(kind)
        let beat = AutoMixTricks.outBeatSec(out)
        if needsBeat && beat == nil { return echoed }
        let beatSec = needsBeat ? (beat ?? 0) : 0
        let inAtSec = AutoMixTricks.trickLengthSec(cutKind, beatSec)
        let durationSec = inAtSec + AutoMixTricks.slamSec
        if durationSec > limit { return echoed }
        // the trick ends at the effective end; the transition (with the attack) inside the buffer
        guard let outStartSec = AutoMixTricks.trickStartSec(out.rhythm?.outro, outEnd, inAtSec, outMin),
              outStartSec + durationSec <= currentLen else { return echoed }
        let trick = DjTrick.cut(kind: cutKind, inAtSec: inAtSec, beatSec: beatSec)
        if !AutoMixTricks.validTrick(trick, durationSec, outStartSec) { return echoed }
        return CrossfadePlan(outStartSec: outStartSec, durationSec: durationSec,
                             inOffsetSec: min(AutoMixTricks.trickInOffsetSec(inc, inAtSec), maxInOffsetFraction * nextLen),
                             outGain: crossfade.outGain, inGain: crossfade.inGain, trick: trick)
    }

    /// The AutoMix crossfade of phase 5, whatever `input.mode`: no echo, no tricks. The Safe AutoMix fallback when the
    /// transition would not sound right (AutoMixMixPlan, with `mix`).
    public static func planCleanCrossfade(_ input: PlanInput) -> TransitionPlan {
        basicCrossfade(input, true)
    }

    /// Crossfade from the effective end: AutoMix's (`automixMode`) or Fade's (slider length).
    static func basicCrossfade(_ input: PlanInput, _ automixMode: Bool) -> TransitionPlan {
        let current = input.current
        guard let next = input.next else { return .none }
        let outAnalysis = current.analysis
        let inAnalysis = next.analysis
        guard let currentLen = AutoMixPlanShared.trackLengthSec(current), let nextLen = AutoMixPlanShared.trackLengthSec(next)
        else { return .none }

        let automixPair: (TrackAnalysis, TrackAnalysis)? = automixMode ? outAnalysis.flatMap { o in inAnalysis.map { (o, $0) } } : nil
        let wanted: Double
        if let (o, i) = automixPair {
            wanted = automixDurationSec(o, i)
        } else if automixMode {
            wanted = automixFallbackSec
        } else {
            wanted = Double(AutoMixSettings.clampFadeSec(input.fadeSec))
        }

        // effective end (without the silent tail) with the analysis, otherwise the end of the buffer
        let outEnd = outAnalysis.flatMap { $0.endSec.isFinite ? min($0.endSec, currentLen) : nil } ?? currentLen
        let outMin = outAnalysis.flatMap { $0.startSec.isFinite ? min($0.startSec, outEnd) : nil } ?? 0
        let durationSec = min(wanted, AutoMixPlanShared.maxDurationFraction * min(currentLen, nextLen), outEnd - outMin)
        if !(durationSec > 0) { return .none }

        var inOffsetSec = 0.0
        if let (_, i) = automixPair, i.startSec.isFinite { inOffsetSec = min(i.startSec, maxInOffsetFraction * nextLen) }
        return .crossfade(CrossfadePlan(outStartSec: outEnd - durationSec, durationSec: durationSec, inOffsetSec: inOffsetSec,
                                        outGain: input.currentGain ?? gainFor(outAnalysis), inGain: gainFor(inAnalysis)))
    }
}
