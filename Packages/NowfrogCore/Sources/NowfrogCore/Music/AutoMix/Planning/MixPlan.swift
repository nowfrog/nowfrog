import Foundation

/// Candidate plan of smart AutoMix (SF `mixPlan.ts`, v3 analyses of both tracks): every exit × every entry × every style
/// that can be done becomes a candidate with a score; the choice is among the best with a little randomness (stable
/// seed of the transition, AutoMixVariety). planTransition uses it for Safe ('automix') and Full ('dj') AutoMix; with
/// v1/v2 analyses planSmartTransition gives nil and the phase-5/7 plan stays.
///
/// Score (each part 0...1, weights scoreWeights): score = base · Σ(w·part)/Σw − variety. Parts: phrase, energy, tempo,
/// key, vocal, skip, confidence, fit (styleFit), variety (varietyPenalty). Choice (chooseCandidate): if the last two
/// styles are the same and another valid style exists, the repeated one is dropped. Safe: below safeMinScore or with
/// bars under safeMinBarConfidence no candidate (planSmartTransition then does the clean AutoMix crossfade with `mix`);
/// otherwise only the candidates passing the same thresholds stay. Full: always a candidate. Then the best of each
/// style is kept and one is picked at random (seededRandom(seed)) among the styles within nearBestMargin of the best.
public enum AutoMixMixPlan {
    /// Weights of the score parts.
    public struct ScoreWeights: Equatable, Sendable {
        public let phrase: Double, energy: Double, tempo: Double, key: Double, vocal: Double, skip: Double,
                   confidence: Double, fit: Double
    }

    public static let scoreWeights = ScoreWeights(phrase: 3, energy: 2, tempo: 2, key: 2, vocal: 3, skip: 1.5,
                                                  confidence: 2, fit: 3)
    /// Safe AutoMix threshold: below, the clean crossfade of phase 5.
    public static let safeMinScore: Double = 0.6
    /// Safe: exit, entry and bars used at least this reliable.
    public static let safeMinBarConfidence: Double = 0.7
    /// Candidates "near the best" (score gap), among which one is picked at random.
    public static let nearBestMargin: Double = 0.05
    /// Overlap (s) past which a compatible key is needed (clash = candidate excluded).
    public static let longOverlapSec: Double = 8
    /// Penalty per minute of skipped music of the incoming track.
    public static let skipPenaltyPerMin: Double = 0.25

    /// Score parts of a candidate (SF `ScoreParts`).
    public struct ScoreParts: Equatable, Sendable {
        public var phrase: Double
        public var energy: Double
        public var tempo: Double
        public var key: Double
        public var vocal: Double
        public var skip: Double
        public var confidence: Double
        /// styleFit: how well the style suits the musical moment.
        public var fit: Double
        /// AutoMixStyles.spec(style).base.
        public var base: Double
        /// varietyPenalty.
        public var variety: Double
    }

    /// A candidate transition (SF `Candidate`).
    public struct Candidate: Equatable, Sendable {
        public var style: MixStyleId
        public var exit: AutoMixMixPoints.ExitPoint
        public var entry: AutoMixMixPoints.EntryPoint
        public var plan: AutoMixStyles.StylePlan
        public var parts: ScoreParts
        public var score: Double
    }

    /// phrase values per kind of point.
    private static let phraseSection = 1.0, phrasePhrase = 0.85, phraseStart = 0.7, phraseEnd = 0.4
    /// energy: bonus of a high chorus after a build and penalty of a long overlap from high to low.
    private static let dropBonus = 0.2, highToLowPenalty = 0.3
    /// key per compatibility.
    private static func keyScore(_ k: KeyCompatibility) -> Double {
        switch k {
        case .same, .relative: 1
        case .adjacent: 0.85
        case .unknown: 0.6
        case .clash: 0.2
        }
    }
    /// skip: penalty of an exit maxExitBeforeEndSec before the effective end.
    private static let earlyExitPenalty = 0.2
    /// confidence of an 'end' exit (effective end, no bar).
    private static let endConfidence = 0.5
    /// Styles that prepare an entry into the chorus.
    private static let buildStyles: Set<MixStyleId> = [.riser, .loopBuild, .roll]
    /// Generation order (on a tie the first wins).
    public static let styleOrder: [MixStyleId] = [.beatmatch, .beatmatchShort, .riser, .dive, .echo, .crossfade, .cut, .roll,
                                                  .stutter, .loopBuild, .brake, .tapeStop, .backspin]
    /// Tolerance on times (s): the bars are rounded to the ms.
    private static let eps = 1e-3
    /// Energy rise (or fall) from which a build (or exit) style fits fully.
    private static let fitSwing = 0.3

    private static func clamp01(_ n: Double) -> Double { min(1, max(0, n)) }

