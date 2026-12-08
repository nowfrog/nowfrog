import Foundation

// Data types of a track analysis for AutoMix (SF `src/core/automix/analysis.ts`, `beats.ts`, `grid.ts`,
// `structure.ts`, `key.ts`) and the small pure helpers every planning module reads. The analyzers that produce these
// values live next to this file (AutoMixAnalysis, AutoMixBeats, AutoMixGrid, AutoMixStructure, AutoMixChroma,
// AutoMixKey); the planners (plan, mixPlan, styles, djPlan, tricks, ...) only read them.
//
// JSON field names are those of Spotifrog's `track_analysis.data` (the stats SQL reads `$.loudnessLufs`,
// `$.introEnergy` and `$.outroEnergy`, so they are a contract). `null` values of the TS types are Swift optionals and are
// written as `null` (not omitted) so the JSON stays identical.

/// JS number helpers that keep the TS results bit for bit (see dossier §8.2).
enum JSMath {
    /// `Math.round`: halves go toward +∞ (−0.5 → −0, 2.5 → 3).
    static func round(_ x: Double) -> Double { (x + 0.5).rounded(.down) }
    /// `Math.fround`: nearest Float32 value.
    static func fround(_ x: Double) -> Double { Double(Float(x)) }
}

/// Beat grid of one region of a track (SF `BeatGrid`, beats.ts).
public struct BeatGrid: Codable, Equatable, Sendable {
    public var bpm: Double
    /// Time (s) of a downbeat: beat n (`AutoMixBeats.beatTimeAt`) is a downbeat when n % 4 == 0.
    public var downbeatSec: Double
    /// Reliability 0...1.
    public var confidence: Double
    /// Region (s) the grid was estimated on.
    public var fromSec: Double
    public var toSec: Double

    public init(bpm: Double, downbeatSec: Double, confidence: Double, fromSec: Double, toSec: Double) {
        self.bpm = bpm; self.downbeatSec = downbeatSec; self.confidence = confidence; self.fromSec = fromSec; self.toSec = toSec
    }
}

/// Rhythm at the edges of a track (SF `RhythmAnalysis`, beats.ts).
public struct RhythmAnalysis: Codable, Equatable, Sendable {
    /// Grid of [startSec, startSec + 90]; nil without onsets or tempo.
    public var intro: BeatGrid?
    /// Grid of [endSec - 90, endSec]; nil as above.
    public var outro: BeatGrid?
    /// Phrase starts (s): downbeats every 8 bars inside the region, ascending.
    public var introPhrases: [Double]
    public var outroPhrases: [Double]

    public init(intro: BeatGrid?, outro: BeatGrid?, introPhrases: [Double], outroPhrases: [Double]) {
        self.intro = intro; self.outro = outro; self.introPhrases = introPhrases; self.outroPhrases = outroPhrases
    }

    private enum CodingKeys: String, CodingKey { case intro, outro, introPhrases, outroPhrases }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(intro, forKey: .intro)   // null when missing, as in SF
        try c.encode(outro, forKey: .outro)
        try c.encode(introPhrases, forKey: .introPhrases)
        try c.encode(outroPhrases, forKey: .outroPhrases)
    }
}

/// Whole-track bar grid (SF `SongGrid`, grid.ts).
public struct SongGrid: Equatable, Sendable {
    /// Mean tempo (from the mean bar step).
    public var bpm: Double
    /// Mean of barConfidence.
    public var confidence: Double
    /// Bar starts (s, downbeats), strictly increasing.
    public var bars: [Double]
    /// Reliability 0...1 of each bar, same length as bars.
    public var barConfidence: [Double]

    public init(bpm: Double, confidence: Double, bars: [Double], barConfidence: [Double]) {
        self.bpm = bpm; self.confidence = confidence; self.bars = bars; self.barConfidence = barConfidence
    }
}

/// Section labels (SF `SectionLabel`; chorus = chorus/drop).
public enum SectionLabel: String, Codable, Sendable, CaseIterable { case intro, verse, chorus, `break`, outro }
/// Energy of a section (SF `EnergyLevel`).
public enum EnergyLevel: String, Codable, Sendable, CaseIterable { case low, mid, high }

