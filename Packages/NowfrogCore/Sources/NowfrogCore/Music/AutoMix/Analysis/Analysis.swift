import Foundation

// Analysis of a track for AutoMix (SF src/core/automix/analysis.ts): integrated loudness (EBU R128 / ITU-R BS.1770
// style), peak, effective start and end (past the silences), shape of the tail (cut or fade), energy of the start and
// the end. Streaming: takes the channels of the decoded buffer in blocks (push) and keeps only a few values per 50 ms
// window, never the samples. The sample rate is the caller's: the K filter is computed for it.
// Version 2: the same samples go to the rhythm analysis (AutoMixBeats), closed on the effective bounds; the result has
// `rhythm`. Version 3: the reduced signal of the beat analyzer also feeds the chromagram; at closing, after the edge
// rhythm, the whole-track grid, the key and the structure.
//
// The results are identical for any block size. SF closes step-wise (finishSteps, to yield on the JS thread); here
// `finish()` runs the whole closing in one go: call it from a background Task.

/// Streaming analyzer of one track (SF `TrackAnalyzer`). Not thread-safe: use it from one task.
public final class TrackAnalyzer {
    private let sampleRate: Double
    private let durationSec: Double
    private let s1: AutoMixAnalysis.Biquad
    private let s2: AutoMixAnalysis.Biquad
    private let beats: AutoMixBeats.BeatAnalyzer
    /// Chromagram on the reduced signal: created at the first chunk, which carries the reduced rate.
    private final class ChromaBox { var chroma: AutoMixChroma.ChromaAnalyzer? }
    private let chromaBox: ChromaBox

    private var l1a = 0.0, l1b = 0.0, l2a = 0.0, l2b = 0.0
    private var r1a = 0.0, r1b = 0.0, r2a = 0.0, r2b = 0.0
    private var channels = 0
    private var rawSums = AutoMixGrowable()
    private var kSums = AutoMixGrowable()
    private var samples = 0
    private var windowEnd = 0
    private var lSum = 0.0, lSq = 0.0, rSum = 0.0, rSq = 0.0
    private var kAcc = 0.0
    private var peak = 0.0
    private var closed = false
    private var base: Base?
    private var result: TrackAnalysis?
    /// Error thrown while closing: later calls rethrow it unchanged (no recomputation on a half-done state).
    private var failure: Error?
    /// Test hook (SF analysis.failure.test.ts mocks the beat analyzer): called where the edge rhythm is closed.
    var closingFault: (() throws -> Void)?

    /// The phase-5 fields (common to all versions).
    private struct Base {
        var loudnessLufs: Double
        var peak: Double
        var startSec: Double
        var endSec: Double
        var introEnergy: Double
        var outroEnergy: Double
        var outroShape: OutroShape
    }

    init(sampleRate: Double, durationSec: Double) throws {
        if !sampleRate.isFinite || sampleRate < AutoMixAnalysis.minSampleRate {
            throw AutoMixAnalysisError("invalid sampleRate (minimum \(Int(AutoMixAnalysis.minSampleRate)) Hz): \(sampleRate)")
        }
        if !durationSec.isFinite || durationSec <= 0 { throw AutoMixAnalysisError("invalid durationSec: \(durationSec)") }
        self.sampleRate = sampleRate
        self.durationSec = durationSec
        (s1, s2) = AutoMixAnalysis.kWeightingFilters(sampleRate)
        let box = ChromaBox()
        chromaBox = box
        beats = try AutoMixBeats.createBeatAnalyzer(sampleRate: sampleRate, durationSec: durationSec) { chunk, rate in
            if box.chroma == nil { box.chroma = try? AutoMixChroma.createChromaAnalyzer(reducedRate: rate) }
            try? box.chroma?.push(chunk)
        }
        windowEnd = bound(1)
    }