    /// How well the style suits the musical moment (0...1), from the energies and vocals of the two points and the
    /// section entered, as a DJ would choose.
    public static func styleFit(_ style: MixStyleId, _ exit: AutoMixMixPoints.ExitPoint, _ entry: AutoMixMixPoints.EntryPoint) -> Double {
        let e1 = exit.energy
        let e2 = entry.energy
        let rise = e2 - e1
        let level = (e1 + e2) / 2
        let highEntry = entry.section.energy == .high
        let chorusEntry = entry.section.label == .chorus
        let sectionEntry = entry.kind == .section
        switch style {
        case .beatmatch:
            return clamp01((1 - abs(rise) * 2) * (1 - 0.6 * max(exit.vocal, entry.vocal)) * (0.7 + 0.3 * level))
        case .beatmatchShort:
            return clamp01((1 - abs(rise) * 1.5) * (0.75 + 0.25 * level))
        case .riser:
            return clamp01(0.45 + (0.55 * rise) / fitSwing + (chorusEntry && highEntry ? 0.15 : 0))
        case .loopBuild, .roll:
            return clamp01(0.35 + (0.65 * rise) / fitSwing + (highEntry ? 0.15 : 0))
        case .dive:
            return clamp01(0.45 - (0.55 * rise) / fitSwing)
        case .echo:
            return clamp01(0.5 - (0.4 * rise) / fitSwing + 0.25 * exit.vocal)
        case .brake, .tapeStop, .backspin:
            return clamp01(0.2 + 0.5 * e1 + (0.4 * max(0, -rise)) / fitSwing + (entry.kind == .start ? 0.1 : 0))
        case .cut:
            return clamp01(0.25 + 0.75 * min(e1, e2) + (sectionEntry ? 0.1 : 0))
        case .stutter:
            return clamp01(0.25 + 0.65 * e1 + (sectionEntry ? 0.1 : 0))
        case .crossfade:
            return clamp01(1 - 0.8 * level)
        }
    }

    /// Score of the candidate.
    public static func scoreCandidate(_ style: MixStyleId, _ exit: AutoMixMixPoints.ExitPoint,
                                      _ entry: AutoMixMixPoints.EntryPoint, _ plan: AutoMixStyles.StylePlan,
                                      _ ctx: AutoMixStyles.StyleContext, _ memory: MixMemory) -> (parts: ScoreParts, score: Double) {
        let out = ctx.out
        let spec = AutoMixStyles.spec(style)
        let overlap = overlapSec(plan)
        let endEff = min(out.endSec, ctx.outLenSec)

        let exitPhrase: Double = switch exit.kind {
        case .section: phraseSection
        case .phrase: phrasePhrase
        case .end: out.outroShape == .fade ? phraseSection : phraseEnd
        }
        let entryPhrase: Double = entry.kind == .section ? phraseSection : entry.kind == .phrase ? phrasePhrase : phraseStart

        var energy = 1 - abs(exit.energy - entry.energy)
        if buildStyles.contains(style) && entry.section.label == .chorus && entry.section.energy == .high {
            energy = min(1, energy + dropBonus)
        }
        if overlap > longOverlapSec && exit.section.energy == .high && entry.section.energy == .low {
            energy -= highToLowPenalty
        }

        var tempo = 1.0
        if spec.needsTempo, case let .dj(p) = plan { tempo = clamp01(1 - abs(p.rate - 1) / AutoMixDjPlan.djMaxRateDelta) }
        let skip = 1 - skipPenaltyPerMin * (entry.skippedSec / 60)
            - ((endEff - exit.sec) / AutoMixMixPoints.maxExitBeforeEndSec) * earlyExitPenalty

        let parts = ScoreParts(
            phrase: (exitPhrase + entryPhrase) / 2,
            energy: clamp01(energy),
            tempo: tempo,
            key: keyScore(AutoMixKey.keyCompatibility(ctx.outStructure.key, ctx.incStructure.key)),
            vocal: overlap > 0 ? clamp01(1 - vocalOverlap(plan, ctx)) : 1,
            skip: clamp01(skip),
            confidence: confidenceOf(style, exit, entry, plan, ctx),
            fit: styleFit(style, exit, entry),
            base: spec.base,
            variety: AutoMixVariety.varietyPenalty(memory, style))
        let w = scoreWeights
        let weighted = w.phrase * parts.phrase + w.energy * parts.energy + w.tempo * parts.tempo + w.key * parts.key
            + w.vocal * parts.vocal + w.skip * parts.skip + w.confidence * parts.confidence + w.fit * parts.fit
        let total = w.phrase + w.energy + w.tempo + w.key + w.vocal + w.skip + w.confidence + w.fit
        return (parts, (parts.base * weighted) / total - parts.variety)
    }

