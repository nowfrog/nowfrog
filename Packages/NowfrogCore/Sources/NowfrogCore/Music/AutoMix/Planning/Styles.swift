import Foundation

/// Catalogue of the transition styles of smart AutoMix (SF `styles.ts`, v3 analyses): each style, given an exit and an
/// entry point (AutoMixMixPoints), becomes a plan the engine already plays: 'dj' (AutoMixDjPlan.djPlanAt) or 'crossfade'
/// with `echo` and/or `trick`.
/// - beatmatch / beatmatchShort: djPlanAt with outStartSec = exit, inOffsetSec = entry, local BPMs (localBpm) over the
///   overlap's bars. Bars from beatmatchBars (length between djMinSec and djMaxSec) or shortBars (at least
///   shortMixMinSec), the longest that fits, always within maxDurationFraction of the shorter track; every bar played
///   in the overlap, of both tracks, with barConfidence >= djMinConfidence.
/// - riser, dive: crossfade from the exit, automixDurationSec brought into fadeTrickMinSec...fadeTrickMaxSec, with the
///   echo and the filter; echo: crossfade of automixDurationSec with the echo; crossfade: the same without either.
/// - cut tricks: the attack of the new track falls on the exit point (outStartSec = exit - inAtSec) and the chosen entry
///   is heard (inOffsetSec = entry - inAtSec, nil if negative); for the in-tempo tricks a beat from the local tempo of
///   the bars before the exit. validTrick must pass.
/// - 'end' exit: crossfades end at the effective end, cut tricks start from trickStartSec with the outro grid; no
///   in-tempo style.
public enum AutoMixStyles {
    /// Requirements and base quality of a style (SF `StyleSpec`).
    public struct StyleSpec: Equatable, Sendable {
        /// Reliable exit bar (barConfidence >= djMinConfidence).
        public var needsOutBeat: Bool
        /// Reliable bars of the incoming track in the overlap.
        public var needsInBeat: Bool
        /// tempoMatch between the local BPMs.
        public var needsTempo: Bool
        /// Long overlap: compatible key required.
        public var long: Bool
        /// Base quality 0...1.
        public var base: Double
    }

    /// SF `STYLE_SPECS`.
    public static func spec(_ style: MixStyleId) -> StyleSpec {
        switch style {
        case .beatmatch: StyleSpec(needsOutBeat: true, needsInBeat: true, needsTempo: true, long: true, base: 1)
        case .beatmatchShort: StyleSpec(needsOutBeat: true, needsInBeat: true, needsTempo: true, long: false, base: 0.9)
        case .riser: StyleSpec(needsOutBeat: false, needsInBeat: false, needsTempo: false, long: false, base: 0.8)
        case .dive: StyleSpec(needsOutBeat: false, needsInBeat: false, needsTempo: false, long: false, base: 0.75)
        case .echo: StyleSpec(needsOutBeat: false, needsInBeat: false, needsTempo: false, long: false, base: 0.7)
        case .crossfade: StyleSpec(needsOutBeat: false, needsInBeat: false, needsTempo: false, long: false, base: 0.6)
        case .cut: StyleSpec(needsOutBeat: true, needsInBeat: false, needsTempo: false, long: false, base: 0.75)
        case .roll: StyleSpec(needsOutBeat: true, needsInBeat: false, needsTempo: false, long: false, base: 0.8)
        case .stutter: StyleSpec(needsOutBeat: true, needsInBeat: false, needsTempo: false, long: false, base: 0.7)
        case .loopBuild: StyleSpec(needsOutBeat: true, needsInBeat: false, needsTempo: false, long: false, base: 0.8)
        case .brake: StyleSpec(needsOutBeat: false, needsInBeat: false, needsTempo: false, long: false, base: 0.7)
        case .tapeStop: StyleSpec(needsOutBeat: false, needsInBeat: false, needsTempo: false, long: false, base: 0.65)
        case .backspin: StyleSpec(needsOutBeat: false, needsInBeat: false, needsTempo: false, long: false, base: 0.7)
        }
    }

    /// All the styles in the order of SF `STYLE_SPECS` (= MixStyleId.allCases).
    public static let allStyles: [MixStyleId] = MixStyleId.allCases

    /// Bars of the beat-matched mix (beatmatch), length between djMinSec and djMaxSec.
    public static let beatmatchBars: [Int] = [16, 32]
    /// Bars of the short beat-matched mix (beatmatchShort), length at least shortMixMinSec.
    public static let shortBars: [Int] = [4, 8]
    /// Shortest short beat-matched mix (s): below, the overlapping beats are not heard.
    public static let shortMixMinSec: Double = 6

    /// Context of a style plan (SF `StyleContext`): the two v3 analyses, the buffer lengths and the gains.
    public struct StyleContext: Sendable {
        public var out: TrackAnalysis
        public var inc: TrackAnalysis
        /// Buffer lengths (s).
        public var outLenSec: Double
        public var inLenSec: Double
        /// Loudness-levelling gains (as for the crossfade).
        public var gains: AutoMixPlanShared.Gains

