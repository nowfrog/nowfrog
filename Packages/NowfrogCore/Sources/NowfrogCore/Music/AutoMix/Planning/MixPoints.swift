import Foundation

/// Exit and entry points of a smart AutoMix transition, from the track structure (SF `mixPoints.ts`, v3 analyses). The
/// planner picks the best pair among them.
/// - Exits: phrase and section starts in the last maxExitBeforeEndSec of the effective end (never past the buffer),
///   never before notBeforeSec, leaving at least minExitLeadSec before the end; the effective end ('end') only if there
///   is no other exit or the outro fades.
/// - Entries: the effective start (snapped to the reliable bar starting within 1/4 bar of it, even slightly before;
///   otherwise the effective start off the grid), the first phrase, the later section starts within
///   maxInOffsetFraction of the length and, with an off-grid start, the first bar from there. For upNext tracks only
///   the start or, at most, a few seconds of empty intro skipped to the first phrase.
/// - Only reliable bars (barConfidence >= phraseMinConfidence). Energy and vocal of a point: means of the pointBars bars
///   from there (for 'end' the last ones before the end).
public enum AutoMixMixPoints {
    /// The exit falls at most this long before the effective end.
    public static let maxExitBeforeEndSec: Double = 45
    /// upNext: the empty intro is skipped only if the first phrase falls within this long from the effective start.
    public static let upNextMaxIntroSkipSec: Double = 8
    /// "Empty" intro: every bar with vocal and energy (0...1) within these values.
    public static let emptyIntroMaxVocal: Double = 0.3
    public static let emptyIntroMaxEnergy: Double = 0.34
    /// An exit leaves at least this long before the effective end.
    public static let minExitLeadSec: Double = 4

    /// Bars over which energy and vocal of a point are averaged.
    private static let pointBars = 4
    /// 'start' snaps to a bar starting within this fraction of a bar from startSec (also before).
    private static let startSnapBars = 0.25
    /// Tolerance on times (s): the bars are rounded to the ms.
    private static let eps = 1e-3

    /// An exit point (SF `ExitPoint`).
    public struct ExitPoint: Equatable, Sendable {
        public enum Kind: String, Sendable { case phrase, section, end }
        /// Exit point (s of the outgoing track).
        public var sec: Double
        /// 'end' = the transition ends at the effective end.
        public var kind: Kind
        /// Bar index; nil off the grid or for 'end'.
        public var bar: Int?
        /// barConfidence of the bar (0 if bar is nil).
        public var confidence: Double
        /// Means of the 4 bars from here (0...1); for 'end' the last 4 before the end.
        public var energy: Double
        public var vocal: Double
        public var section: StructureSection

        public init(sec: Double, kind: Kind, bar: Int?, confidence: Double, energy: Double, vocal: Double,
                    section: StructureSection) {
            self.sec = sec; self.kind = kind; self.bar = bar; self.confidence = confidence; self.energy = energy
            self.vocal = vocal; self.section = section
        }
    }

    /// An entry point (SF `EntryPoint`).
    public struct EntryPoint: Equatable, Sendable {
        public enum Kind: String, Sendable { case start, introSkip, phrase, section }
        /// Position of the incoming track heard at the exit point.
        public var sec: Double
        public var kind: Kind
        /// Bar index; nil off the grid ('start' without a reliable bar within 1/4 bar of the effective start).
        public var bar: Int?
        /// barConfidence of the bar (0 if bar is nil).
        public var confidence: Double
        /// Means of the 4 bars from here (0...1).
        public var energy: Double
        public var vocal: Double
        public var section: StructureSection
        /// sec - startSec (0 for a 'start' on a bar that begins slightly before startSec).
        public var skippedSec: Double

        public init(sec: Double, kind: Kind, bar: Int?, confidence: Double, energy: Double, vocal: Double,
                    section: StructureSection, skippedSec: Double) {
            self.sec = sec; self.kind = kind; self.bar = bar; self.confidence = confidence; self.energy = energy
            self.vocal = vocal; self.section = section; self.skippedSec = skippedSec
        }
    }

    /// The structure of a v3 analysis (SF `Structured`); without one (the callers always pass v3 analyses) the empty
    /// structure of the effective span.
    static func structureOf(_ a: TrackAnalysis) -> TrackStructure {
        a.structure ?? AutoMixStructure.emptyStructure(startSec: a.startSec, endSec: a.endSec)
    }

    /// Exits in ascending order, without duplicates; never empty: at least 'end'.
    public static func exitPoints(_ out: TrackAnalysis, _ outLenSec: Double, _ notBeforeSec: Double) -> [ExitPoint] {
        let s = structureOf(out)
        let endEff = min(out.endSec, outLenSec)
        let lo = max(notBeforeSec, endEff - maxExitBeforeEndSec)
        let hi = endEff - minExitLeadSec
        var points: [ExitPoint] = []
        for b in boundaryBars(s) {
            let sec = s.bars[b]
            if sec < lo - eps || sec > hi + eps { continue }
            let l = levelsFrom(s, b)
            points.append(ExitPoint(sec: sec, kind: kindAt(s, b) == .section ? .section : .phrase, bar: b,
                                    confidence: s.barConfidence[b], energy: l.energy, vocal: l.vocal, section: l.section))
        }
        if points.isEmpty || out.outroShape == .fade {
            // the last bar that plays before the end
            let last = max(0, AutoMixStructure.barAt(s, endEff - eps))
            points.append(ExitPoint(sec: endEff, kind: .end, bar: nil, confidence: 0,
                                    energy: AutoMixStructure.meanOf(s.barEnergy, last - pointBars + 1, pointBars),
                                    vocal: AutoMixStructure.meanOf(s.barVocal, last - pointBars + 1, pointBars),
                                    section: AutoMixStructure.sectionOf(s, last)))
        }
        return points
    }