    /// Stable sort by descending score (on a tie the original order stays, as JS Array.prototype.sort).
    private static func sortedByScore(_ list: [Candidate]) -> [Candidate] {
        list.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }.map(\.element)
    }

    /// All the candidates (exits × entries × styles), by descending score (on a tie, in generation order).
    public static func candidates(_ ctx: AutoMixStyles.StyleContext, _ notBeforeSec: Double, _ fromUpNext: Bool,
                                  _ memory: MixMemory) -> [Candidate] {
        let exits = AutoMixMixPoints.exitPoints(ctx.out, ctx.outLenSec, notBeforeSec)
        let entries = AutoMixMixPoints.entryPoints(ctx.inc, ctx.inLenSec, fromUpNext)
        let clash = AutoMixKey.keyCompatibility(ctx.outStructure.key, ctx.incStructure.key) == .clash
        var list: [Candidate] = []
        for exit in exits {
            for entry in entries {
                for style in styleOrder {
                    guard let plan = AutoMixStyles.buildStylePlan(style, exit, entry, ctx) else { continue }
                    // the cut tricks start before the exit: never before notBeforeSec
                    if plan.outStartSec < notBeforeSec { continue }
                    if clash && overlapSec(plan) > longOverlapSec { continue }
                    let (parts, score) = scoreCandidate(style, exit, entry, plan, ctx, memory)
                    list.append(Candidate(style: style, exit: exit, entry: entry, plan: plan, parts: parts, score: score))
                }
            }
        }
        return sortedByScore(list)
    }

    /// The candidate to play, or nil (Safe under the thresholds, or no candidate).
    public static func chooseCandidate(_ list: [Candidate], _ level: MixLevel, _ memory: MixMemory, _ seed: UInt32) -> Candidate? {
        let safe = level == .safe
        let valid: (Candidate) -> Bool = { !safe || safeEnough($0) }
        var pool = list
        if let repeated = AutoMixVariety.repeatedTwice(memory), pool.contains(where: { $0.style != repeated && valid($0) }) {
            pool = pool.filter { $0.style != repeated }
        }
        guard let best = bestOf(pool) else { return nil }
        if level == .safe {
            if !safeEnough(best) { return nil }
            pool = pool.filter(safeEnough)
        }
        // the best of each style (the list is already by score), then at random among the styles near the best
        var seen = Set<MixStyleId>()
        var near: [Candidate] = []
        for c in sortedByScore(pool) {
            if seen.contains(c.style) { continue }
            seen.insert(c.style)
            if c.score >= best.score - nearBestMargin { near.append(c) }
        }
        let pick = Int((AutoMixVariety.seededRandom(seed)() * Double(near.count)).rounded(.down))
        return near[min(pick, near.count - 1)]
    }

    /// v3 plan; nil if one of the two analyses is not v3 (planTransition then uses the phase-5/7 rule).
    public static func planSmartTransition(_ input: PlanInput, _ level: MixLevel, _ gains: AutoMixPlanShared.Gains) -> TransitionPlan? {
        let current = input.current
        guard let next = input.next else { return nil }
        guard let out = current.analysis, let inc = next.analysis, out.hasStructure, inc.hasStructure,
              let outS = out.structure, let incS = inc.structure else { return nil }
        guard let outLenSec = AutoMixPlanShared.trackLengthSec(current), let inLenSec = AutoMixPlanShared.trackLengthSec(next)
        else { return nil }

        let ctx = AutoMixStyles.StyleContext(out: out, inc: inc, outLenSec: outLenSec, inLenSec: inLenSec, gains: gains)
        let notBeforeSec = input.notBeforeSec.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let memory = input.mixMemory ?? .empty
        let list = candidates(ctx, notBeforeSec, input.nextFromUpNext, memory)
        if let chosen = chooseCandidate(list, level, memory, input.seed ?? 0) {
            let reason = reasonOf(chosen, AutoMixKey.keyCompatibility(outS.key, incS.key))
            let mix = MixInfo(style: chosen.style, score: chosen.score, reason: reason)
            switch chosen.plan {
            case var .crossfade(p): p.mix = mix; return .crossfade(p)
            case var .dj(p): p.mix = mix; return .dj(p)
            }
        }
        // Full without any candidate: the phase-5/7 plan
        if level == .full { return nil }
        // Safe: the clean crossfade of phase 5
        let clean = AutoMixPlan.planCleanCrossfade(input)
        guard case var .crossfade(p) = clean else { return clean }
        let reason: MixReason = gridMissing(outS) || gridMissing(incS) ? .beatUnsure : .safeFallback
        p.mix = MixInfo(style: .crossfade, score: list.first?.score ?? 0, reason: reason)
        return .crossfade(p)
    }

    /// The candidate can play with Safe AutoMix: score and bars used above the thresholds.
    private static func safeEnough(_ c: Candidate) -> Bool {
        c.score >= safeMinScore && c.exit.confidence >= safeMinBarConfidence && c.entry.confidence >= safeMinBarConfidence
            && c.parts.confidence >= safeMinBarConfidence
    }

    /// The first candidate with the highest score; nil if there are none.
    private static func bestOf(_ list: [Candidate]) -> Candidate? {
        var best: Candidate?
        for c in list where best == nil || c.score > best!.score { best = c }
        return best
    }

    /// The grid is missing: no BPM or mean reliability below the phrases'.
    private static func gridMissing(_ s: TrackStructure) -> Bool {
        s.bpm == nil || !(s.gridConfidence >= AutoMixStructure.phraseMinConfidence)
    }

    /// Why for the Queue, in this order: entry to a section, intro skipped, compatible key, clash.
    private static func reasonOf(_ c: Candidate, _ key: KeyCompatibility) -> MixReason? {
        if c.entry.kind == .section {
            switch c.entry.section.label {
            case .verse: return .entry(.verse)
            case .chorus: return .entry(.chorus)
            case .break: return .entry(.break)
            default: break
            }
        }
        if c.entry.kind == .introSkip { return .introSkip }
        if AutoMixStyles.spec(c.style).long && (key == .same || key == .relative || key == .adjacent) { return .keyMatch }
        if key == .clash { return .keyClash }
        return nil
    }

    /// Seconds the two tracks play together: 0 for the cut tricks (the attack replaces the outgoing track).
    private static func overlapSec(_ plan: AutoMixStyles.StylePlan) -> Double {
        if case let .crossfade(p) = plan, case .cut? = p.trick { return 0 }
        return plan.durationSec
    }

    /// Duration-weighted mean, over the outgoing bars in the overlap, of min(outgoing vocal, incoming vocal).
    private static func vocalOverlap(_ plan: AutoMixStyles.StylePlan, _ ctx: AutoMixStyles.StyleContext) -> Double {
        let os = ctx.outStructure
        let ins = ctx.incStructure
        let outBars = os.bars
        let rate: Double = if case let .dj(p) = plan { p.rate } else { 1 }
        let from = plan.outStartSec
        let to = from + plan.durationSec
        let inOffset = plan.inOffsetSec
        var sum = 0.0
        var total = 0.0
        var b = max(0, AutoMixStructure.barAt(os, from))
        while b < outBars.count && outBars[b] < to {
            defer { b += 1 }
            let a = max(outBars[b], from)
            let z = b + 1 < outBars.count ? min(outBars[b + 1], to) : to
            let len = z - a
            if !(len > 0) { continue }
            // the incoming bar heard in the middle of this stretch
            let ib = AutoMixStructure.barAt(ins, inOffset + rate * ((a + z) / 2 - from))
            let v = ib < 0 ? 0 : min(os.barVocal[b], ins.barVocal[ib])
            sum += v * len
            total += len
        }
        return total > 0 ? sum / total : 0
    }

    /// confidence of the candidate.
    private static func confidenceOf(_ style: MixStyleId, _ exit: AutoMixMixPoints.ExitPoint,
                                     _ entry: AutoMixMixPoints.EntryPoint, _ plan: AutoMixStyles.StylePlan,
                                     _ ctx: AutoMixStyles.StyleContext) -> Double {
        if exit.kind == .end { return endConfidence }
        let spec = AutoMixStyles.spec(style)
        let os = ctx.outStructure
        if spec.needsTempo, case let .dj(p) = plan {
            guard let exitBar = exit.bar, let entryBar = entry.bar else { return 0 }
            let ins = ctx.incStructure
            let inEnd = p.inOffsetSec + p.rate * p.durationSec
            return min(minConfidence(os, exitBar, AutoMixStructure.barAt(os, p.outStartSec + p.durationSec - eps)),
                       minConfidence(ins, entryBar, AutoMixStructure.barAt(ins, inEnd - eps)))
        }
        if spec.needsOutBeat {
            guard let exitBar = exit.bar else { return 0 }
            return minConfidence(os, max(0, AutoMixStructure.barAt(os, plan.outStartSec + eps)), exitBar)
        }
        return 1
    }

    /// Minimum barConfidence of the bars from...to (inclusive; at least bar `from`).
    private static func minConfidence(_ s: TrackStructure, _ from: Int, _ to: Int) -> Double {
        let conf = s.barConfidence
        var m = from >= 0 && from < conf.count ? conf[from] : 0
        var b = from + 1
        while b <= to && b < conf.count {
            if conf[b] < m { m = conf[b] }
            b += 1
        }
        return m
    }
}
