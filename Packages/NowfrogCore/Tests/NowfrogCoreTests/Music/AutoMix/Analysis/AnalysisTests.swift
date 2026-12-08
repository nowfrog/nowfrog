import XCTest
@testable import NowfrogCore

/// JSON editing for the cache tests (SF builds objects with spreads; `nil` = undefined, `.null` = null).
extension AutoMixJSONValue {
    subscript(key: String) -> AutoMixJSONValue? {
        get {
            if case .object(let o) = self { return o[key] }
            return nil
        }
        set {
            if case .object(var o) = self {
                o[key] = newValue
                self = .object(o)
            }
        }
    }

    subscript(index: Int) -> AutoMixJSONValue {
        get {
            if case .array(let a) = self { return a[index] }
            return .null
        }
        set {
            if case .array(var a) = self {
                a[index] = newValue
                self = .array(a)
            }
        }
    }

    static func numbers(_ xs: [Double]) -> AutoMixJSONValue { .array(xs.map { .number($0) }) }
}

enum AnalysisTestSupport {
    /// SF `JSON.parse(JSON.stringify(a))`: the analysis as a JSON value.
    static func json(_ a: TrackAnalysis) -> AutoMixJSONValue {
        try! JSONDecoder().decode(AutoMixJSONValue.self, from: Data(AutoMixAnalysis.encode(a).utf8))
    }

    static func json<T: Encodable>(_ v: T) -> AutoMixJSONValue {
        try! JSONDecoder().decode(AutoMixJSONValue.self, from: JSONEncoder().encode(v))
    }

    /// SF `parseTrackAnalysis(value)`.
    static func parse(_ v: AutoMixJSONValue) -> TrackAnalysis? {
        AutoMixAnalysis.parse(try! JSONEncoder().encode(v))
    }

    /// SF `parseTrackAnalysis(JSON.parse(JSON.stringify(a)))`.
    static func roundTrip(_ a: TrackAnalysis) -> TrackAnalysis? { AutoMixAnalysis.parse(Data(AutoMixAnalysis.encode(a).utf8)) }
}

// SF src/core/automix/analysis.test.ts (41 cases).
final class AnalysisTests: XCTestCase {
    private typealias S = TestSignals
    private typealias A = AutoMixAnalysis
    private typealias J = AnalysisTestSupport
    private let sr = 11025.0

    /// Synthetic signal: pieces generated sample by sample (t = seconds from the piece's start).
    private struct Piece {
        var sec: Double
        var f: (Double) -> Double
    }

    private func build(_ pieces: [Piece], _ rate: Double = 11025) -> [Float] {
        var out: [Float] = []
        for p in pieces {
            let n = Int(JSMath.round(p.sec * rate))
            for k in 0..<n { out.append(Float(p.f(Double(k) / rate))) }
        }
        return out
    }

    private func silence(_ sec: Double) -> Piece { Piece(sec: sec) { _ in 0 } }
    private func tone(_ sec: Double, _ amp: Double, _ hz: Double = 440) -> Piece {
        Piece(sec: sec) { t in amp * sin(2 * Double.pi * hz * t) }
    }
    /// Linear fade in dB: from amp to amp - dropDb in sec seconds.
    private func fade(_ sec: Double, _ amp: Double, _ dropDb: Double, _ hz: Double = 440) -> Piece {
        Piece(sec: sec) { t in amp * pow(10, (-dropDb * t) / sec / 20) * sin(2 * Double.pi * hz * t) }
    }
    /// Linear fade in amplitude: from amp to 0 in sec seconds.
    private func linearFade(_ sec: Double, _ amp: Double, _ hz: Double = 440) -> Piece {
        Piece(sec: sec) { t in amp * (1 - t / sec) * sin(2 * Double.pi * hz * t) }
    }
    private func dbToAmp(_ db: Double) -> Double { pow(10, db / 20) }
    private func withOffset(_ s: [Float], _ dc: Double) -> [Float] { s.map { Float(Double($0) + dc) } }

    private func analyze(_ left: [Float], _ right: [Float]? = nil, _ rate: Double = 11025) throws -> TrackAnalysis {
        let a = try A.createAnalyzer(sampleRate: rate, durationSec: Double(left.count) / rate)
        try a.push(left, right)
        return try a.finish()
    }

