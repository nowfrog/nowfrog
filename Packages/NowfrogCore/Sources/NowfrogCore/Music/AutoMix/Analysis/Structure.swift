import Foundation

// Track structure for AutoMix (analysis v3, SF src/core/automix/structure.ts, the analyzer part; the shared helpers
// barAt/localBpm/meanOf/sectionOf/isStructure/emptyStructure are in AnalysisTypes.swift): per bar energy, voice and
// grid confidence; phrases and sections (intro, verse, chorus/drop, break, outro) over the whole track. Works on what
// the analysis already has: per-window band energies (AutoMixBeats), the whole-track grid (AutoMixGrid), the
// chromagram (AutoMixChroma) and the key (AutoMixKey). SF runs it step-wise (structureSteps); here in one go.
//
// - Bars: the grid's; without a grid blocks of pseudoBarSec from the effective start (confidence 0).
// - Per bar (10 ms windows inside the bar, in chunks of 15 s): level (dB) of low, mid and high; total energy; mid
//   "movement" = mean of the positive rises of midDb between windows (clamped to maxRiseDb); activity = mean of the
//   three-band onset curve.
// - barEnergy: percentile of the bar's total energy in the track.
// - barVocal: the maximum of a spectral clue and a movement clue (see vocalOf).
// - Phrases: per run of reliable bars the shift 0...7 maximizing the level changes on bars every 8.
// - Sections: Foote novelty on the cosine similarity of per-bar vectors [three levels, voice, bar chroma]; peaks
//   >= noveltyMin snapped to the nearest phrase (or a 4-bar boundary) and kept at least sectionMinBars apart.
// - Labels from position and energy terciles; numbers rounded (times to the ms, 0...1 values to the cent, bpm to 2
//   decimals).

extension AutoMixStructure {
    /// Novelty: bars before and after the boundary; sections at least; minimum peak.
    public static let noveltyKernelBars = 8
    public static let sectionMinBars = 8
    public static let noveltyMin = 0.3
    /// Voice: dB the mids must exceed the mean of lows and highs by.
    public static let vocalMidOffsetDb: Double = 6
    /// Voice: lows and highs count at most this many dB below their typical level in the track.
    public static let vocalRangeDb: Double = 12
    /// Voice: dB per unit of the spectral logistic.
    public static let vocalScaleDb: Double = 3
    /// Voice: weight of the z-score of the mid movement in its logistic.
    public static let vocalMovementGain = 1.5
    /// Voice: the movement is averaged over bars i - vocalSmoothBars ... i + vocalSmoothBars.
    public static let vocalSmoothBars = 1

    /// Input of the structure analysis (SF `StructureInput`).
    struct StructureInput: Sendable {
        var bands: AutoMixBeats.BandEnergies
        var grid: SongGrid?
        var chroma: AutoMixChroma.ChromaFrames
        var key: KeyEstimate?
        /// Effective bounds of the track (s), as in TrackAnalysis.
        var startSec: Double
        var endSec: Double
    }

    /// Windows per chunk in the per-bar measures (15 s).
    private static let framesPerStep = 15 * AutoMixBeats.framesPerSec
    private static let snapPhraseBars = 2
    private static let snapGridBars = 4
    private static let introMaxBars = 32
    private static let movementStdFloor = 0.05
    private static let levelStdFloorDb: Double = 1
    private static let vocalStdFloor = 0.05
    private static let chromaStdFloor = 0.02
    /// Weight of each chroma class in the bar vector: the block of 12 is worth one component.
    private static let chromaWeight = (1.0 / 12).squareRoot()
    /// Components of a bar vector: three levels, voice, 12 classes.
    private static let dims = 16