/// A section of a track (SF `Section`, structure.ts; renamed: `Section` is SwiftUI's).
public struct StructureSection: Codable, Equatable, Sendable {
    /// Index in bars of the section's first bar.
    public var startBar: Int
    public var label: SectionLabel
    public var energy: EnergyLevel
    /// Onset density 0...1 (mean percentile in the track).
    public var density: Double

    public init(startBar: Int, label: SectionLabel, energy: EnergyLevel, density: Double) {
        self.startBar = startBar; self.label = label; self.energy = energy; self.density = density
    }
}

/// Key mode (SF `KeyEstimate.mode`).
public enum KeyMode: String, Codable, Sendable { case major, minor }

/// Estimated key (SF `KeyEstimate`, key.ts).
public struct KeyEstimate: Codable, Equatable, Sendable {
    /// 0...11, 0 = C.
    public var tonic: Int
    public var mode: KeyMode
    /// 0...1.
    public var confidence: Double

    public init(tonic: Int, mode: KeyMode, confidence: Double) {
        self.tonic = tonic; self.mode = mode; self.confidence = confidence
    }
}

/// Structure of a track (SF `TrackStructure`, structure.ts; analysis v3).
public struct TrackStructure: Codable, Equatable, Sendable {
    /// Of the whole-track grid; nil without a grid.
    public var bpm: Double?
    /// Mean reliability of the grid; 0 without a grid.
    public var gridConfidence: Double
    /// Bar starts (s), strictly increasing; without a grid, blocks of `pseudoBarSec`.
    public var bars: [Double]
    /// 0...1 per bar; 0 without a grid.
    public var barConfidence: [Double]
    /// 0...1, percentile of the bar's level in the track.
    public var barEnergy: [Double]
    /// 0...1, estimate of a voice/melody in the foreground.
    public var barVocal: [Double]
    /// Indexes into bars, ascending, only on bars with barConfidence >= phraseMinConfidence.
    public var phrases: [Int]
    /// Ascending startBar, the first 0.
    public var sections: [StructureSection]
    public var key: KeyEstimate?

    public init(bpm: Double?, gridConfidence: Double, bars: [Double], barConfidence: [Double], barEnergy: [Double],
                barVocal: [Double], phrases: [Int], sections: [StructureSection], key: KeyEstimate?) {
        self.bpm = bpm; self.gridConfidence = gridConfidence; self.bars = bars; self.barConfidence = barConfidence
        self.barEnergy = barEnergy; self.barVocal = barVocal; self.phrases = phrases; self.sections = sections; self.key = key
    }

    private enum CodingKeys: String, CodingKey { case bpm, gridConfidence, bars, barConfidence, barEnergy, barVocal, phrases, sections, key }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bpm, forKey: .bpm)   // null when missing, as in SF
        try c.encode(gridConfidence, forKey: .gridConfidence)
        try c.encode(bars, forKey: .bars)
        try c.encode(barConfidence, forKey: .barConfidence)
        try c.encode(barEnergy, forKey: .barEnergy)
        try c.encode(barVocal, forKey: .barVocal)
        try c.encode(phrases, forKey: .phrases)
        try c.encode(sections, forKey: .sections)
        try c.encode(key, forKey: .key)
    }
}

/// Outro shape (SF `TrackAnalysis.outroShape`).
public enum OutroShape: String, Codable, Sendable { case cut, fade }

/// Analysis of a track (SF `TrackAnalysis`, analysis.ts).
public struct TrackAnalysis: Codable, Equatable, Sendable {
    /// 1: phase-5 analysis read from the cache (no rhythm); 2: with `rhythm`; 3: with `rhythm` and `structure`.
    public var version: Int
    /// Integrated loudness (LUFS), absolute and relative gating; -70 if the whole track is below the absolute gate.
    public var loudnessLufs: Double
    /// Sample peak (0...1+, max absolute value), not true peak.
    public var peak: Double
    /// Effective start (s): first instant above the silence threshold.
    public var startSec: Double
    /// Effective end (s): last instant above the silence threshold.
    public var endSec: Double
    /// Linear RMS (0...1) of the first 5 s after startSec.
    public var introEnergy: Double
    /// Linear RMS (0...1) of the last 5 s before endSec.
    public var outroEnergy: Double
    public var outroShape: OutroShape
    /// Rhythm at the edges (v2 and v3); missing in a v1 read from the cache.
    public var rhythm: RhythmAnalysis?
    /// Structure (v3); missing in a v1 or v2 read from the cache.
    public var structure: TrackStructure?