    private func analyzeInChunks(_ left: [Float], _ sizes: [Int], _ right: [Float]? = nil, _ rate: Double = 11025) throws -> TrackAnalysis {
        let a = try A.createAnalyzer(sampleRate: rate, durationSec: Double(left.count) / rate)
        var i = 0
        var s = 0
        while i < left.count {
            let n = min(sizes[s % sizes.count], left.count - i)
            s += 1
            try a.push(Array(left[i..<(i + n)]), right.map { Array($0[i..<(i + n)]) })
            i += n
        }
        return try a.finish()
    }

    private func assertThrows(_ pattern: String, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () throws -> Void) {
        do {
            try body()
            XCTFail("no error (expected /\(pattern)/)", file: file, line: line)
        } catch {
            XCTAssertTrue("\(error)".contains(pattern), "\(error)", file: file, line: line)
        }
    }

    // MARK: createAnalyzer

    func testLeadingAndTrailingSilenceStartSecEndSec() throws {
        let r = try analyze(build([silence(2), tone(10, 0.5), silence(3)]))
        XCTAssertEqual(r.version, A.analysisVersion)
        XCTAssertGreaterThanOrEqual(r.startSec, 1.95)
        XCTAssertLessThanOrEqual(r.startSec, 2.05)
        XCTAssertGreaterThanOrEqual(r.endSec, 11.95)
        XCTAssertLessThanOrEqual(r.endSec, 12.05)
    }

    func testNoiseBelowTheSilenceThresholdDoesNotMoveStartAndEnd() throws {
        let quiet = dbToAmp(A.silenceThresholdDbfs - 10)
        let r = try analyze(build([tone(1, quiet), tone(5, 0.5), tone(2, quiet)]))
        XCTAssertEqual(r.startSec, 1, accuracy: 0.05)
        XCTAssertEqual(r.endSec, 6, accuracy: 0.05)
    }

    func testAllSilenceTrackStart0EndDurationLoudnessMinus70() throws {
        let left = build([silence(4)])
        let a = try A.createAnalyzer(sampleRate: sr, durationSec: 4)
        try a.push(left)
        let r = try a.finish()
        XCTAssertEqual(r.startSec, 0)
        XCTAssertEqual(r.endSec, 4)
        XCTAssertEqual(r.loudnessLufs, -70)
        XCTAssertEqual(r.peak, 0)
    }

    func testDcOffsetDoesNotHideSilences() throws {
        let s = build([silence(2), tone(10, 0.5), silence(3)])
        let mono = try analyze(withOffset(s, 0.01))
        XCTAssertEqual(mono.startSec, 2, accuracy: 0.05)
        XCTAssertEqual(mono.endSec, 12, accuracy: 0.05)
        let stereo = try analyze(withOffset(s, 0.02), withOffset(s, -0.015))
        XCTAssertEqual(stereo.startSec, 2, accuracy: 0.05)
        XCTAssertEqual(stereo.endSec, 12, accuracy: 0.05)
        XCTAssertEqual(stereo.outroShape, .cut)
        XCTAssertEqual(stereo.introEnergy, 0.5 / 2.0.squareRoot(), accuracy: 0.005)
    }

    func testShortPauseMidTrackDoesNotMoveStartAndEnd() throws {
        let r = try analyze(build([silence(1), tone(5, 0.5), silence(1.5), tone(5, 0.5), silence(2)]))
        XCTAssertEqual(r.startSec, 1, accuracy: 0.05)
        XCTAssertEqual(r.endSec, 12.5, accuracy: 0.05)
        XCTAssertEqual(r.outroShape, .cut)
    }

    func testLinearAmplitudeFadeOf10sIsFade() throws {
        XCTAssertEqual(try analyze(build([tone(20, 0.5), linearFade(10, 0.5), silence(1)])).outroShape, .fade)
    }

    func testFadingTailIsFade() throws {
        let r = try analyze(build([tone(20, 0.5), fade(10, 0.5, 60), silence(1)]))
        XCTAssertEqual(r.outroShape, .fade)
        XCTAssertGreaterThan(r.endSec, 24)
        XCTAssertLessThan(r.endSec, 29)
    }

    func testHardEndIsCut() throws {
        let r = try analyze(build([tone(20, 0.5), silence(2)]))
        XCTAssertEqual(r.outroShape, .cut)
        XCTAssertEqual(r.endSec, 20, accuracy: 0.05)
    }