        public init(out: TrackAnalysis, inc: TrackAnalysis, outLenSec: Double, inLenSec: Double, gains: AutoMixPlanShared.Gains) {
            self.out = out; self.inc = inc; self.outLenSec = outLenSec; self.inLenSec = inLenSec; self.gains = gains
        }

        var outStructure: TrackStructure { AutoMixMixPoints.structureOf(out) }
        var incStructure: TrackStructure { AutoMixMixPoints.structureOf(inc) }
    }

    /// A style plan: a crossfade or a DJ plan (SF `StylePlan`).
    public enum StylePlan: Equatable, Sendable {
        case crossfade(CrossfadePlan)
        case dj(DjTransitionPlan)

        public var outStartSec: Double {
            switch self { case let .crossfade(p): p.outStartSec; case let .dj(p): p.outStartSec }
        }
        public var durationSec: Double {
            switch self { case let .crossfade(p): p.durationSec; case let .dj(p): p.durationSec }
        }
        public var inOffsetSec: Double {
            switch self { case let .crossfade(p): p.inOffsetSec; case let .dj(p): p.inOffsetSec }
        }
        /// The plan as a TransitionPlan.
        public var transitionPlan: TransitionPlan {
            switch self { case let .crossfade(p): .crossfade(p); case let .dj(p): .dj(p) }
        }
    }

    /// Bars before the exit over which the beat of the in-tempo tricks is measured (the ones the trick plays).
    private static let trickBeatBars = 4
    private static let eps = 1e-9