    /// Entries in ascending order, without duplicates; the first is always 'start'.
    public static func entryPoints(_ inc: TrackAnalysis, _ inLenSec: Double, _ fromUpNext: Bool) -> [EntryPoint] {
        let s = structureOf(inc)
        let startSec = inc.startSec
        let maxSec = AutoMixPlan.maxInOffsetFraction * inLenSec
        func point(_ kind: EntryPoint.Kind, _ b: Int) -> EntryPoint {
            let l = levelsFrom(s, b)
            // the start's bar can begin slightly before startSec: nothing is skipped
            return EntryPoint(sec: s.bars[b], kind: kind, bar: b, confidence: s.barConfidence[b], energy: l.energy,
                              vocal: l.vocal, section: l.section, skippedSec: max(0, s.bars[b] - startSec))
        }

        // 'start': the reliable bar of the start (startBar), otherwise the effective start off the grid
        let snapped = startBar(s, startSec)
        let start: EntryPoint
        if snapped >= 0 {
            start = point(.start, snapped)
        } else {
            let b = max(0, AutoMixStructure.barAt(s, startSec))
            let l = levelsFrom(s, b)
            start = EntryPoint(sec: startSec, kind: .start, bar: nil, confidence: 0, energy: l.energy, vocal: l.vocal,
                               section: l.section, skippedSec: 0)
        }
        var points = [start]
        let startBarIndex = start.bar ?? max(0, AutoMixStructure.barAt(s, startSec))
        let after: (Int) -> Bool = { s.bars[$0] > start.sec + eps && s.bars[$0] < maxSec }
        // the first phrase from the start (also the start's bar slightly before startSec: then it is 'start')
        let firstPhrase = s.phrases.first { s.bars[$0] >= min(startSec, start.sec) - eps }

        if fromUpNext {
            // off-grid start before the first bar: the music before (pickup) is not measured, the start is the only entry
            let unmeasured = start.bar == nil && AutoMixStructure.barAt(s, startSec) < 0
            if !unmeasured, let firstPhrase, after(firstPhrase),
               s.bars[firstPhrase] <= startSec + upNextMaxIntroSkipSec + eps,
               emptyBars(s, startBarIndex, firstPhrase) {
                points.append(point(.introSkip, firstPhrase))
            }
            return points
        }

        var candidates = Set<Int>()
        if let firstPhrase { candidates.insert(firstPhrase) }
        if start.bar == nil {
            // off-grid start: the first reliable bar from startSec stays an in-tempo entry
            if let first = s.bars.firstIndex(where: { $0 >= startSec - eps }), reliable(s, first) { candidates.insert(first) }
        }
        for sec in s.sections where reliable(s, sec.startBar) { candidates.insert(sec.startBar) }
        for b in candidates.filter(after).sorted() {
            points.append(point(kindAt(s, b) == .section ? .section : .phrase, b))
        }
        return points
    }

    private static func reliable(_ s: TrackStructure, _ b: Int) -> Bool {
        s.barConfidence[b] >= AutoMixStructure.phraseMinConfidence
    }

    /// Bar of the start: between the last bar before startSec and the first from startSec, the closest to startSec that
    /// is reliable, not before 0 s and within startSnapBars bars of startSec; -1 if none.
    private static func startBar(_ s: TrackStructure, _ startSec: Double) -> Int {
        let bars = s.bars
        let n = bars.count
        let next = bars.firstIndex { $0 >= startSec - eps } ?? n
        var best = -1
        for b in [next - 1, next] {
            if b < 0 || b >= n || bars[b] < 0 || !reliable(s, b) { continue }
            // length of the bar (the last: the previous one's)
            let len = b + 1 < n ? bars[b + 1] - bars[b] : b > 0 ? bars[b] - bars[b - 1] : 0
            let dist = abs(bars[b] - startSec)
            if dist > startSnapBars * len + eps { continue }
            if best < 0 || dist < abs(bars[best] - startSec) { best = b }
        }
        return best
    }

    /// Phrases and section starts on reliable bars, ascending and without duplicates.
    private static func boundaryBars(_ s: TrackStructure) -> [Int] {
        var out = Set<Int>()
        for p in s.phrases where reliable(s, p) { out.insert(p) }
        for sec in s.sections where reliable(s, sec.startBar) { out.insert(sec.startBar) }
        return out.sorted()
    }

    /// 'section' if the bar starts a section, otherwise 'phrase'.
    private static func kindAt(_ s: TrackStructure, _ b: Int) -> ExitPoint.Kind {
        s.sections.contains { $0.startBar == b } ? .section : .phrase
    }

    /// Mean energy and vocal of the pointBars bars from b, and its section.
    private static func levelsFrom(_ s: TrackStructure, _ b: Int) -> (energy: Double, vocal: Double, section: StructureSection) {
        (AutoMixStructure.meanOf(s.barEnergy, b, pointBars), AutoMixStructure.meanOf(s.barVocal, b, pointBars),
         AutoMixStructure.sectionOf(s, b))
    }

    /// Bars from..<to are an empty intro: each without vocal and at low energy.
    private static func emptyBars(_ s: TrackStructure, _ from: Int, _ to: Int) -> Bool {
        var b = from
        while b < to {
            if s.barVocal[b] > emptyIntroMaxVocal || s.barEnergy[b] > emptyIntroMaxEnergy { return false }
            b += 1
        }
        return true
    }
}