    func testSuddenStepDownIsNotAFade() throws {
        XCTAssertGreaterThan(30, A.fadeMinDropDb)
        let r = try analyze(build([tone(14, 0.5), tone(6, 0.5 * dbToAmp(-30)), silence(1)]))
        XCTAssertEqual(r.outroShape, .cut)
    }

    func testSlowButSmallDropStaysCut() throws {
        XCTAssertEqual(try analyze(build([tone(10, 0.5), fade(10, 0.5, 6), silence(1)])).outroShape, .cut)
    }

    func testToneAtMinus20dBFSIsAbout10LULouderThanMinus30() throws {
        let loud = try analyze(build([tone(5, dbToAmp(-20), 1000)]))
        let soft = try analyze(build([tone(5, dbToAmp(-30), 1000)]))
        XCTAssertGreaterThanOrEqual(loud.loudnessLufs - soft.loudnessLufs, 9)
        XCTAssertLessThanOrEqual(loud.loudnessLufs - soft.loudnessLufs, 11)
    }

    func testKFilterFollowsTheRate997HzFullScaleStereoIsAbout0LUFS() throws {
        for rate in [44100.0, 48000.0] {
            let s = build([tone(3, 1, 997)], rate)
            let r = try analyze(s, s, rate)
            XCTAssertLessThan(abs(r.loudnessLufs), 0.3)
        }
    }

    func testOneChannelCountsAsMonoOnTwoSpeakers() throws {
        let s = build([tone(3, 0.25, 1000)])
        XCTAssertEqual(try analyze(s).loudnessLufs, try analyze(s, s).loudnessLufs, accuracy: 0.5e-6)
    }

    func testRelativeGatingLongSilenceOrVeryQuietPassageDoNotLowerLoudness() throws {
        let base = try analyze(build([tone(5, 0.3, 1000)])).loudnessLufs
        let withQuiet = try analyze(build([tone(5, 0.3, 1000), tone(20, 0.3 * dbToAmp(-30), 1000), silence(10)])).loudnessLufs
        XCTAssertLessThan(abs(withQuiet - base), 0.5)
    }

    func testPeakIsTheAbsoluteMaximumOverBothChannels() throws {
        var left = build([tone(2, 0.3)])
        var right = build([tone(2, 0.2)])
        left[5000] = 0.8
        right[9000] = -0.9
        XCTAssertEqual(try analyze(left, right).peak, 0.9, accuracy: 0.5e-6)
        XCTAssertEqual(try analyze(left).peak, 0.8, accuracy: 0.5e-6)
    }

    func testEnergiesLinearRmsOfTheFirstAndLast5UsefulSeconds() throws {
        let r = try analyze(build([silence(1), tone(5, 0.5), tone(10, 0.3), tone(5, 0.1), silence(2)]))
        XCTAssertEqual(r.introEnergy, 0.5 / 2.0.squareRoot(), accuracy: 0.005)
        XCTAssertEqual(r.outroEnergy, 0.1 / 2.0.squareRoot(), accuracy: 0.005)
    }

    func testChunkedInputGivesTheSameResultAsTheWholeInput() throws {
        let left = build([silence(1.3), tone(8, 0.4), fade(9, 0.4, 50), silence(0.7)])
        let right = build([silence(1.3), tone(8, 0.3, 550), fade(9, 0.3, 50, 550), silence(0.7)])
        let whole = try analyze(left, right)
        XCTAssertEqual(try analyzeInChunks(left, [Int(JSMath.round(0.25 * sr))], right), whole)
        XCTAssertEqual(try analyzeInChunks(left, [1, 777, 4096, 13, 2757], right), whole)
        XCTAssertEqual(try analyzeInChunks(left, [1000]), try analyze(left))
    }

    func testTrackShorterThanA400msBlockLoudnessMinus70WithoutErrors() throws {
        let r = try analyze(build([tone(0.3, 0.5)]))
        XCTAssertEqual(r.loudnessLufs, -70)
        XCTAssertEqual(r.startSec, 0)
        XCTAssertEqual(r.peak, 0.5, accuracy: 0.005)
    }

    func testInvalidArgumentsGiveAClearError() throws {
        for rate in [0, 4000, 7999, Double.nan, Double.infinity] {
            assertThrows("sampleRate") { _ = try A.createAnalyzer(sampleRate: rate, durationSec: 10) }
        }
        for d in [0, -1, Double.nan, Double.infinity] {
            assertThrows("durationSec") { _ = try A.createAnalyzer(sampleRate: sr, durationSec: d) }
        }
        XCTAssertNoThrow(try A.createAnalyzer(sampleRate: 8000, durationSec: 1))
    }