    /// First sample of window w (bounds are rounded: at 11025 Hz a window is 551.25 samples).
    private func bound(_ w: Int) -> Int {
        Int(JSMath.round((Double(w) * sampleRate) / Double(AutoMixAnalysis.windowsPerSec)))
    }

    /// Sum of squares without DC of a window of n samples.
    private static func acPower(_ sum: Double, _ sq: Double, _ n: Int) -> Double { max(0, sq - (sum * sum) / Double(n)) }

    private func windowRaw(_ ls: Double, _ lq: Double, _ rs: Double, _ rq: Double, _ n: Int) -> Double {
        channels == 2 ? (Self.acPower(ls, lq, n) + Self.acPower(rs, rq, n)) / 2 : Self.acPower(ls, lq, n)
    }

    /// Adds a piece of the track. Without `right` the track is mono, played on both speakers.
    public func push(_ left: [Float], _ right: [Float]? = nil) throws {
        try left.withUnsafeBufferPointer { l in
            if let right {
                try right.withUnsafeBufferPointer { r in try push(l, r) }
            } else {
                try push(l, nil)
            }
        }
    }

    /// Adds a piece of the track (the buffers are not kept). Channel count fixed by the first push.
    public func push(_ left: UnsafeBufferPointer<Float>, _ right: UnsafeBufferPointer<Float>?) throws {
        if closed { throw AutoMixAnalysisError("analysis already closed") }
        if let right, right.count != left.count { throw AutoMixAnalysisError("channels of different length") }
        let pushChannels = right != nil ? 2 : 1
        if channels == 0 {
            channels = pushChannels
        } else if pushChannels != channels {
            throw AutoMixAnalysisError("channel count changed: from \(channels) to \(pushChannels)")
        }
        let b10 = s1.b0, b11 = s1.b1, b12 = s1.b2, a11 = s1.a1, a12 = s1.a2
        let a21 = s2.a1, a22 = s2.a2
        var la = l1a, lb = l1b, lc = l2a, ld = l2b
        var ra = r1a, rb = r1b, rc = r2a, rd = r2b
        var ls = lSum, lq = lSq, rs = rSum, rq = rSq
        var kw = kAcc, pk = peak, n = samples, end = windowEnd
        for i in 0..<left.count {
            let l = Double(left[i])
            var y = b10 * l + la
            la = b11 * l - a11 * y + lb
            lb = b12 * l - a12 * y
            let lk = y + lc
            lc = -2 * y - a21 * lk + ld
            ld = y - a22 * lk
            ls += l
            lq += l * l
            let al = l < 0 ? -l : l
            if al > pk { pk = al }
            if let right {
                let r = Double(right[i])
                y = b10 * r + ra
                ra = b11 * r - a11 * y + rb
                rb = b12 * r - a12 * y
                let rk = y + rc
                rc = -2 * y - a21 * rk + rd
                rd = y - a22 * rk
                rs += r
                rq += r * r
                let ar = r < 0 ? -r : r
                if ar > pk { pk = ar }
                kw += lk * lk + rk * rk
            } else {
                // mono played on two speakers: as two equal channels (same loudness as L = R)
                kw += 2 * lk * lk
            }
            n += 1
            if n == end {
                let w = rawSums.length
                rawSums.push(windowRaw(ls, lq, rs, rq, end - bound(w)))
                kSums.push(kw)
                ls = 0; lq = 0; rs = 0; rq = 0; kw = 0
                end = bound(w + 2)
            }
        }
        l1a = la; l1b = lb; l2a = lc; l2b = ld
        r1a = ra; r1b = rb; r2a = rc; r2b = rd
        lSum = ls; lSq = lq; rSum = rs; rSq = rq
        kAcc = kw; peak = pk; samples = n; windowEnd = end
        try beats.push(left, right)
    }