    /// Plan of the style between the two points, or nil if the style cannot be done there.
    public static func buildStylePlan(_ style: MixStyleId, _ exit: AutoMixMixPoints.ExitPoint,
                                      _ entry: AutoMixMixPoints.EntryPoint, _ ctx: StyleContext) -> StylePlan? {
        let outLenSec = ctx.outLenSec, inLenSec = ctx.inLenSec
        if !(outLenSec > 0 && inLenSec > 0 && exit.sec.isFinite && entry.sec.isFinite) { return nil }
        if !(entry.sec >= 0 && entry.sec < inLenSec) { return nil }
        let spec = spec(style)
        if spec.needsOutBeat && exit.kind != .end && !reliableAt(ctx.outStructure, exit.bar) { return nil }
        if spec.needsInBeat && !reliableAt(ctx.incStructure, entry.bar) { return nil }
        let endEff = min(ctx.out.endSec, outLenSec)
        let limit = AutoMixPlanShared.maxDurationFraction * min(outLenSec, inLenSec)
        switch style {
        case .beatmatch:
            return beatmatchPlan(beatmatchBars, AutoMixDjPlan.djMinSec, exit, entry, ctx, endEff, limit).map { .dj($0) }
        case .beatmatchShort:
            return beatmatchPlan(shortBars, shortMixMinSec, exit, entry, ctx, endEff, limit).map { .dj($0) }
        case .riser, .dive, .echo, .crossfade:
            return fadePlan(style, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        case .cut: return cutPlan(.cut, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        case .roll: return cutPlan(.roll, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        case .stutter: return cutPlan(.stutter, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        case .loopBuild: return cutPlan(.loopBuild, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        case .brake: return cutPlan(.brake, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        case .tapeStop: return cutPlan(.tapeStop, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        case .backspin: return cutPlan(.backspin, exit, entry, ctx, endEff, limit).map { .crossfade($0) }
        }
    }

    /// The bar exists and is reliable for the beat-matched mix.
    private static func reliableAt(_ s: TrackStructure, _ bar: Int?) -> Bool {
        guard let bar else { return false }
        return bar >= 0 && bar < s.bars.count && s.barConfidence[bar] >= AutoMixDjPlan.djMinConfidence
    }

    /// Every bar played between bar `fromBar` and `toSec` (excluded) is reliable for the beat-matched mix.
    private static func reliableUntil(_ s: TrackStructure, _ fromBar: Int, _ toSec: Double) -> Bool {
        // the bars are rounded to the ms: one starting within 1 ms of toSec is not played
        var b = fromBar
        while b < s.bars.count && s.bars[b] < toSec - 1e-3 {
            if s.barConfidence[b] < AutoMixDjPlan.djMinConfidence { return false }
            b += 1
        }
        return true
    }

    /// Beat-matched mix: the longest overlap among `barsList` that keeps all the rules.
    private static func beatmatchPlan(_ barsList: [Int], _ minSec: Double, _ exit: AutoMixMixPoints.ExitPoint,
                                      _ entry: AutoMixMixPoints.EntryPoint, _ ctx: StyleContext, _ endEff: Double,
                                      _ limit: Double) -> DjTransitionPlan? {
        guard exit.kind != .end, let exitBar = exit.bar, let entryBar = entry.bar else { return nil }
        let os = ctx.outStructure, ins = ctx.incStructure
        let maxSec = min(AutoMixDjPlan.djMaxSec, limit)
        let inEnd = min(ctx.inc.endSec, ctx.inLenSec)
        for bars in barsList.sorted(by: >) {
            guard let outBpm = AutoMixStructure.localBpm(os, exitBar, bars),
                  let inBpm = AutoMixStructure.localBpm(ins, entryBar, bars) else { return nil }
            let durationSec = (Double(bars) * 4 * 60) / outBpm
            if durationSec < minSec - eps || durationSec > maxSec + eps { continue }
            if !reliableUntil(os, exitBar, exit.sec + durationSec) { continue }
            guard let plan = AutoMixDjPlan.djPlanAt(AutoMixDjPlan.DjPlanAtInput(
                outStartSec: exit.sec, bars: bars, outBpm: outBpm, inBpm: inBpm, inOffsetSec: entry.sec, outEndSec: endEff,
                inEndSec: inEnd, gains: ctx.gains, outPeak: ctx.out.peak, inPeak: ctx.inc.peak))
            else { continue }
            if !reliableUntil(ins, entryBar, plan.inOffsetSec + plan.rate * plan.durationSec) { continue }
            return plan
        }
        return nil
    }

    /// riser, dive, echo and plain crossfade: from the exit, or up to the effective end for 'end'.
    private static func fadePlan(_ style: MixStyleId, _ exit: AutoMixMixPoints.ExitPoint, _ entry: AutoMixMixPoints.EntryPoint,
                                 _ ctx: StyleContext, _ endEff: Double, _ limit: Double) -> CrossfadePlan? {
        let out = ctx.out
        let filtered = style == .riser || style == .dive
        var durationSec = AutoMixPlan.automixDurationSec(out, ctx.inc)
        if filtered { durationSec = min(max(durationSec, AutoMixTricks.fadeTrickMinSec), AutoMixTricks.fadeTrickMaxSec) }
        let atEnd = exit.kind == .end
        // room up to the effective end (for 'end' from the effective start, as in phase 5)
        let room = atEnd ? endEff - min(max(0, out.startSec), endEff) : endEff - exit.sec
        durationSec = min(durationSec, limit, room)
        if !(durationSec > 0) { return nil }
        if filtered && durationSec < AutoMixTricks.fadeTrickMinSec - eps { return nil }
        let outStartSec = atEnd ? endEff - durationSec : exit.sec
        if !(outStartSec >= 0) { return nil }
        var plan = CrossfadePlan(outStartSec: outStartSec, durationSec: durationSec, inOffsetSec: entry.sec,
                                 outGain: ctx.gains.outGain, inGain: ctx.gains.inGain)
        if style != .crossfade { plan.echo = AutoMixEcho.echoOutFor(out) }
        if style == .riser { plan.trick = .fade(kind: .riser) }
        if style == .dive { plan.trick = .fade(kind: .dive) }
        return plan
    }

    /// Cut tricks: the attack of the new track on the exit point (or, for 'end', as in phase 5 with trickStartSec).
    private static func cutPlan(_ kind: CutTrickKind, _ exit: AutoMixMixPoints.ExitPoint, _ entry: AutoMixMixPoints.EntryPoint,
                                _ ctx: StyleContext, _ endEff: Double, _ limit: Double) -> CrossfadePlan? {
        let out = ctx.out
        let atEnd = exit.kind == .end
        let outroGrid = out.rhythm?.outro
        var beatSec = 0.0
        if AutoMixTricks.needsBeat.contains(DjTrickKind(rawValue: kind.rawValue)!) {
            var bpm: Double?
            if atEnd {
                // as in phase 5: the outro grid, here as reliable as for the beat-matched mix
                if let g = outroGrid, g.confidence >= AutoMixDjPlan.djMinConfidence { bpm = g.bpm }
            } else if let bar = exit.bar {
                bpm = AutoMixStructure.localBpm(ctx.outStructure, bar - trickBeatBars, trickBeatBars)
            }
            guard let bpm, bpm.isFinite, bpm > 0 else { return nil }
            beatSec = 60 / bpm
        }
        let inAtSec = AutoMixTricks.trickLengthSec(kind, beatSec)
        let durationSec = inAtSec + AutoMixTricks.slamSec
        if durationSec > limit + eps { return nil }
        let outMin = min(max(0, out.startSec), endEff)
        // for 'end' the whole transition (attack included) ends by the effective end
        let start: Double? = atEnd ? AutoMixTricks.trickStartSec(outroGrid, endEff, durationSec, outMin) : exit.sec - inAtSec
        guard let outStartSec = start, outStartSec >= outMin, outStartSec + durationSec <= endEff + eps else { return nil }
        let inOffsetSec = entry.sec - inAtSec
        if inOffsetSec < 0 { return nil }
        let trick = DjTrick.cut(kind: kind, inAtSec: inAtSec, beatSec: beatSec)
        if !AutoMixTricks.validTrick(trick, durationSec, outStartSec) { return nil }
        return CrossfadePlan(outStartSec: outStartSec, durationSec: durationSec, inOffsetSec: inOffsetSec,
                             outGain: ctx.gains.outGain, inGain: ctx.gains.inGain, trick: trick)
    }
}