    /// Structure of the track. Invalid bounds: error.
    static func buildStructure(_ input: StructureInput) throws -> TrackStructure {
        let startSec = input.startSec, endSec = input.endSec
        if !startSec.isFinite || !endSec.isFinite || endSec < startSec {
            throw AutoMixAnalysisError("invalid bounds: \(startSec)..\(endSec)")
        }
        let g: SongGrid? = input.grid.flatMap { $0.bars.isEmpty ? nil : $0 }
        let barStarts = g?.bars ?? pseudoBars(startSec: startSec, endSec: endSec)
        let n = barStarts.count
        let barConfidence = g.map { $0.barConfidence.map(round2) } ?? barStarts.map { _ in 0 }

        let m = measures(input.bands, barStarts, endSec)
        let chromaBars = (0..<n).map { i in
            AutoMixChroma.chromaOver(input.chroma, barStarts[i], i + 1 < n ? barStarts[i + 1] : endSec)
        }
        let barEnergy = percentiles(m.total).map(round2)
        let barVocal = vocalOf(m).map(round2)
        var phrases = phrasesOf(m, barConfidence)
        let unitVectors = barVectors(m, barVocal, chromaBars)
        let novelty = noveltyOf(unitVectors, n)
        let starts = sectionStarts(novelty, &phrases, barConfidence, n)
        let activity = percentiles(m.onset)
        let sections = labelled(starts, barEnergy, activity, n)

        return TrackStructure(
            bpm: g.map { JSMath.round($0.bpm * 100) / 100 },
            gridConfidence: g.map { round2($0.confidence) } ?? 0,
            bars: barStarts.map(round3),
            barConfidence: barConfidence,
            barEnergy: barEnergy,
            barVocal: barVocal,
            phrases: phrases,
            sections: sections,
            key: input.key.map { KeyEstimate(tonic: $0.tonic, mode: $0.mode, confidence: round2($0.confidence)) })
    }

    /// Per-bar measures from the 10 ms windows.
    private struct BarMeasures {
        var lowDb: [Double]
        var midDb: [Double]
        var highDb: [Double]
        /// Mean total energy (sum of the three bands).
        var total: [Double]
        /// Mean of the positive rises of midDb between windows (clamped to maxRiseDb).
        var movement: [Double]
        /// Mean of the three-band onset curve.
        var onset: [Double]
    }

    /// Per-bar measures: windows [bar start, next bar start) (the last up to endSec), in chunks of framesPerStep
    /// windows. Windows before the first bar (upbeat) do not count.
    private static func measures(_ bands: AutoMixBeats.BandEnergies, _ bars: [Double], _ endSec: Double) -> BarMeasures {
        let n = bars.count
        let count = bands.count
        let fps = Double(AutoMixBeats.framesPerSec)
        let frameOf = { (sec: Double) in max(0, min(count, Int(JSMath.round(sec * fps)))) }
        var edges = [Int](repeating: 0, count: n + 1)
        for i in 0...n { edges[i] = max(i > 0 ? edges[i - 1] : 0, frameOf(i < n ? bars[i] : endSec)) }
        var lowSum = [Double](repeating: 0, count: n)
        var midSum = [Double](repeating: 0, count: n)
        var highSum = [Double](repeating: 0, count: n)
        var riseSum = [Double](repeating: 0, count: n)
        var onsetSum = [Double](repeating: 0, count: n)
        let low = bands.low, mid = bands.mid, high = bands.high
        let last = edges[n]
        var bar = 0
        var c0 = edges[0]
        while c0 < last {
            let c1 = min(last, c0 + framesPerStep)
            // one more window before the chunk for the rise of its first
            let e0 = c0 > 0 ? c0 - 1 : 0
            let curves = AutoMixBeats.onsetCurves(bands, e0, c1, true)
            let midDb = curves.midDb, onset = curves.onset
            for w in c0..<c1 {
                while w >= edges[bar + 1] { bar += 1 }
                lowSum[bar] += low[w]
                midSum[bar] += mid[w]
                highSum[bar] += high[w]
                onsetSum[bar] += onset[w - e0]
                if w > e0 {
                    let d = midDb[w - e0] - midDb[w - e0 - 1]
                    if d > 0 { riseSum[bar] += d < AutoMixBeats.maxRiseDb ? d : AutoMixBeats.maxRiseDb }
                }
            }
            c0 += framesPerStep
        }
        var out = BarMeasures(lowDb: [], midDb: [], highDb: [], total: [], movement: [], onset: [])
        for i in 0..<n {
            let frames = edges[i + 1] - edges[i]
            let k = frames > 0 ? 1 / Double(frames) : 0
            out.lowDb.append(AutoMixBeats.toDb(lowSum[i] * k, bands.lowFloor))
            out.midDb.append(AutoMixBeats.toDb(midSum[i] * k, bands.midFloor))
            out.highDb.append(AutoMixBeats.toDb(highSum[i] * k, bands.highFloor))
            out.total.append((lowSum[i] + midSum[i] + highSum[i]) * k)
            out.movement.append(riseSum[i] * k)
            out.onset.append(onsetSum[i] * k)
        }
        return out
    }

    /// Stable ascending order of the indexes by value, as JS Array.prototype.sort with `(p, q) => v[p] - v[q]`.
    private static func stableOrder(_ values: [Double]) -> [Int] {
        values.indices.sorted { values[$0] < values[$1] || (values[$0] == values[$1] && $0 < $1) }
    }