    /// Closes the analysis and returns it (v3). Later calls return the same result; push afterwards is an error. If
    /// the closing throws, every later call rethrows the same error.
    public func finish() throws -> TrackAnalysis {
        if let result { return result }
        if let failure { throw failure }
        closed = true
        do {
            let b: Base
            if let base { b = base } else { b = finishBase(); base = b }
            try closingFault?()
            let rhythm = AutoMixAnalysis.validRhythm(try beats.finish(startSec: b.startSec, endSec: b.endSec))
            let bands = try beats.bands()
            let grid = try AutoMixGrid.songGrid(bands, startSec: b.startSec, endSec: b.endSec, edges: rhythm)
            // the chromagram's tail: at most two FFTs
            let chroma = try chromaBox.chroma ?? AutoMixChroma.createChromaAnalyzer(reducedRate: sampleRate)
            let frames = chroma.finish()
            let key = AutoMixKey.estimateKey(frames, b.startSec, b.endSec)
            let raw = try AutoMixStructure.buildStructure(AutoMixStructure.StructureInput(
                bands: bands, grid: grid, chroma: frames, key: key, startSec: b.startSec, endSec: b.endSec))
            let structure = AutoMixAnalysis.validStructure(raw, startSec: b.startSec, endSec: b.endSec)
            let r = TrackAnalysis(version: AutoMixAnalysis.analysisVersion, loudnessLufs: b.loudnessLufs, peak: b.peak,
                                  startSec: b.startSec, endSec: b.endSec, introEnergy: b.introEnergy,
                                  outroEnergy: b.outroEnergy, outroShape: b.outroShape, rhythm: rhythm, structure: structure)
            result = r
            return r
        } catch {
            if failure == nil { failure = error }
            throw error
        }
    }

    /// Loudness, peak, bounds, energies and tail (the phase-5 formulas).
    private func finishBase() -> Base {
        let completeWindows = rawSums.length
        // incomplete last window: counts for silences and energies, not for loudness
        if samples > bound(completeWindows) {
            rawSums.push(windowRaw(lSum, lSq, rSum, rSq, samples - bound(completeWindows)))
            kSums.push(kAcc)
        }
        let windows = rawSums.length
        let raw = rawSums.values
        let k = kSums.values
        let count = { (w: Int) in min(self.bound(w + 1), self.samples) - self.bound(w) }
        let rms = { (from: Int, to: Int) -> Double in
            var sum = 0.0
            var n = 0
            var w = from
            while w < to {
                sum += raw[w]
                n += count(w)
                w += 1
            }
            return n > 0 ? (sum / Double(n)).squareRoot() : 0
        }

        // integrated loudness: complete 400 ms blocks every 100 ms, absolute then relative gate
        var blocks: [Double] = []
        var w = 0
        while w + AutoMixAnalysis.loudnessBlockWindows <= completeWindows {
            var sum = 0.0
            for j in w..<(w + AutoMixAnalysis.loudnessBlockWindows) { sum += k[j] }
            let z = sum / Double(bound(w + AutoMixAnalysis.loudnessBlockWindows) - bound(w))
            if AutoMixAnalysis.lufsOf(z) > AutoMixAnalysis.absoluteGateLufs { blocks.append(z) }
            w += AutoMixAnalysis.loudnessHopWindows
        }
        var loudnessLufs = AutoMixAnalysis.absoluteGateLufs
        if !blocks.isEmpty {
            var total = 0.0
            for z in blocks { total += z }
            let relativeGate = AutoMixAnalysis.lufsOf(total / Double(blocks.count)) + AutoMixAnalysis.relativeGateLu
            var keptSum = 0.0
            var kept = 0
            for z in blocks where AutoMixAnalysis.lufsOf(z) > relativeGate {
                keptSum += z
                kept += 1
            }
            loudnessLufs = AutoMixAnalysis.lufsOf(keptSum / Double(kept))
        }

        // silences: first and last window above the threshold
        let threshold = pow(10, AutoMixAnalysis.silenceThresholdDbfs / 10)
        var first = -1
        var last = -1
        for w in 0..<windows where raw[w] / Double(count(w)) > threshold {
            if first < 0 { first = w }
            last = w
        }
        let startW = first < 0 ? 0 : first
        let endW = first < 0 ? windows : last + 1
        let startSec = first < 0 ? 0 : Double(bound(first)) / sampleRate
        let endSec = first < 0 ? durationSec : Double(min(bound(last + 1), samples)) / sampleRate

        let energyWindows = Int(JSMath.round(AutoMixAnalysis.energySec * Double(AutoMixAnalysis.windowsPerSec)))
        let introEnergy = rms(startW, min(endW, startW + energyWindows))
        let outroEnergy = rms(max(startW, endW - energyWindows), endW)
        let fade = AutoMixAnalysis.isFade(startW, endW) { from, to in
            let r = rms(from, to)
            return AutoMixAnalysis.powerToDb(r * r)
        }
        return Base(loudnessLufs: loudnessLufs, peak: peak, startSec: startSec, endSec: endSec, introEnergy: introEnergy,
                    outroEnergy: outroEnergy, outroShape: fade ? .fade : .cut)
    }
}