    public init(version: Int, loudnessLufs: Double, peak: Double, startSec: Double, endSec: Double, introEnergy: Double,
                outroEnergy: Double, outroShape: OutroShape, rhythm: RhythmAnalysis? = nil, structure: TrackStructure? = nil) {
        self.version = version; self.loudnessLufs = loudnessLufs; self.peak = peak; self.startSec = startSec
        self.endSec = endSec; self.introEnergy = introEnergy; self.outroEnergy = outroEnergy; self.outroShape = outroShape
        self.rhythm = rhythm; self.structure = structure
    }

    /// SF `hasRhythm`: v2 or v3 (the DJ needs it).
    public var hasRhythm: Bool { rhythm != nil }
    /// SF `hasStructure`: full analysis for Safe/Full AutoMix (v3: rhythm and structure).
    public var hasStructure: Bool { rhythm != nil && structure != nil }
}

/// SF `hasRhythm(a)` on an optional analysis.
public func hasRhythm(_ a: TrackAnalysis?) -> Bool { a?.hasRhythm ?? false }
/// SF `hasStructure(a)` on an optional analysis.
public func hasStructure(_ a: TrackAnalysis?) -> Bool { a?.hasStructure ?? false }

// MARK: - shared constants and helpers (beats.ts, structure.ts, key.ts)

/// Beats (SF beats.ts): constants and helpers the planners read. The analyzer is in an extension.
public enum AutoMixBeats {
    public static let minBpm: Double = 60
    public static let maxBpm: Double = 200
    public static let beatsPerBar = 4
    public static let phraseBars = 8
    /// Length (s) of the start and end regions the edge grids are estimated on.
    public static let rhythmRegionSec: Double = 90
    /// Reliability above which the DJ uses a grid.
    public static let reliableConfidence: Double = 0.7

    /// Time (s) of beat n of the grid (n = 0: downbeatSec; negative n too).
    public static func beatTimeAt(_ grid: BeatGrid, _ n: Double) -> Double {
        grid.downbeatSec + (n * 60) / grid.bpm
    }
}

/// Structure (SF structure.ts): constants and helpers the planners read. The analyzer is in an extension.
public enum AutoMixStructure {
    /// Pseudo bar (s) without a grid.
    public static let pseudoBarSec: Double = 2
    /// Minimum bar reliability for a phrase start.
    public static let phraseMinConfidence: Double = 0.5

    /// Structure without grid or useful sections: bars of `pseudoBarSec`, neutral values, one 'verse' section.
    public static func emptyStructure(startSec: Double, endSec: Double) -> TrackStructure {
        let bars = pseudoBars(startSec: startSec, endSec: endSec)
        return TrackStructure(bpm: nil, gridConfidence: 0, bars: bars, barConfidence: bars.map { _ in 0 },
                              barEnergy: bars.map { _ in 0.5 }, barVocal: bars.map { _ in 0.5 }, phrases: [],
                              sections: [StructureSection(startBar: 0, label: .verse, energy: .mid, density: 0.5)], key: nil)
    }

    /// Starts (s, to the ms) of the pseudo bars: from startSec every `pseudoBarSec` before endSec, at least one.
    static func pseudoBars(startSec: Double, endSec: Double) -> [Double] {
        let count = max(1, Int(((endSec - startSec) / pseudoBarSec - 1e-9).rounded(.up)))
        return (0..<count).map { round3(startSec + Double($0) * pseudoBarSec) }
    }

    static func round3(_ x: Double) -> Double { JSMath.round(x * 1000) / 1000 }
    static func round2(_ x: Double) -> Double { JSMath.round(max(0, min(1, x)) * 100) / 100 }