    func testChannelCountStaysThatOfTheFirstPush() throws {
        let one = [Float](repeating: 0, count: 100)
        let stereo = try A.createAnalyzer(sampleRate: sr, durationSec: 1)
        try stereo.push(one, one)
        assertThrows("channel") { try stereo.push(one) }
        let mono = try A.createAnalyzer(sampleRate: sr, durationSec: 1)
        try mono.push(one)
        assertThrows("channel") { try mono.push(one, one) }
    }

    func testChannelsOfDifferentLengthThrow() throws {
        let a = try A.createAnalyzer(sampleRate: sr, durationSec: 1)
        XCTAssertThrowsError(try a.push([Float](repeating: 0, count: 10), [Float](repeating: 0, count: 9)))
    }

    // MARK: rhythm

    /// Clicks at bpm for sec seconds, the first at offsetSec, with leadSec of silence before and after.
    private func clickTrack(_ bpm: Double, _ sec: Double, _ offsetSec: Double, _ leadSec: Double) -> [Float] {
        var out = [Float](repeating: 0, count: Int(JSMath.round((sec + 2 * leadSec) * sr)))
        S.addHits(&out, sr, S.beatTimes(bpm, leadSec, leadSec + sec, offsetSec), S.clickSound(sr), 0.5)
        return out
    }

    func testRhythmWithGrid() throws {
        let r = try analyze(clickTrack(120, 60, 0.237, 1.5))
        XCTAssertEqual(r.version, A.analysisVersion)
        XCTAssertEqual(A.analysisVersion, 3)
        XCTAssertTrue(hasRhythm(r))
        let rhythm = try XCTUnwrap(r.rhythm)
        let intro = try XCTUnwrap(rhythm.intro)
        XCTAssertLessThan(abs(intro.bpm - 120), 0.05)
        XCTAssertEqual(intro.fromSec, r.startSec)
        XCTAssertEqual(rhythm.outro?.toSec, r.endSec)
        XCTAssertGreaterThan(r.startSec, 1.6)
        XCTAssertLessThan(abs((rhythm.outro?.bpm ?? 0) - 120), 0.05)
    }

    // SF "finishSteps: piu' passi brevi, stesso risultato di finish; finish dopo i passi non ricalcola": no steps in
    // Swift (no step count); finish twice gives the same result and push afterwards is an error.
    func testFinishAgainReturnsTheSameResultAndPushAfterwardsThrows() throws {
        let track = clickTrack(120, 40, 0.1, 1)
        let whole = try analyze(track)
        let a = try A.createAnalyzer(sampleRate: sr, durationSec: Double(track.count) / sr)
        try a.push(track)
        let r = try a.finish()
        XCTAssertEqual(r, whole)
        XCTAssertEqual(try a.finish(), r)
        assertThrows("closed") { try a.push(track) }
    }

    // SF "push dopo che i passi sono cominciati: errore": the closing starts with finish.
    func testPushAfterClosingThrows() throws {
        let a = try A.createAnalyzer(sampleRate: sr, durationSec: 1)
        try a.push([Float](repeating: 0, count: Int(sr)))
        _ = try a.finish()
        assertThrows("closed") { try a.push([Float](repeating: 0, count: 10)) }
    }

    func testSilenceIsV3WithNullGridsNoPhrasesAndTheGridlessStructureReadable() throws {
        let r = try analyze(build([silence(10)]))
        XCTAssertEqual(r.version, A.analysisVersion)
        XCTAssertEqual(r.rhythm, RhythmAnalysis(intro: nil, outro: nil, introPhrases: [], outroPhrases: []))
        XCTAssertTrue(hasRhythm(r))
        XCTAssertTrue(hasStructure(r))
        let s = try XCTUnwrap(r.structure)
        XCTAssertNil(s.bpm)
        XCTAssertEqual(s.gridConfidence, 0)
        XCTAssertEqual(s.bars, [0, 1, 2, 3, 4].map { Double($0) * AutoMixStructure.pseudoBarSec })
        XCTAssertTrue(s.barConfidence.allSatisfy { $0 == 0 })
        XCTAssertEqual(s.phrases, [])
        XCTAssertNil(s.key)
        XCTAssertTrue(AutoMixStructure.isStructure(s))
        XCTAssertEqual(J.roundTrip(r), r)
    }

