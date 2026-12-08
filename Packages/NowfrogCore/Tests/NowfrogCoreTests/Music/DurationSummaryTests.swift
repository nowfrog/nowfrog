import XCTest
@testable import NowfrogCore

/// SF `core/music/duration.test.ts` (formatTracksSummary, formatTrackCount, formatCollectionSummary).
final class DurationSummaryTests: XCTestCase {
    let it = SFTranslator(language: .it, locale: "it-IT")
    let en = SFTranslator(language: .en, locale: "en-US")

    func testTracksSummaryItalian() {
        XCTAssertEqual(it.tracksSummary([180, 200, 220]), "3 brani, 10 minuti")
        XCTAssertEqual(it.tracksSummary([61]), "1 brano, 1 minuto")
        XCTAssertEqual(it.tracksSummary([1800, 1800, 300]), "3 brani, 1 ora e 5 minuti")
        XCTAssertEqual(it.tracksSummary([3600, 3600]), "2 brani, 2 ore")
        XCTAssertEqual(it.tracksSummary([180, 0, 200]), "3 brani")
        XCTAssertEqual(it.tracksSummary([10]), "1 brano, 1 minuto")
        XCTAssertEqual(it.tracksSummary([]), "")
    }
    func testTrackCount() {
        XCTAssertEqual(it.trackCount(1), "1 brano"); XCTAssertEqual(it.trackCount(0), "0 brani"); XCTAssertEqual(it.trackCount(42), "42 brani")
    }
    func testCollectionSummaryItalian() {
        XCTAssertEqual(it.collectionSummary([1440, 1440]), "2 brani · 48 min")
        XCTAssertEqual(it.collectionSummary([3600, 3600, 1860]), "3 brani · 2 h 31 min")
        XCTAssertEqual(it.collectionSummary([3600]), "1 brano · 1 h")
        XCTAssertEqual(it.collectionSummary([600, 0, 600]), "3 brani")
        XCTAssertEqual(it.collectionSummary([]), "0 brani")
        XCTAssertEqual(it.collectionSummary([10]), "1 brano · 1 min")
    }
    func testEnglish() {
        XCTAssertEqual(en.tracksSummary([1800, 1080]), "2 songs, 48 minutes")
        XCTAssertEqual(en.tracksSummary([61]), "1 song, 1 minute")
        XCTAssertEqual(en.tracksSummary([1800, 1800, 300]), "3 songs, 1 hour 5 minutes")
        XCTAssertEqual(en.tracksSummary([3600, 3600]), "2 songs, 2 hours")
        XCTAssertEqual(en.tracksSummary([180, 0]), "2 songs")
        XCTAssertEqual(en.collectionSummary([1440, 1440]), "2 songs · 48 min")
        XCTAssertEqual(en.collectionSummary([3600, 3600, 1860]), "3 songs · 2 hr 31 min")
        XCTAssertEqual(en.collectionSummary([3600]), "1 song · 1 hr")
        XCTAssertEqual(en.collectionSummary([]), "0 songs")
    }
}