public enum AutoMixAnalysis {
    /// Version of the formulas createAnalyzer produces. Cached analyses of an unknown version count as absent.
    public static let analysisVersion = 3
    /// Measuring windows: 20 per second (50 ms).
    public static let windowsPerSec = 20
    /// Silence threshold (dBFS, RMS of the 50 ms window, mean of the channels).
    public static let silenceThresholdDbfs: Double = -50
    /// Seconds introEnergy and outroEnergy are measured on.
    public static let energySec: Double = 5
    /// Loudness: 400 ms blocks (8 windows) with a 100 ms hop (2 windows).
    public static let loudnessBlockWindows = 8
    public static let loudnessHopWindows = 2
    /// BS.1770 gating: absolute (LUFS) and relative (LU).
    public static let absoluteGateLufs: Double = -70
    public static let relativeGateLu: Double = -10
    /// Fading tail (see isFade).
    public static let fadeStepSec: Double = 1
    public static let fadeMinSec: Double = 5
    public static let fadeMaxSec: Double = 15
    public static let fadeMinDropDb: Double = 12
    public static let fadeMaxRiseDb: Double = 3
    public static let fadeMaxStepDropDb: Double = 10
    /// Minimum accepted sample rate (Hz).
    public static let minSampleRate: Double = 8000
    /// Minimum power for the logarithms.
    private static let minPower = 1e-20

    /// Versions the cache accepts: 1, 2 and analysisVersion.
    public static func isKnownAnalysisVersion(_ v: Int) -> Bool { v == 1 || v == 2 || v == analysisVersion }

    /// SF `isKnownAnalysisVersion` on a JSON value (nil = undefined).
    static func isKnownAnalysisVersion(json v: AutoMixJSONValue?) -> Bool {
        guard case .number(let x)? = v, let i = Int(exactly: x) else { return false }
        return isKnownAnalysisVersion(i)
    }

    /// Starts the analysis of a track at `sampleRate` (Hz, at least 8000) lasting about `durationSec`.
    public static func createAnalyzer(sampleRate: Double, durationSec: Double) throws -> TrackAnalyzer {
        try TrackAnalyzer(sampleRate: sampleRate, durationSec: durationSec)
    }

    struct Biquad: Equatable, Sendable {
        var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
    }