    func testValidRhythmNullsAGridThatWouldNotReadBackWithItsPhrases() {
        let g = BeatGrid(bpm: 120, downbeatSec: 1, confidence: 0.2, fromSec: 0, toSec: 90)
        var fast = g
        fast.bpm = AutoMixBeats.maxBpm + 0.3
        let r = A.validRhythm(RhythmAnalysis(intro: fast, outro: g, introPhrases: [1, 17], outroPhrases: [5, 21]))
        XCTAssertEqual(r, RhythmAnalysis(intro: nil, outro: g, introPhrases: [], outroPhrases: [5, 21]))
        XCTAssertNil(A.validRhythm(RhythmAnalysis(intro: g, outro: g, introPhrases: [1], outroPhrases: [3, 3])).outro)
    }

    func testAnAnalysisGoesThroughJsonAndComesBackEqual() throws {
        let r = try analyze(clickTrack(120, 30, 0, 0.5))
        XCTAssertEqual(J.roundTrip(r), r)
    }

    // MARK: v3 (structure)

    /// SF `beforeAll`: songWithSections through the analyzer in chunks of 4096.
    private static let v3: TrackAnalysis = {
        let song = TestSignals.songWithSections(11025)
        let a = try! AutoMixAnalysis.createAnalyzer(sampleRate: 11025, durationSec: Double(song.count) / 11025)
        var i = 0
        while i < song.count {
            try! a.push(Array(song[i..<min(song.count, i + 4096)]))
            i += 4096
        }
        return try! a.finish()
    }()

    func testSongWithSectionsIsV3WithRhythmAndStructure() throws {
        let r = Self.v3
        XCTAssertEqual(r.version, A.analysisVersion)
        XCTAssertTrue(hasStructure(r))
        let s = try XCTUnwrap(r.structure)
        XCTAssertGreaterThanOrEqual(s.sections.count, 3)
        XCTAssertNotNil(r.rhythm?.outro ?? nil)
        XCTAssertGreaterThanOrEqual(s.bars[0], r.startSec - 0.01)
        XCTAssertLessThan(s.bars[0], r.startSec + 0.02)
        XCTAssertLessThan(s.bars[s.bars.count - 1], r.endSec)
        XCTAssertLessThan(abs((s.bpm ?? 0) - 120), 0.5)
    }

    // SF "andata e ritorno v3" (the "no shared reference" check has no counterpart: Swift arrays are values).
    func testV3RoundTrip() {
        XCTAssertEqual(J.roundTrip(Self.v3), Self.v3)
    }

    // MARK: validStructure

    func testValidStructureAnUnreadableStructureBecomesTheEmptyOne() {
        let ok = AutoMixStructure.emptyStructure(startSec: 0.5, endSec: 20.5)
        XCTAssertEqual(A.validStructure(ok, startSec: 0.5, endSec: 20.5), ok)
        var bad = ok
        bad.barEnergy = ok.barEnergy.map { _ in 1.5 }
        XCTAssertEqual(A.validStructure(bad, startSec: 0.5, endSec: 20.5), AutoMixStructure.emptyStructure(startSec: 0.5, endSec: 20.5))
        var noBars = ok
        noBars.bars = []
        XCTAssertEqual(A.validStructure(noBars, startSec: 1, endSec: 9), AutoMixStructure.emptyStructure(startSec: 1, endSec: 9))
    }

    // MARK: parse (SF parseTrackAnalysis)

    private let ok = TrackAnalysis(version: 1, loudnessLufs: -12.5, peak: 0.98, startSec: 0.2, endSec: 180,
                                   introEnergy: 0.2, outroEnergy: 0.1, outroShape: .fade)
    private let rhythm = RhythmAnalysis(intro: BeatGrid(bpm: 120, downbeatSec: 0.7, confidence: 0.9, fromSec: 0.2, toSec: 90.2),
                                        outro: nil, introPhrases: [0.7, 16.7, 32.7], outroPhrases: [])
    private var v2: TrackAnalysis {
        var a = ok
        a.version = 2
        a.rhythm = rhythm
        return a
    }
    private var structure: TrackStructure {
        var s = AutoMixStructure.emptyStructure(startSec: 0.2, endSec: 180)
        s.bpm = 120
        s.key = KeyEstimate(tonic: 9, mode: .minor, confidence: 0.62)
        return s
    }
    private var v3: TrackAnalysis {
        var a = v2
        a.version = 3
        a.structure = structure
        return a
    }

