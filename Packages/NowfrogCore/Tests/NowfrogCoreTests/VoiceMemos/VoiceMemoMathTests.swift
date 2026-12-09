import XCTest
@testable import NowfrogCore

final class VoiceMemoMathTests: XCTestCase {
    // MARK: Naming

    func testSanitizeKeepsReadableNamesAndDropsForbiddenCharacters() {
        XCTAssertEqual(VoiceMemoNaming.sanitize("  Guitar riff  "), "Guitar riff")
        XCTAssertEqual(VoiceMemoNaming.sanitize("a/b\\c:d"), "a-b-c-d")
        XCTAssertEqual(VoiceMemoNaming.sanitize("what?*<>|\" now"), "what now")
        XCTAssertEqual(VoiceMemoNaming.sanitize("..hidden."), "hidden")
        XCTAssertEqual(VoiceMemoNaming.sanitize("line\nbreak\ttab"), "line break tab")
        XCTAssertEqual(VoiceMemoNaming.sanitize("   "), "Recording")
        XCTAssertEqual(VoiceMemoNaming.sanitize("Città è"), "Città è")
        XCTAssertEqual(VoiceMemoNaming.sanitize(String(repeating: "x", count: 200)).count, 80)
    }

    func testUniqueBaseAddsANumberIgnoringCaseAndReservedNames() {
        XCTAssertEqual(VoiceMemoNaming.uniqueBase("Idea", taken: []), "Idea")
        XCTAssertEqual(VoiceMemoNaming.uniqueBase("Idea", taken: ["idea"]), "Idea 2")
        XCTAssertEqual(VoiceMemoNaming.uniqueBase("Idea", taken: ["idea", "IDEA 2"]), "Idea 3")
        XCTAssertEqual(VoiceMemoNaming.uniqueBase("activity", taken: []), "activity 2")
        XCTAssertEqual(VoiceMemoNaming.uniqueBase("Settings", taken: []), "Settings 2")
    }

    func testDefaultTitleCountsUpFromTheHighestNewRecording() {
        XCTAssertEqual(VoiceMemoNaming.defaultTitle(existing: []), "New Recording")
        XCTAssertEqual(VoiceMemoNaming.defaultTitle(existing: ["New Recording"]), "New Recording 2")
        XCTAssertEqual(VoiceMemoNaming.defaultTitle(existing: ["New Recording 7", "Other", "New Recording"]), "New Recording 8")
        XCTAssertEqual(VoiceMemoNaming.defaultTitle(existing: ["New Recordings 3"]), "New Recording")
    }

    // MARK: Format

    func testClockFormats() {
        XCTAssertEqual(VoiceMemoFormat.duration(0), "0:00")
        XCTAssertEqual(VoiceMemoFormat.duration(5.4), "0:05")
        XCTAssertEqual(VoiceMemoFormat.duration(754), "12:34")
        XCTAssertEqual(VoiceMemoFormat.duration(3723), "1:02:03")
        XCTAssertEqual(VoiceMemoFormat.duration(-3), "0:00")
        XCTAssertEqual(VoiceMemoFormat.recording(65.327), "01:05.32")
        XCTAssertEqual(VoiceMemoFormat.recording(3725.5), "1:02:05.50")
    }

    // MARK: Waveform

    func testDecibelsMapToZeroOne() {
        XCTAssertEqual(VoiceMemoWaveform.level(decibels: 0), 1)
        XCTAssertEqual(VoiceMemoWaveform.level(decibels: 5), 1)
        XCTAssertEqual(VoiceMemoWaveform.level(decibels: -50), 0)
        XCTAssertEqual(VoiceMemoWaveform.level(decibels: -160), 0)
        XCTAssertEqual(VoiceMemoWaveform.level(decibels: -25), 0.5, accuracy: 0.0001)
        XCTAssertEqual(VoiceMemoWaveform.level(decibels: .nan), 0)
    }

    func testResampleKeepsPeaksWhenShrinkingAndRepeatsWhenGrowing() {
        XCTAssertEqual(VoiceMemoWaveform.resample([0.1, 0.9, 0.2, 0.3], to: 2), [0.9, 0.3])
        XCTAssertEqual(VoiceMemoWaveform.resample([0.1, 0.9], to: 4), [0.1, 0.1, 0.9, 0.9])
        XCTAssertEqual(VoiceMemoWaveform.resample([0.5], to: 3), [0.5, 0.5, 0.5])
        XCTAssertEqual(VoiceMemoWaveform.resample([], to: 3), [])
        XCTAssertEqual(VoiceMemoWaveform.resample([0.4], to: 0), [])
        XCTAssertEqual(VoiceMemoWaveform.resample([0.1, 0.2, 0.3], to: 3), [0.1, 0.2, 0.3])
    }