    /// BS.1770 K filter for any rate: high shelf and RLB high-pass, analog prototypes and bilinear transform as in
    /// libebur128 (at 48 kHz they give the coefficients tabulated in the standard).
    static func kWeightingFilters(_ sampleRate: Double) -> (Biquad, Biquad) {
        let f0 = 1681.974450955533
        let gainDb = 3.999843853973347
        let q = 0.7071752369554196
        let k = tan((Double.pi * f0) / sampleRate)
        let vh = pow(10, gainDb / 20)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        let shelf = Biquad(b0: (vh + (vb * k) / q + k * k) / a0, b1: (2 * (k * k - vh)) / a0,
                           b2: (vh - (vb * k) / q + k * k) / a0, a1: (2 * (k * k - 1)) / a0, a2: (1 - k / q + k * k) / a0)
        let f1 = 38.13547087602444
        let q1 = 0.5003270373238773
        let k1 = tan((Double.pi * f1) / sampleRate)
        let d = 1 + k1 / q1 + k1 * k1
        let highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: (2 * (k1 * k1 - 1)) / d, a2: (1 - k1 / q1 + k1 * k1) / d)
        return (shelf, highPass)
    }

    static func powerToDb(_ p: Double) -> Double { 10 * log10(max(p, minPower)) }
    static func lufsOf(_ z: Double) -> Double { -0.691 + powerToDb(z) }

    /// Fading tail between the useful windows [startW, endW) (see the fade constants).
    static func isFade(_ startW: Int, _ endW: Int, _ levelDb: (Int, Int) -> Double) -> Bool {
        let step = Int(JSMath.round(fadeStepSec * Double(windowsPerSec)))
        let maxSteps = Int((fadeMaxSec / fadeStepSec).rounded(.down))
        let minSteps = Int((fadeMinSec / fadeStepSec).rounded(.up))
        var levels: [Double] = []
        var j = 0
        while j < maxSteps && endW - (j + 1) * step >= startW {
            let level = levelDb(endW - (j + 1) * step, endW - j * step)
            if j > 0 {
                let later = levels[j - 1]
                if later - level > fadeMaxRiseDb || level - later > fadeMaxStepDropDb { break }
            }
            levels.append(level)
            if levels.count >= minSteps && level - levels[0] >= fadeMinDropDb { return true }
            j += 1
        }
        return false
    }

    /// The rhythm just computed, with the grids parse would reject set to nil together with their phrases (a saved
    /// analysis must read back).
    public static func validRhythm(_ r: RhythmAnalysis) -> RhythmAnalysis {
        let intro = r.intro.map(isGrid) == true && isPhrases(r.introPhrases)
        let outro = r.outro.map(isGrid) == true && isPhrases(r.outroPhrases)
        return RhythmAnalysis(intro: intro ? r.intro : nil, outro: outro ? r.outro : nil,
                              introPhrases: intro ? r.introPhrases : [], outroPhrases: outro ? r.outroPhrases : [])
    }

    /// The structure just computed, or the gridless one on the effective bounds if isStructure would reject it.
    public static func validStructure(_ s: TrackStructure, startSec: Double, endSec: Double) -> TrackStructure {
        AutoMixStructure.isStructure(s) ? s : AutoMixStructure.emptyStructure(startSec: startSec, endSec: endSec)
    }

    /// Valid grid: BPM in minBpm...maxBpm, confidence 0...1, fromSec <= toSec, all finite.
    private static func isGrid(_ g: BeatGrid) -> Bool {
        guard g.bpm.isFinite, g.downbeatSec.isFinite, g.confidence.isFinite, g.fromSec.isFinite, g.toSec.isFinite else {
            return false
        }
        return g.bpm >= AutoMixBeats.minBpm && g.bpm <= AutoMixBeats.maxBpm && g.confidence >= 0 && g.confidence <= 1
            && g.fromSec <= g.toSec
    }

    /// Phrase starts: finite numbers in strictly increasing order.
    private static func isPhrases(_ v: [Double]) -> Bool {
        var prev = -Double.infinity
        for t in v {
            if !t.isFinite || t <= prev { return false }
            prev = t
        }
        return true
    }

    // MARK: - cache JSON

    /// Grid read from cache JSON; nil if a value is invalid.
    private static func parseGrid(_ v: AutoMixJSONValue) -> BeatGrid? {
        guard case .object(let o) = v, let bpm = o["bpm"]?.number, let downbeatSec = o["downbeatSec"]?.number,
              let confidence = o["confidence"]?.number, let fromSec = o["fromSec"]?.number, let toSec = o["toSec"]?.number
        else { return nil }
        let g = BeatGrid(bpm: bpm, downbeatSec: downbeatSec, confidence: confidence, fromSec: fromSec, toSec: toSec)
        return isGrid(g) ? g : nil
    }

    /// Rhythm read from cache JSON (SF `parseRhythm`); nil if a value is invalid.
    private static func parseRhythm(_ v: AutoMixJSONValue?) -> RhythmAnalysis? {
        guard case .object(let o)? = v else { return nil }
        func edge(_ key: String) -> BeatGrid?? {
            switch o[key] {
            case .null?: return .some(nil)
            case let g?: return parseGrid(g).map { .some($0) }
            case nil: return nil
            }
        }
        guard let intro = edge("intro"), let outro = edge("outro"),
              let introPhrases = o["introPhrases"]?.numbers, isPhrases(introPhrases),
              let outroPhrases = o["outroPhrases"]?.numbers, isPhrases(outroPhrases) else { return nil }
        return RhythmAnalysis(intro: intro, outro: outro, introPhrases: introPhrases, outroPhrases: outroPhrases)
    }

    /// Validates an analysis read from the cache (SF `parseTrackAnalysis`): wrong shape or unknown version = nil (the
    /// analysis is redone). Version 1: valid, without rhythm (a `rhythm` field is ignored). Version 2: needs a valid
    /// `rhythm` (a `structure` field is ignored). Version 3: needs a valid `rhythm` and `structure`.
    static func parse(_ value: AutoMixJSONValue) -> TrackAnalysis? {
        guard case .object(let v) = value, isKnownAnalysisVersion(json: v["version"]),
              case .number(let versionNumber)? = v["version"], let version = Int(exactly: versionNumber) else { return nil }
        guard let loudnessLufs = v["loudnessLufs"]?.number, let peak = v["peak"]?.number,
              let startSec = v["startSec"]?.number, let endSec = v["endSec"]?.number,
              let introEnergy = v["introEnergy"]?.number, let outroEnergy = v["outroEnergy"]?.number else { return nil }
        if peak < 0 || startSec < 0 || endSec < startSec || introEnergy < 0 || outroEnergy < 0 { return nil }
        guard case .string(let shapeText)? = v["outroShape"], let outroShape = OutroShape(rawValue: shapeText) else { return nil }
        var a = TrackAnalysis(version: version, loudnessLufs: loudnessLufs, peak: peak, startSec: startSec, endSec: endSec,
                              introEnergy: introEnergy, outroEnergy: outroEnergy, outroShape: outroShape)
        if version == 1 { return a }
        guard let rhythm = parseRhythm(v["rhythm"]) else { return nil }
        a.rhythm = rhythm
        if version == 2 { return a }
        guard let s = v["structure"], let structure = AutoMixStructure.parseStructure(s) else { return nil }
        a.structure = structure
        return a
    }

    /// Analysis read from cache JSON text (SF `parseTrackAnalysis(JSON.parse(text))`); nil if invalid.
    public static func parse(_ data: Data) -> TrackAnalysis? {
        guard let v = try? JSONDecoder().decode(AutoMixJSONValue.self, from: data) else { return nil }
        return parse(v)
    }

    /// JSON text of an analysis for the cache, with SF's field names (`null` where SF writes null). A non-finite
    /// number (never produced by the analyzer) is written as a string, which parse rejects like SF rejects the
    /// `null` JS writes for it.
    public static func encode(_ a: TrackAnalysis) -> String {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity",
                                                                      negativeInfinity: "-Infinity", nan: "NaN")
        guard let data = try? encoder.encode(a) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