    func testParseAcceptsAValidObject() {
        XCTAssertEqual(J.roundTrip(ok), ok)
        XCTAssertEqual(J.roundTrip(v2), v2)
        XCTAssertEqual(J.roundTrip(v3), v3)
    }

    func testV2StillValidAndAStructureFieldInAV2DoesNotCount() {
        let a = J.roundTrip(v2)
        XCTAssertEqual(a, v2)
        XCTAssertTrue(hasRhythm(a))
        XCTAssertFalse(hasStructure(a))
        var raw = J.json(v2)
        raw["structure"] = J.json(structure)
        let extra = J.parse(raw)
        XCTAssertEqual(extra, v2)
        XCTAssertFalse(hasStructure(extra))
    }

    func testV3WithoutStructureIsNil() {
        var missing = J.json(v3)
        missing["structure"] = nil
        XCTAssertNil(J.parse(missing))
        var null = J.json(v3)
        null["structure"] = .null
        XCTAssertNil(J.parse(null))
        var v2as3 = J.json(v2)
        v2as3["version"] = .number(3)
        XCTAssertNil(J.parse(v2as3))
    }

    func testV3WithInvalidStructureOrRhythmIsNil() {
        let section = AutoMixJSONValue.object(["startBar": .number(1), "label": .string("verse"), "energy": .string("mid"),
                                               "density": .number(0.5)])
        let edits: [(String, (inout AutoMixJSONValue) -> Void)] = [
            ("rhythm undefined", { $0["rhythm"] = nil }),
            ("introPhrases [3, 2]", { $0["rhythm"]?["introPhrases"] = .numbers([3, 2]) }),
            ("bars []", { $0["structure"]?["bars"] = .array([]) }),
            ("barEnergy []", { $0["structure"]?["barEnergy"] = .array([]) }),
            ("sections [startBar 1]", { $0["structure"]?["sections"] = .array([section]) }),
            ("key tonic 12", {
                $0["structure"]?["key"] = .object(["tonic": .number(12), "mode": .string("minor"), "confidence": .number(0.5)])
            }),
            ("phrase on an unreliable bar", { $0["structure"]?["phrases"] = .numbers([0]) }),
        ]
        for (name, edit) in edits {
            var raw = J.json(v3)
            edit(&raw)
            XCTAssertNil(J.parse(raw), name)
        }
    }

    func testV3StructureCopiedFieldByFieldExtraFieldsDoNotPass() {
        var raw = J.json(v3)
        raw["structure"]?["extra"] = .string("x")
        raw["structure"]?["sections"]?[0]["extra"] = .number(1)
        raw["structure"]?["key"]?["extra"] = .bool(true)
        XCTAssertEqual(J.parse(raw), v3)
    }

    func testHasStructureOnlyWithRhythmAndStructure() {
        XCTAssertTrue(hasStructure(v3))
        var noRhythm = v3
        noRhythm.rhythm = nil
        XCTAssertFalse(hasStructure(noRhythm))
        XCTAssertFalse(hasStructure(v2))
        XCTAssertFalse(hasStructure(ok))
        XCTAssertFalse(hasStructure(nil))
    }

    func testIsKnownAnalysisVersion1_2AndAnalysisVersion() {
        for v in [1, 2, A.analysisVersion] { XCTAssertTrue(A.isKnownAnalysisVersion(v)) }
        XCTAssertFalse(A.isKnownAnalysisVersion(0))
        XCTAssertFalse(A.isKnownAnalysisVersion(A.analysisVersion + 1))
        for v: AutoMixJSONValue? in [.number(0), .number(Double(A.analysisVersion + 1)), .string("3"), .null, nil, .number(2.5)] {
            XCTAssertFalse(A.isKnownAnalysisVersion(json: v), "\(String(describing: v))")
        }
        for v in [1.0, 2, 3] { XCTAssertTrue(A.isKnownAnalysisVersion(json: .number(v))) }
    }