    func testPeaksFromSamplesUseAbsoluteValues() {
        XCTAssertEqual(VoiceMemoWaveform.peaks(samples: [0.1, -0.8, 0.2, 0.05, -0.3, 0.1], buckets: 3), [0.8, 0.2, 0.3])
        XCTAssertEqual(VoiceMemoWaveform.peaks(samples: [2, -3], buckets: 1), [1])
    }

    func testEncodingRoundTripsWithinOneStep() {
        let levels: [Float] = [0, 0.25, 0.5, 1, 1.4, -1]
        let bytes = VoiceMemoWaveform.encode(levels)
        XCTAssertEqual(bytes, [0, 64, 128, 255, 255, 0])
        let back = VoiceMemoWaveform.decode(bytes)
        for (a, b) in zip(back, [Float(0), 0.25, 0.5, 1, 1, 0]) { XCTAssertEqual(a, b, accuracy: 0.01) }
    }

    func testCropKeepsThePartOfTheTimeline() {
        let levels: [Float] = (0..<10).map { Float($0) / 10 }
        XCTAssertEqual(VoiceMemoWaveform.crop(levels, duration: 10, segments: [2...5]), [0.2, 0.3, 0.4])
        XCTAssertEqual(VoiceMemoWaveform.crop(levels, duration: 10, segments: [0...1, 8...10]), [0, 0.8, 0.9])
        XCTAssertEqual(VoiceMemoWaveform.crop([Float](), duration: 10, segments: [0...1]), [Float]())
        XCTAssertEqual(VoiceMemoWaveform.crop(levels, duration: 0, segments: [0...1]), [])
    }

    // MARK: Trim

    func testTrimKeepsOrRemovesTheSelection() {
        XCTAssertEqual(VoiceMemoTrim.segments(.keep, start: 2, end: 5, duration: 10), [2...5])
        XCTAssertEqual(VoiceMemoTrim.segments(.remove, start: 2, end: 5, duration: 10), [0...2, 5...10])
        XCTAssertEqual(VoiceMemoTrim.segments(.remove, start: 0, end: 5, duration: 10), [5...10])
        XCTAssertEqual(VoiceMemoTrim.segments(.remove, start: 4, end: 10, duration: 10), [0...4])
        // swapped ends, out of range
        XCTAssertEqual(VoiceMemoTrim.segments(.keep, start: 12, end: 4, duration: 10), [4...10])
        XCTAssertEqual(VoiceMemoTrim.segments(.keep, start: 3, end: -1, duration: 10), [0...3])
    }

    func testTrimRefusesNoOpsAndTooShortResults() {
        XCTAssertNil(VoiceMemoTrim.segments(.keep, start: 0, end: 10, duration: 10), "keeping everything changes nothing")
        XCTAssertNil(VoiceMemoTrim.segments(.remove, start: 0, end: 10, duration: 10), "nothing would be left")
        XCTAssertNil(VoiceMemoTrim.segments(.keep, start: 3, end: 3.2, duration: 10), "shorter than the minimum")
        XCTAssertNil(VoiceMemoTrim.segments(.remove, start: 3, end: 3.2, duration: 10), "removing a sliver")
        XCTAssertNil(VoiceMemoTrim.segments(.keep, start: 1, end: 2, duration: 0))
        XCTAssertEqual(VoiceMemoTrim.length([0...2, 5...10]), 7)
    }

    // MARK: Playback

    func testSpeedsCycleAndSeekClamps() {
        XCTAssertEqual(VoiceMemoPlayback.nextSpeed(after: 1), 1.25)
        XCTAssertEqual(VoiceMemoPlayback.nextSpeed(after: 2), 0.5)
        XCTAssertEqual(VoiceMemoPlayback.nextSpeed(after: 1.1), 1.25)
        XCTAssertEqual(VoiceMemoPlayback.seek(from: 10, by: -15, duration: 60), 0)
        XCTAssertEqual(VoiceMemoPlayback.seek(from: 50, by: 15, duration: 60), 60)
        XCTAssertEqual(VoiceMemoPlayback.seek(from: 20, by: 15, duration: 60), 35)
        XCTAssertEqual(VoiceMemoPlayback.speedLabel(1), "1×")
        XCTAssertEqual(VoiceMemoPlayback.speedLabel(1.25), "1.25×")
        XCTAssertEqual(VoiceMemoPlayback.speedLabel(0.5), "0.5×")
    }

    // MARK: Transcript

    func testTranscriptJoinsSegmentsWithSpaces() {
        XCTAssertEqual(VoiceMemoTranscript.join([" hello there", "", "second  part "]), "hello there second  part")
        XCTAssertEqual(VoiceMemoTranscript.join([]), "")
    }
}
