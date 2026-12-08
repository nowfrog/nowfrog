import XCTest
@testable import NowfrogCore

final class ShellTabTests: XCTestCase {
    func testIdsRoundTrip() {
        let all: [ShellTab] = ShellTab.groups + AppSection.allCases.map { .section($0) } + [.more, .search]
        for tab in all {
            XCTAssertEqual(ShellTab(id: tab.id), tab, tab.id)
        }
        XCTAssertEqual(ShellTab.today.id, "today")
        XCTAssertEqual(ShellTab.section(.reminders).id, "section:reminders")
        XCTAssertEqual(ShellTab.search.id, "search")
        XCTAssertEqual(ShellTab.more.id, "more")
    }

    func testUnknownIds() {
        XCTAssertNil(ShellTab(id: "weather"))
        XCTAssertNil(ShellTab(id: "section:weather"))
        XCTAssertNil(ShellTab(id: "section:"))
        XCTAssertNil(ShellTab(id: ""))
    }

    func testGroups() {
        XCTAssertEqual(ShellTab.groups, [.today, .library, .diary, .social, .life])
        XCTAssertTrue(ShellTab.life.isGroup)
        XCTAssertFalse(ShellTab.section(.music).isGroup)
        XCTAssertFalse(ShellTab.search.isGroup)
        XCTAssertFalse(ShellTab.more.isGroup)
    }
}

final class ShellPreferencesTests: XCTestCase {
    func testDefaults() {
        let p = ShellPreferences()
        XCTAssertEqual(p.tabs, [.today, .library, .life])
        XCTAssertEqual(p.launchTab, .today)
        XCTAssertNil(p.accentHex)
        XCTAssertEqual(p, ShellPreferences.default)
        XCTAssertLessThanOrEqual(ShellPreferences.defaultTabs.count, ShellPreferences.maxTabs)
        // Three chosen tabs + More + Search = five: iOS never folds tabs into its own More.
        XCTAssertEqual(ShellPreferences.maxTabs, 3)
    }

    func testAtMostThreeTabs() {
        let p = ShellPreferences(tabs: [.today, .library, .diary, .social, .life, .section(.music)])
        XCTAssertEqual(p.tabs, [.today, .library, .diary])
        XCTAssertFalse(p.canAddTab)
    }

    func testDuplicatesAndSearchAreDropped() {
        let p = ShellPreferences(tabs: [.life, .search, .more, .life, .section(.counters), .section(.counters)])
        XCTAssertEqual(p.tabs, [.life, .section(.counters)])
        XCTAssertTrue(p.canAddTab)
    }

    func testEmptyFallsBackToDefaults() {
        XCTAssertEqual(ShellPreferences(tabs: []).tabs, ShellPreferences.defaultTabs)
        XCTAssertEqual(ShellPreferences(tabs: [.search, .more]).tabs, ShellPreferences.defaultTabs)
    }

    func testLaunchTabMustBeVisible() {
        XCTAssertEqual(ShellPreferences(tabs: [.life, .library], launchTab: .today).launchTab, .life)
        XCTAssertEqual(ShellPreferences(tabs: [.life, .library], launchTab: .library).launchTab, .library)
        // Search is always in the bar.
        XCTAssertEqual(ShellPreferences(tabs: [.life], launchTab: .search).launchTab, .search)
        // So is More.
        XCTAssertEqual(ShellPreferences(tabs: [.life], launchTab: .more).launchTab, .more)
    }

    func testRemovingTheLaunchTabMovesLaunchToFirst() {
        var p = ShellPreferences(tabs: [.today, .life, .section(.reminders)], launchTab: .section(.reminders))
        XCTAssertEqual(p.launchTab, .section(.reminders))
        p.setTabs([.life, .today])
        XCTAssertEqual(p.tabs, [.life, .today])
        XCTAssertEqual(p.launchTab, .life)
        p.setLaunchTab(.social)
        XCTAssertEqual(p.launchTab, .life)
        p.setLaunchTab(.today)
        XCTAssertEqual(p.launchTab, .today)
    }