    /// Percentile of each value (0 the minimum, 1 the maximum; ties get the mean rank; 0.5 if only one).
    private static func percentiles(_ values: [Double]) -> [Double] {
        let n = values.count
        if n == 1 { return [0.5] }
        let order = stableOrder(values)
        var out = [Double](repeating: 0, count: n)
        var a = 0
        while a < n {
            var b = a + 1
            while b < n && values[order[b]] == values[order[a]] { b += 1 }
            let rank = Double(a + b - 1) / 2 / Double(n - 1)
            for k in a..<b { out[order[k]] = rank }
            a = b
        }
        return out
    }

    private static func median(_ values: [Double]) -> Double { values.sorted()[values.count >> 1] }

    private static func logistic(_ x: Double) -> Double { 1 / (1 + exp(-x)) }

    /// Voice estimate per bar: the maximum of the spectral clue and the movement clue.
    private static func vocalOf(_ m: BarMeasures) -> [Double] {
        let n = m.midDb.count
        let lowFloor = median(m.lowDb) - vocalRangeDb
        let highFloor = median(m.highDb) - vocalRangeDb
        var moving = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let a = max(0, i - vocalSmoothBars)
            let b = min(n, i + vocalSmoothBars + 1)
            for j in a..<b { moving[i] += m.movement[j] }
            moving[i] /= Double(b - a)
        }
        var sum = 0.0, sq = 0.0
        for i in 0..<n {
            sum += moving[i]
            sq += moving[i] * moving[i]
        }
        let mean = sum / Double(n)
        let std = max(movementStdFloor, max(0, sq / Double(n) - mean * mean).squareRoot())
        var out: [Double] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let others = (max(m.lowDb[i], lowFloor) + max(m.highDb[i], highFloor)) / 2
            let spectrum = logistic((m.midDb[i] - others - vocalMidOffsetDb) / vocalScaleDb)
            let movement = logistic((vocalMovementGain * (moving[i] - mean)) / std)
            out.append(max(spectrum, movement))
        }
        return out
    }

    /// Phrases: per run of consecutive reliable bars, the shift with the largest sum of level changes; on a tie the
    /// run start's.
    private static func phrasesOf(_ m: BarMeasures, _ confidence: [Double]) -> [Int] {
        let n = confidence.count
        let pb = AutoMixBeats.phraseBars
        var change = [Double](repeating: 0, count: n)
        if n > 1 {
            for k in 1..<n {
                change[k] = abs(m.lowDb[k] - m.lowDb[k - 1]) + abs(m.midDb[k] - m.midDb[k - 1]) +
                    abs(m.highDb[k] - m.highDb[k - 1])
            }
        }
        var phrases: [Int] = []
        var scores = [Double](repeating: 0, count: pb)
        var a = 0
        while a < n {
            if confidence[a] < phraseMinConfidence {
                a += 1
                continue
            }
            var b = a
            while b < n && confidence[b] >= phraseMinConfidence { b += 1 }
            for j in 0..<pb { scores[j] = 0 }
            for k in a..<b { scores[k % pb] += change[k] }
            var best = a % pb
            for j in 1..<pb {
                let s = (a + j) % pb
                if scores[s] > scores[best] { best = s }
            }
            var k = a + ((best - (a % pb) + pb) % pb)
            while k < b {
                phrases.append(k)
                k += pb
            }
            a = b
        }
        return phrases
    }

    /// Unit-norm per-bar vectors (zero if null): [three levels, voice, 12 classes] as z-scores in the track. Rows of
    /// `dims` values.
    private static func barVectors(_ m: BarMeasures, _ vocal: [Double], _ chroma: [[Double]]) -> [Double] {
        let n = vocal.count
        var v = [Double](repeating: 0, count: n * dims)
        for i in 0..<n {
            let row = i * dims
            v[row] = m.lowDb[i]
            v[row + 1] = m.midDb[i]
            v[row + 2] = m.highDb[i]
            v[row + 3] = vocal[i]
            for p in 0..<12 { v[row + 4 + p] = chroma[i][p] }
        }
        for d in 0..<dims {
            var sum = 0.0, sq = 0.0
            for i in 0..<n {
                let x = v[i * dims + d]
                sum += x
                sq += x * x
            }
            let mean = sum / Double(n)
            let floor = d < 3 ? levelStdFloorDb : d == 3 ? vocalStdFloor : chromaStdFloor
            let scale = (d < 4 ? 1 : chromaWeight) / max(floor, max(0, sq / Double(n) - mean * mean).squareRoot())
            for i in 0..<n { v[i * dims + d] = (v[i * dims + d] - mean) * scale }
        }
        for i in 0..<n {
            var norm = 0.0
            for d in 0..<dims { norm += v[i * dims + d] * v[i * dims + d] }
            let k = norm > 0 ? 1 / norm.squareRoot() : 0
            for d in 0..<dims { v[i * dims + d] *= k }
        }
        return v
    }

    /// Foote novelty before each bar i (1...n-1): blocks A = [i - K, i) and B = [i, i + K) (clamped),
    /// (mean similarity of the pairs inside A and inside B - that of the pairs across) / 2.
    private static func noveltyOf(_ us: [Double], _ n: Int) -> [Double] {
        let K = noveltyKernelBars
        var out = [Double](repeating: 0, count: n)
        if n < 2 { return out }
        us.withUnsafeBufferPointer { u in
            let dims = self.dims
            func sim(_ x: Int, _ y: Int) -> Double {
                var s = 0.0
                var a = x * dims, b = y * dims
                for _ in 0..<dims {
                    s += u[a] * u[b]
                    a += 1
                    b += 1
                }
                return s
            }
            for i in 1..<n {
                let a0 = max(0, i - K)
                let b1 = min(n, i + K)
                var within = 0.0, withinCount = 0, across = 0.0, acrossCount = 0
                for x in a0..<b1 {
                    var y = x + 1
                    while y < b1 {
                        let s = sim(x, y)
                        if x < i && y >= i {
                            across += s
                            acrossCount += 1
                        } else {
                            within += s
                            withinCount += 1
                        }
                        y += 1
                    }
                }
                if withinCount > 0 && acrossCount > 0 {
                    out[i] = (within / Double(withinCount) - across / Double(acrossCount)) / 2
                }
            }
        }
        return out
    }

    /// Section starts (bar indexes, ascending, the first 0): novelty peaks >= noveltyMin from the strongest, snapped
    /// and kept if at least sectionMinBars from the others, the start and the end. A boundary snapped to 4 bars on a
    /// reliable bar is added to `phrases`.
    private static func sectionStarts(_ novelty: [Double], _ phrases: inout [Int], _ confidence: [Double], _ n: Int) -> [Int] {
        var peaks: [Int] = []
        if sectionMinBars <= n - sectionMinBars {
            for i in sectionMinBars...(n - sectionMinBars) {
                let v = novelty[i]
                if v >= noveltyMin && v >= novelty[i - 1] && (i + 1 >= n || v >= novelty[i + 1]) { peaks.append(i) }
            }
        }
        peaks.sort { p, q in
            let d = novelty[q] - novelty[p]
            return d != 0 ? d < 0 : p < q
        }
        var starts = [0]
        for peak in peaks {
            let j = snapTo(peak, phrases, n)
            if j < sectionMinBars || n - j < sectionMinBars { continue }
            if starts.contains(where: { abs($0 - j) < sectionMinBars }) { continue }
            starts.append(j)
            if confidence[j] >= phraseMinConfidence && !phrases.contains(j) {
                phrases.append(j)
                phrases.sort()
            }
        }
        return starts.sorted()
    }

    /// Snap of a boundary: the nearest phrase within ±snapPhraseBars (the first on a tie); otherwise the nearest
    /// multiple of snapGridBars bars counted from the last phrase before the boundary (or the first after, or 0).
    private static func snapTo(_ bar: Int, _ phrases: [Int], _ n: Int) -> Int {
        var best = -1
        for p in phrases where abs(p - bar) <= snapPhraseBars && (best < 0 || abs(p - bar) < abs(best - bar)) { best = p }
        if best >= 0 { return best }
        var ref = 0
        if let first = phrases.first {
            ref = first
            for p in phrases where p <= bar { ref = p }
        }
        let j = ref + snapGridBars * Int(JSMath.round(Double(bar - ref) / Double(snapGridBars)))
        return max(0, min(n - 1, j))
    }

    private static func energyRank(_ e: EnergyLevel) -> Int {
        switch e {
        case .low: 0
        case .mid: 1
        case .high: 2
        }
    }

    /// Energy, density and label of each section.
    private static func labelled(_ starts: [Int], _ energy: [Double], _ activity: [Double], _ n: Int) -> [StructureSection] {
        let k = starts.count
        let ends = starts.indices.map { j in j + 1 < k ? starts[j + 1] : n }
        let levels: [EnergyLevel] = starts.indices.map { j in
            let e = meanOf(energy, starts[j], ends[j] - starts[j])
            return e < 1.0 / 3 ? .low : e >= 2.0 / 3 ? .high : .mid
        }
        func labelOf(_ j: Int) -> SectionLabel {
            let level = levels[j]
            if k >= 2 && j == 0 && level != .high && ends[0] <= introMaxBars { return .intro }
            if k >= 2 && j == k - 1 && energyRank(level) <= energyRank(levels[j - 1]) { return .outro }
            if level == .high { return .chorus }
            let betweenHighs = j > 0 && j < k - 1 && levels[j - 1] == .high && levels[j + 1] == .high
            return level == .low && betweenHighs ? .break : .verse
        }
        return starts.indices.map { j in
            StructureSection(startBar: starts[j], label: labelOf(j), energy: levels[j],
                             density: round2(meanOf(activity, starts[j], ends[j] - starts[j])))
        }
    }

    // MARK: - cache JSON (SF isStructure on parsed JSON)

    /// Structure read from cache JSON (SF `parseStructure`): the shape checks of SF `isStructure` on the JSON value
    /// (types, integers, known labels and energies, `bpm` and `key` present, null allowed), then `isStructure`.
    static func parseStructure(_ v: AutoMixJSONValue) -> TrackStructure? {
        guard case .object(let o) = v else { return nil }
        let bpm: Double?
        switch o["bpm"] {
        case .null?: bpm = nil
        case .number(let x)?: bpm = x
        default: return nil
        }
        guard let gridConfidence = o["gridConfidence"]?.number,
              let bars = o["bars"]?.numbers,
              let barConfidence = o["barConfidence"]?.numbers,
              let barEnergy = o["barEnergy"]?.numbers,
              let barVocal = o["barVocal"]?.numbers,
              let phrases = o["phrases"]?.integers,
              case .array(let rawSections)? = o["sections"] else { return nil }
        var sections: [StructureSection] = []
        for raw in rawSections {
            guard case .object(let sec) = raw,
                  let startBar = sec["startBar"]?.integer,
                  case .string(let labelText)? = sec["label"], let label = SectionLabel(rawValue: labelText),
                  case .string(let energyText)? = sec["energy"], let energy = EnergyLevel(rawValue: energyText),
                  let density = sec["density"]?.number else { return nil }
            sections.append(StructureSection(startBar: startBar, label: label, energy: energy, density: density))
        }
        let key: KeyEstimate?
        switch o["key"] {
        case .null?: key = nil
        case .object(let k)?:
            guard let tonic = k["tonic"]?.integer,
                  case .string(let modeText)? = k["mode"], let mode = KeyMode(rawValue: modeText),
                  let confidence = k["confidence"]?.number else { return nil }
            key = KeyEstimate(tonic: tonic, mode: mode, confidence: confidence)
        default: return nil
        }
        let s = TrackStructure(bpm: bpm, gridConfidence: gridConfidence, bars: bars, barConfidence: barConfidence,
                               barEnergy: barEnergy, barVocal: barVocal, phrases: phrases, sections: sections, key: key)
        return isStructure(s) ? s : nil
    }

    /// parseStructure on JSON text.
    static func parseStructure(json: Data) -> TrackStructure? {
        guard let v = try? JSONDecoder().decode(AutoMixJSONValue.self, from: json) else { return nil }
        return parseStructure(v)
    }
}