    /// Index of the bar containing `sec` (the last bar runs to the end); -1 before the first.
    public static func barAt(_ s: TrackStructure, _ sec: Double) -> Int {
        let bars = s.bars
        guard let first = bars.first, sec >= first else { return -1 }
        var lo = 0
        var hi = bars.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) >> 1
            if bars[mid] <= sec { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Local tempo: 4 × 60 / mean bar step of bars fromBar...fromBar + count (clamped, at least one step); nil without
    /// a grid.
    public static func localBpm(_ s: TrackStructure, _ fromBar: Int, _ count: Int) -> Double? {
        guard let bpm = s.bpm else { return nil }
        let n = s.bars.count
        if n < 2 { return bpm }
        var a = max(0, min(n - 1, fromBar))
        var b = max(0, min(n - 1, fromBar + count))
        if b <= a {
            // no step in the range (at the last bar, or count <= 0): the bar's own step
            b = min(n - 1, a + 1)
            a = b - 1
        }
        return (Double(AutoMixBeats.beatsPerBar) * 60 * Double(b - a)) / (s.bars[b] - s.bars[a])
    }

    /// Mean of values[fromBar ..< fromBar + count] (clamped to the array); 0 for an empty range.
    public static func meanOf(_ values: [Double], _ fromBar: Int, _ count: Int) -> Double {
        let a = max(0, fromBar)
        let b = min(values.count, fromBar + count)
        if b <= a { return 0 }
        var sum = 0.0
        for i in a..<b { sum += values[i] }
        return sum / Double(b - a)
    }

    /// Section containing bar `bar` (before the first bar: the first section).
    public static func sectionOf(_ s: TrackStructure, _ bar: Int) -> StructureSection {
        var found = s.sections[0]
        for sec in s.sections {
            if sec.startBar <= bar { found = sec } else { break }
        }
        return found
    }

    /// Validation for the cache (SF `isStructure`): lengths, orders and ranges.
    public static func isStructure(_ s: TrackStructure) -> Bool {
        let unit: (Double) -> Bool = { $0 >= 0 && $0 <= 1 }
        if let bpm = s.bpm, !(bpm > 0 && bpm.isFinite) { return false }
        if !unit(s.gridConfidence) { return false }
        let bars = s.bars
        if bars.isEmpty { return false }
        for i in bars.indices {
            if !bars[i].isFinite { return false }
            if i > 0 && !(bars[i] > bars[i - 1]) { return false }
        }
        let n = bars.count
        for arr in [s.barConfidence, s.barEnergy, s.barVocal] where arr.count != n || !arr.allSatisfy(unit) { return false }
        for (i, p) in s.phrases.enumerated() {
            if p < 0 || p >= n || s.barConfidence[p] < phraseMinConfidence { return false }
            if i > 0 && !(p > s.phrases[i - 1]) { return false }
        }
        if s.sections.isEmpty { return false }
        for (i, sec) in s.sections.enumerated() {
            if sec.startBar < 0 || sec.startBar >= n { return false }
            if i == 0 ? sec.startBar != 0 : !(sec.startBar > s.sections[i - 1].startBar) { return false }
            if !unit(sec.density) { return false }
        }
        if let k = s.key {
            if k.tonic < 0 || k.tonic > 11 || !unit(k.confidence) { return false }
        }
        return true
    }
}

/// Compatibility of two keys on the Camelot wheel (SF `KeyCompatibility`).
public enum KeyCompatibility: String, Sendable { case same, adjacent, relative, clash, unknown }

/// Keys (SF key.ts): Camelot wheel and compatibility. `estimateKey` is in an extension (needs the chromagram).
public enum AutoMixKey {
    /// Below: unknown key.
    public static let keyMinConfidence: Double = 0.25
    /// Score gap worth confidence 1 = 1 / keyConfidenceGain.
    public static let keyConfidenceGain: Double = 5

    /// Camelot cell: C major 8B, A minor 8A; a fifth up = number + 1.
    public static func camelotOf(tonic: Int, mode: KeyMode) -> (number: Int, letter: Character) {
        // minors sit with their relative major (tonic + 3)
        let major = mode == .major ? tonic : (tonic + 3) % 12
        return (((major * 7 + 7) % 12) + 1, mode == .major ? "B" : "A")
    }

    public static func keyCompatibility(_ a: KeyEstimate?, _ b: KeyEstimate?) -> KeyCompatibility {
        guard let a, let b, a.confidence >= keyMinConfidence, b.confidence >= keyMinConfidence else { return .unknown }
        let ca = camelotOf(tonic: a.tonic, mode: a.mode)
        let cb = camelotOf(tonic: b.tonic, mode: b.mode)
        if ca.letter == cb.letter {
            if ca.number == cb.number { return .same }
            let step = (cb.number - ca.number + 12) % 12
            return step == 1 || step == 11 ? .adjacent : .clash
        }
        return ca.number == cb.number ? .relative : .clash
    }
}