    func testHiddenGroups() {
        let p = ShellPreferences(tabs: [.today, .section(.music), .life])
        XCTAssertEqual(p.hiddenGroups, [.library, .diary, .social])
        XCTAssertEqual(ShellPreferences().hiddenGroups, [.diary, .social])
    }

    func testAccentNormalised() {
        var p = ShellPreferences()
        p.setAccent("ff9500")
        XCTAssertEqual(p.accentHex, "#FF9500")
        p.setAccent("#0a84ff")
        XCTAssertEqual(p.accentHex, "#0A84FF")
        p.setAccent("#12345")
        XCTAssertNil(p.accentHex)
        p.setAccent("red")
        XCTAssertNil(p.accentHex)
        XCTAssertEqual(ShellPreferences(accentHex: " #34c759 ").accentHex, "#34C759")
    }

    func testJSONShape() throws {
        let p = ShellPreferences(tabs: [.today, .section(.counters)], launchTab: .section(.counters), accentHex: "#FF9500")
        let data = try JSONFileStore.makeEncoder().encode(p)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["tabs"] as? [String], ["today", "section:counters"])
        XCTAssertEqual(object["launchTab"] as? String, "section:counters")
        XCTAssertEqual(object["accent"] as? String, "#FF9500")
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(ShellPreferences.self, from: data), p)
    }

    func testDecodingIsTolerant() throws {
        let json = #"{"tabs":["life","section:weather","calendar-v2","section:music","today","library","diary"],"launchTab":"section:weather","accent":"nope"}"#
        let p = try JSONFileStore.makeDecoder().decode(ShellPreferences.self, from: Data(json.utf8))
        XCTAssertEqual(p.tabs, [.life, .section(.music), .today])
        XCTAssertEqual(p.launchTab, .life)
        XCTAssertNil(p.accentHex)

        let empty = try JSONFileStore.makeDecoder().decode(ShellPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, ShellPreferences.default)
    }
}

final class ShellPreferencesStoreTests: XCTestCase {
    func folders() throws -> LocalFolders {
        let root = try makeTempDir(self)
        return LocalFolders(documents: root.appendingPathComponent("Documents"), support: root.appendingPathComponent("Support"))
    }

    func testFileLivesInDocumentsSoItIsBackedUp() throws {
        let f = try folders()
        XCTAssertEqual(ShellPreferencesStore.relativePath, "Profile/preferences.json")
        XCTAssertEqual(ShellPreferencesStore(folders: f).fileURL.path,
                       f.documents.appendingPathComponent("Profile/preferences.json").path)
    }

    func testMissingFileGivesDefaults() throws {
        XCTAssertEqual(try ShellPreferencesStore(folders: folders()).load(), .default)
    }

    func testSaveAndLoad() throws {
        let store = ShellPreferencesStore(folders: try folders())
        let p = ShellPreferences(tabs: [.section(.reminders), .life], launchTab: .life, accentHex: "#AF52DE")
        try store.save(p)
        XCTAssertEqual(try store.load(), p)
    }

    func testCorruptFileIsMovedAsideAndReported() throws {
        let f = try folders()
        let store = ShellPreferencesStore(folders: f)
        try FileManager.default.createDirectory(at: f.url(.profile), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.fileURL)
        XCTAssertThrowsError(try store.load())
        XCTAssertFalse(fileExists(store.fileURL))
        XCTAssertEqual(try store.load(), .default)
    }
}

final class AccentPaletteTests: XCTestCase {
    func testPresets() {
        let presets = AccentPalette.presets
        XCTAssertGreaterThanOrEqual(presets.count, 10)
        XCTAssertEqual(Set(presets.map(\.id)).count, presets.count)
        XCTAssertEqual(Set(presets.map(\.hex)).count, presets.count)
        for preset in presets {
            XCTAssertEqual(AccentPalette.normalize(preset.hex), preset.hex, preset.name)
        }
        // The app's own green (AccentColor asset) is the default.
        XCTAssertEqual(AccentPalette.defaultPreset.hex, "#248A3D")
        XCTAssertEqual(presets.first, AccentPalette.defaultPreset)
    }

