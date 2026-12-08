import Foundation
@testable import NowfrogCore

/// Synthetic v3 analyses for the smart AutoMix tests (SF `testAnalyses.ts`): structure and edge rhythm built by hand,
/// without audio.
/// - Regular bars from the effective start (step 4 × 60 / bpm; without a grid pseudoBarSec), all with the same
///   reliability; phrases every 8 bars from the first and at section starts (only if the reliability reaches
///   phraseMinConfidence, as in structure.ts).
/// - Given sections (bars, label, energy, vocal) or, without, one verse over the whole track; energy and vocal of each
///   bar are those of its section.
/// - Edge rhythm consistent with the same bars.
enum TestAnalyses {
    struct SectionSpec {
        var bars: Int
        var label: SectionLabel
        var energy: EnergyLevel
        var vocal: Double?
        init(bars: Int, label: SectionLabel, energy: EnergyLevel, vocal: Double? = nil) {
            self.bars = bars; self.label = label; self.energy = energy; self.vocal = vocal
        }
    }

    static let defaultKey = KeyEstimate(tonic: 9, mode: .minor, confidence: 0.8)

    struct Options {
        /// Default 120.
        var bpm: Double?
        /// Effective start (s), also the start of the first bar; default 0.
        var startSec: Double?
        /// Effective end (s); default: the end of the last bar of the given sections, or 200 without sections.
        var endSec: Double?
        /// barConfidence of all the bars and reliability of the edge grids; default 0.95.
        var confidence: Double?
        /// In order; without, one verse ('verse', 'mid') to the end.
        var sections: [SectionSpec]?
        /// Default A minor (8A) with reliability 0.8; nil = unknown key (SF `null`).
        var key: KeyEstimate? = TestAnalyses.defaultKey
        /// Default 'cut'.
        var outroShape: OutroShape?
        /// Without a grid: bars of pseudoBarSec, reliability 0, no phrases, bpm nil, no edge rhythm.
        var noGrid = false

        init(bpm: Double? = nil, startSec: Double? = nil, endSec: Double? = nil, confidence: Double? = nil,
             sections: [SectionSpec]? = nil, key: KeyEstimate? = TestAnalyses.defaultKey, outroShape: OutroShape? = nil,
             noGrid: Bool = false) {
            self.bpm = bpm; self.startSec = startSec; self.endSec = endSec; self.confidence = confidence
            self.sections = sections; self.key = key; self.outroShape = outroShape; self.noGrid = noGrid
        }
    }

    private static func energyOf(_ e: EnergyLevel) -> Double {
        switch e { case .low: 0.2; case .mid: 0.5; case .high: 0.85 }
    }

    private static func densityOf(_ e: EnergyLevel) -> Double {
        switch e { case .low: 0.3; case .mid: 0.5; case .high: 0.8 }
    }

    private static func vocalOf(_ l: SectionLabel) -> Double {
        switch l { case .intro: 0.1; case .verse: 0.6; case .chorus: 0.8; case .break: 0.1; case .outro: 0.1 }
    }

    /// Regular bars, phrases and sections from the options.
    static func testStructure(_ o: Options = Options()) -> TrackStructure { testSong(o).structure }

    private static func testSong(_ o: Options) -> (structure: TrackStructure, endSec: Double) {
        let bpm = o.bpm ?? 120
        let startSec = o.startSec ?? 0
        let confidence = o.noGrid ? 0 : o.confidence ?? 0.95
        let barSec = o.noGrid ? AutoMixStructure.pseudoBarSec : (4 * 60) / bpm
        let given = o.sections
        let count = given.map { $0.reduce(0) { $0 + $1.bars } }
            ?? max(1, Int((((o.endSec ?? 200) - startSec) / barSec + 1e-9).rounded(.down)))
        let endSec = o.endSec ?? startSec + Double(count) * barSec
        let layout = given ?? [SectionSpec(bars: count, label: .verse, energy: .mid)]

        var bars: [Double] = []
        for k in 0..<count { bars.append(startSec + Double(k) * barSec) }
        precondition(bars[count - 1] < endSec, "fixture: \(count) bars do not fit in \(startSec)..\(endSec)")

        var barEnergy: [Double] = []
        var barVocal: [Double] = []
        var sections: [StructureSection] = []
        for s in layout {
            precondition(s.bars > 0, "fixture: empty section")
            sections.append(StructureSection(startBar: barEnergy.count, label: s.label, energy: s.energy, density: densityOf(s.energy)))
            for _ in 0..<s.bars {
                barEnergy.append(energyOf(s.energy))
                barVocal.append(s.vocal ?? vocalOf(s.label))
            }
        }

        var phrases: [Int] = []
        if confidence >= AutoMixStructure.phraseMinConfidence {
            for k in 0..<count where k % AutoMixBeats.phraseBars == 0 || sections.contains(where: { $0.startBar == k }) {
                phrases.append(k)
            }
        }

        let structure = TrackStructure(bpm: o.noGrid ? nil : bpm, gridConfidence: confidence, bars: bars,
                                       barConfidence: bars.map { _ in confidence }, barEnergy: barEnergy, barVocal: barVocal,
                                       phrases: phrases, sections: sections, key: o.key)
        return (structure, endSec)
    }

    /// v3 analysis with the structure of testStructure and the edge rhythm from the same bars.
    static func smartAnalysis(_ o: Options = Options()) -> TrackAnalysis {
        let (structure, endSec) = testSong(o)
        let bars = structure.bars
        let startSec = bars[0]
        let outroShape = o.outroShape ?? .cut
        let confidence = structure.gridConfidence
        let introTo = min(endSec, startSec + AutoMixBeats.rhythmRegionSec)
        let outroFrom = max(startSec, endSec - AutoMixBeats.rhythmRegionSec)
        /// Bars every 8 (from the first) inside [from, to].
        func phraseTimes(_ from: Double, _ to: Double) -> [Double] {
            bars.enumerated().filter { k, t in k % AutoMixBeats.phraseBars == 0 && t >= from - 1e-9 && t <= to + 1e-9 }.map(\.element)
        }
        func grid(_ downbeatSec: Double, _ fromSec: Double, _ toSec: Double) -> BeatGrid? {
            structure.bpm.map { BeatGrid(bpm: $0, downbeatSec: downbeatSec, confidence: confidence, fromSec: fromSec, toSec: toSec) }
        }
        let outroDownbeat = bars.first { $0 >= outroFrom - 1e-9 } ?? startSec
        let firstEnergy = structure.sections[0].energy
        let lastEnergy = structure.sections[structure.sections.count - 1].energy
        let noBpm = structure.bpm == nil

        return TrackAnalysis(
            version: 3, loudnessLufs: -14, peak: 0.5, startSec: startSec, endSec: endSec,
            introEnergy: firstEnergy == .low ? 0.1 : 0.5,
            outroEnergy: outroShape == .fade ? 0.01 : lastEnergy == .low ? 0.1 : 0.5,
            outroShape: outroShape,
            rhythm: RhythmAnalysis(intro: grid(startSec, startSec, introTo), outro: grid(outroDownbeat, outroFrom, endSec),
                                   introPhrases: noBpm ? [] : phraseTimes(startSec, introTo),
                                   outroPhrases: noBpm ? [] : phraseTimes(outroFrom, endSec)),
            structure: structure)
    }
}
