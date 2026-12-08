import XCTest
@testable import NowfrogCore

// SF src/core/automix/settings.test.ts (8 cases).
final class PlaybackSettingsTests: XCTestCase {
    private let tKey = AutoMixSettings.settingTransition
    private let fKey = AutoMixSettings.settingFadeSec

    // transitionLevel
    func testAutomixIsSafeDjIsFullOffAndFadeHaveNoLevel() {
        XCTAssertEqual(AutoMixSettings.transitionLevel(.automix), .safe)
        XCTAssertEqual(AutoMixSettings.transitionLevel(.dj), .full)
        XCTAssertNil(AutoMixSettings.transitionLevel(.off))
        XCTAssertNil(AutoMixSettings.transitionLevel(.fade))
    }

    func testTodaysSavedValuesStayValid() {
        XCTAssertEqual(AutoMixSettings.parse([tKey: "automix"]).transition, .automix)
        XCTAssertEqual(AutoMixSettings.parse([tKey: "dj"]).transition, .dj)
        XCTAssertEqual(AutoMixSettings.transitionLevel(AutoMixSettings.parse([:]).transition), .safe)
    }

    // Playback settings
    func testWithoutSavedValuesDefaultsAutomix6s() {
        XCTAssertEqual(PlaybackSettings.defaults, PlaybackSettings(transition: .automix, fadeSec: 6))
        XCTAssertEqual(AutoMixSettings.parse([:]), PlaybackSettings.defaults)
    }

    func testReadsValidValuesOffToo() {
        XCTAssertEqual(AutoMixSettings.parse([tKey: "automix", fKey: "9"]), PlaybackSettings(transition: .automix, fadeSec: 9))
        XCTAssertEqual(AutoMixSettings.parse([tKey: "fade"]).transition, .fade)
        XCTAssertEqual(AutoMixSettings.parse([tKey: "off"]).transition, .off)
    }

    func testDjValidUppercaseGivesDefault() {
        XCTAssertEqual(AutoMixSettings.parse([tKey: "dj"]).transition, .dj)
        XCTAssertEqual(AutoMixSettings.parse([tKey: "DJ"]).transition, PlaybackSettings.defaults.transition)
        XCTAssertEqual(AutoMixSettings.parse([tKey: " dj"]).transition, PlaybackSettings.defaults.transition)
    }

    func testInvalidValuesBecomeDefaults() {
        XCTAssertEqual(AutoMixSettings.parse([tKey: "crossfade", fKey: "abc"]), PlaybackSettings.defaults)
        XCTAssertEqual(AutoMixSettings.parse([tKey: "", fKey: "  "]), PlaybackSettings.defaults)
    }

    func testFadeSecRoundedAndClamped() {
        let f = { (v: String) in AutoMixSettings.parse([self.fKey: v]).fadeSec }
        XCTAssertEqual(f("4.6"), 5)
        XCTAssertEqual(f("0"), 1)
        XCTAssertEqual(f("-3"), 1)
        XCTAssertEqual(f("99"), 12)
        XCTAssertEqual(f("Infinity"), 6)
    }

    func testKeysAreInTheBackupWhitelist() {
        for k in AutoMixSettings.keys { XCTAssertTrue(SpotifrogBackup.settingKeys.contains(k)) }
        XCTAssertTrue(SpotifrogBackup.settingKeys.contains("playback.transition"))
        XCTAssertTrue(SpotifrogBackup.settingKeys.contains("playback.fadeSec"))
    }

    // helpers shared by the planners (structure.ts, key.ts)
    func testBarAtAndMeanOf() {
        let s = AutoMixStructure.emptyStructure(startSec: 1, endSec: 8)
        XCTAssertEqual(s.bars, [1, 3, 5, 7])
        XCTAssertEqual(AutoMixStructure.barAt(s, 0.5), -1)
        XCTAssertEqual(AutoMixStructure.barAt(s, 3), 1)
        XCTAssertEqual(AutoMixStructure.barAt(s, 100), 3)
        XCTAssertEqual(AutoMixStructure.meanOf([1, 2, 3, 4], 1, 2), 2.5)
        XCTAssertEqual(AutoMixStructure.meanOf([1, 2], 5, 2), 0)
        XCTAssertTrue(AutoMixStructure.isStructure(s))
        XCTAssertNil(AutoMixStructure.localBpm(s, 0, 4))
    }

    func testAnalysisJSONKeepsNulls() throws {
        let s = AutoMixStructure.emptyStructure(startSec: 0, endSec: 2)
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        XCTAssertTrue(json.contains("\"bpm\":null"))
        XCTAssertTrue(json.contains("\"key\":null"))
        XCTAssertEqual(try JSONDecoder().decode(TrackStructure.self, from: Data(json.utf8)), s)
    }
}