    func testMatching() {
        XCTAssertEqual(AccentPalette.preset(for: nil), AccentPalette.defaultPreset)
        XCTAssertEqual(AccentPalette.preset(for: "#248a3d"), AccentPalette.defaultPreset)
        XCTAssertEqual(AccentPalette.preset(for: AccentPalette.presets[3].hex), AccentPalette.presets[3])
        XCTAssertNil(AccentPalette.preset(for: "#123456"))
    }

    func testRGB() {
        XCTAssertEqual(AccentPalette.rgb("#FF9500"), 0xFF9500)
        XCTAssertEqual(AccentPalette.rgb("0a84ff"), 0x0A84FF)
        XCTAssertNil(AccentPalette.rgb("#GG0000"))
        XCTAssertEqual(AccentPalette.hex(0x0A84FF), "#0A84FF")
        XCTAssertEqual(AccentPalette.hex(red: 1, green: 0.5843, blue: 0), "#FF9500")
        XCTAssertEqual(AccentPalette.hex(red: 1.2, green: -0.1, blue: 0), "#FF0000")
    }
}

final class ProfileInitialsTests: XCTestCase {
    func testInitials() {
        XCTAssertEqual(Profile.initials(of: "Andrea Mazza"), "AM")
        XCTAssertEqual(Profile.initials(of: "  andrea   de  mazza "), "AM")
        XCTAssertEqual(Profile.initials(of: "Andrea"), "A")
        XCTAssertEqual(Profile.initials(of: "élodie Ünal"), "ÉÜ")
        XCTAssertNil(Profile.initials(of: "   "))
        XCTAssertNil(Profile.initials(of: nil))
    }

    func testNameIsOptionalInTheFile() throws {
        let created = ISO8601DateFormatter().date(from: "2026-12-08T09:00:00Z")!
        var p = Profile(birth: created, birthTimeKnown: true, timeZoneId: "Europe/Rome", createdAt: created)
        XCTAssertNil(p.name)
        XCTAssertNil(p.initials)
        let old = try JSONFileStore.makeEncoder().encode(p)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("\"name\""))
        p.name = "Andrea Mazza"
        XCTAssertEqual(p.initials, "AM")
        let data = try JSONFileStore.makeEncoder().encode(p)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(Profile.self, from: data), p)
        XCTAssertNil(try JSONFileStore.makeDecoder().decode(Profile.self, from: old).name)
    }
}

final class SectionNameMatchTests: XCTestCase {
    func testMatchesNamesCaseAndAccentInsensitive() {
        XCTAssertTrue(SectionNameMatch.matches("cal", ["Calendar", "Events"]))
        XCTAssertTrue(SectionNameMatch.matches("  CALENDAR ", ["Calendar"]))
        XCTAssertTrue(SectionNameMatch.matches("memo", ["Voice Memos", "Recordings"]))
        XCTAssertTrue(SectionNameMatch.matches("spotifrog", ["Music", "Spotifrog"]))
        XCTAssertTrue(SectionNameMatch.matches("cafe", ["Café"]))
        XCTAssertTrue(SectionNameMatch.matches("look", ["Wardrobe", "Items · Looks"]))
        XCTAssertFalse(SectionNameMatch.matches("xyz", ["Music", "Spotifrog"]))
        XCTAssertFalse(SectionNameMatch.matches("   ", ["Music"]))
    }

    func testOnlyWordStartsCount() {
        // "ook" is inside "Books" but starts no word: not offered.
        XCTAssertFalse(SectionNameMatch.matches("ook", ["Books"]))
        XCTAssertTrue(SectionNameMatch.matches("show", ["TV Shows"]))
    }
}