/// A JSON value with JS-like types (number, string, boolean, null, array, object), for validating cache JSON
/// field by field as SF does on `JSON.parse` output.
enum AutoMixJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AutoMixJSONValue])
    case object([String: AutoMixJSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let x = try? c.decode(Double.self) { self = .number(x); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([AutoMixJSONValue].self) { self = .array(a); return }
        self = .object(try c.decode([String: AutoMixJSONValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let x): try c.encode(x)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// A finite number (SF `isNum`).
    var number: Double? {
        if case .number(let x) = self, x.isFinite { return x }
        return nil
    }

    /// An integer number (JS `Number.isInteger`) that fits an Int.
    var integer: Int? {
        guard let x = number, x == x.rounded(.towardZero) else { return nil }
        return Int(exactly: x)
    }

    /// An array of finite numbers.
    var numbers: [Double]? {
        guard case .array(let a) = self else { return nil }
        var out: [Double] = []
        out.reserveCapacity(a.count)
        for v in a {
            guard let x = v.number else { return nil }
            out.append(x)
        }
        return out
    }

    /// An array of integers.
    var integers: [Int]? {
        guard case .array(let a) = self else { return nil }
        var out: [Int] = []
        out.reserveCapacity(a.count)
        for v in a {
            guard let x = v.integer else { return nil }
            out.append(x)
        }
        return out
    }
}