    func testV1FromTheCacheIsValidWithoutRhythm() {
        let a = J.parse(J.json(ok))
        XCTAssertEqual(a, ok)
        XCTAssertEqual(a?.version, 1)
        XCTAssertFalse(hasRhythm(a))
        var raw = J.json(ok)
        raw["rhythm"] = J.json(rhythm)
        let extra = J.parse(raw)
        XCTAssertEqual(extra, ok)
        XCTAssertFalse(hasRhythm(extra))
        XCTAssertFalse(hasRhythm(nil))
    }

    func testV2WithInvalidRhythmIsNil() {
        func withIntro(_ fields: [String: AutoMixJSONValue]) -> AutoMixJSONValue {
            var raw = J.json(v2)
            for (k, v) in fields { raw["rhythm"]?["intro"]?[k] = v }
            return raw
        }
        func edited(_ edit: (inout AutoMixJSONValue) -> Void) -> AutoMixJSONValue {
            var raw = J.json(v2)
            edit(&raw)
            return raw
        }
        let bads: [(String, AutoMixJSONValue)] = [
            ("rhythm undefined", edited { $0["rhythm"] = nil }),
            ("rhythm null", edited { $0["rhythm"] = .null }),
            ("intro undefined", edited { $0["rhythm"]?["intro"] = nil }),
            ("bpm 500", withIntro(["bpm": .number(500)])),
            ("bpm below", withIntro(["bpm": .number(AutoMixBeats.minBpm - 0.01)])),
            ("bpm above", withIntro(["bpm": .number(AutoMixBeats.maxBpm + 0.01)])),
            ("bpm NaN (JSON null)", withIntro(["bpm": .null])),
            ("bpm '120'", withIntro(["bpm": .string("120")])),
            ("confidence 1.01", withIntro(["confidence": .number(1.01)])),
            ("confidence -0.01", withIntro(["confidence": .number(-0.01)])),
            ("from 91 to 90", withIntro(["fromSec": .number(91), "toSec": .number(90)])),
            ("downbeat null", withIntro(["downbeatSec": .null])),
            ("introPhrases unordered", edited { $0["rhythm"]?["introPhrases"] = .numbers([0.7, 32.7, 16.7]) }),
            ("introPhrases repeated", edited { $0["rhythm"]?["introPhrases"] = .numbers([0.7, 0.7]) }),
            ("outroPhrases null item", edited { $0["rhythm"]?["outroPhrases"] = .array([.number(1), .null]) }),
            ("outroPhrases string", edited { $0["rhythm"]?["outroPhrases"] = .string("no") }),
            ("both", edited {
                $0["rhythm"]?["intro"]?["bpm"] = .number(500)
                $0["rhythm"]?["introPhrases"] = .numbers([3, 2, 1])
            }),
        ]
        for (name, bad) in bads { XCTAssertNil(J.parse(bad), name) }
        // the limits themselves are valid
        XCTAssertNotNil(J.parse(withIntro(["bpm": .number(AutoMixBeats.minBpm), "confidence": .number(0)])))
        XCTAssertNotNil(J.parse(withIntro(["bpm": .number(AutoMixBeats.maxBpm), "confidence": .number(1),
                                           "fromSec": .number(5), "toSec": .number(5)])))
    }

    func testVersion4IsNil() {
        for a in [v3, v2, ok] {
            var raw = J.json(a)
            raw["version"] = .number(4)
            XCTAssertNil(J.parse(raw))
        }
    }

    func testRejectsInvalidShapesAndOtherVersions() {
        func edited(_ a: TrackAnalysis, _ edit: (inout AutoMixJSONValue) -> Void) -> AutoMixJSONValue {
            var raw = J.json(a)
            edit(&raw)
            return raw
        }
        let bads: [AutoMixJSONValue] = [
            .null,
            .number(42),
            .array([]),
            edited(ok) { $0["version"] = .number(0) },
            edited(ok) { $0["version"] = .string("1") },
            edited(ok) { $0["loudnessLufs"] = .string("forte") },
            edited(ok) { $0["peak"] = .number(-1) },
            edited(ok) { $0["endSec"] = .number(0.1) },
            edited(ok) { $0["outroShape"] = .string("boh") },
            edited(ok) { $0["introEnergy"] = nil },
            edited(v2) { $0["peak"] = .number(-1) },
            edited(v3) { $0["peak"] = .number(-1) },
        ]
        for (i, bad) in bads.enumerated() { XCTAssertNil(J.parse(bad), "case \(i)") }
        XCTAssertNil(A.parse(Data("not json".utf8)))
    }
}
