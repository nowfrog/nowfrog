import XCTest
@testable import NowfrogCore

final class TodayCardTests: XCTestCase {
    func testDiaryNeverAppears() {
        // Privacy rule: Journal, ExploreIT and SmileAI never show on Today, whatever the preferences say.
        for card in TodayCard.allCases {
            if let s = card.section {
                XCTAssertFalse(TodayPrivacy.excluded.contains(s), card.rawValue)
                XCTAssertTrue(TodayPrivacy.isAllowed(s), card.rawValue)
            }
        }
        XCTAssertFalse(TodayPrivacy.isAllowed(.journal))
        XCTAssertFalse(TodayPrivacy.isAllowed(.exploreit))
        XCTAssertFalse(TodayPrivacy.isAllowed(.smileai))
        XCTAssertNil(TodayCard(rawValue: "journal"))
    }

    func testDefaultOrderHasEveryCardOnce() {
        XCTAssertEqual(Set(TodayCard.defaultOrder), Set(TodayCard.allCases))
        XCTAssertEqual(TodayCard.defaultOrder.count, TodayCard.allCases.count)
        XCTAssertFalse(TodayCard.allCases.map(\.title).contains(""))
    }

    func testSectionsOfCards() {
        XCTAssertEqual(TodayCard.tvShows.section, .tvShows)
        XCTAssertEqual(TodayCard.music.section, .music)
        XCTAssertNil(TodayCard.lifeClock.section)
        XCTAssertNil(TodayCard.activity.section)
        XCTAssertNil(TodayCard.timeSpent.section)
        XCTAssertEqual(TodayCard.timeSpent.title, "Time Spent")
    }

    func testTimeSpentSlotsInAfterGamesForAnOlderFile() {
        // a today.json written before the Time Spent card: it lands after Games, the rest keeps its place
        let old = TodayCard.defaultOrder.filter { $0 != .timeSpent }
        let p = TodayPreferences(order: old, hidden: [])
        XCTAssertEqual(p.order[p.order.firstIndex(of: .games)! + 1], .timeSpent)
        XCTAssertEqual(p.order.filter { $0 != .timeSpent }, old)
    }
}

final class TodayPreferencesTests: XCTestCase {
    func testDefaults() {
        let p = TodayPreferences()
        XCTAssertEqual(p.order, TodayCard.defaultOrder)
        XCTAssertTrue(p.hidden.isEmpty)
    }

    func testVisibleFollowsOrderSkipsHiddenAndUnavailable() {
        var p = TodayPreferences(order: [.music, .calendar, .books, .reminders], hidden: [.books])
        let available: Set<TodayCard> = [.music, .calendar, .books]
        XCTAssertEqual(p.visible(available: available).prefix(2), [.music, .calendar])
        XCTAssertFalse(p.visible(available: available).contains(.books))
        XCTAssertFalse(p.visible(available: available).contains(.reminders), "no data: hidden")
        p.setHidden(.books, false)
        XCTAssertEqual(p.visible(available: available), [.music, .calendar, .books])
    }

    func testMissingCardsAreInsertedAfterTheirDefaultPredecessor() {
        // A file from an older version that did not know .counters and .activity.
        let p = TodayPreferences(order: [.reminders, .calendar], hidden: [])
        let order = p.order
        XCTAssertEqual(Set(order), Set(TodayCard.allCases))
        XCTAssertEqual(order.count, TodayCard.allCases.count)
        // The user's relative order is kept.
        XCTAssertLessThan(order.firstIndex(of: .reminders)!, order.firstIndex(of: .calendar)!)
        // A missing card lands right after the card that precedes it in the default order.
        let def = TodayCard.defaultOrder
        let i = def.firstIndex(of: .counters)!
        XCTAssertEqual(order[order.firstIndex(of: def[i - 1])! + 1], .counters)
    }

    func testDuplicatesDropped() {
        let p = TodayPreferences(order: [.music, .music, .calendar], hidden: [])
        XCTAssertEqual(p.order.filter { $0 == .music }.count, 1)
    }

    func testMove() {
        var p = TodayPreferences(order: TodayCard.defaultOrder, hidden: [])
        let first = p.order[0]
        p.move(fromOffsets: IndexSet(integer: 0), toOffset: p.order.count)
        XCTAssertEqual(p.order.last, first)
        XCTAssertEqual(Set(p.order), Set(TodayCard.allCases))
    }

    func testCodableToleratesUnknownIds() throws {
        let json = #"{"version":1,"order":["weather","music","journal","calendar"],"hidden":["books","diary"]}"#
        let p = try JSONDecoder().decode(TodayPreferences.self, from: Data(json.utf8))
        XCTAssertEqual(Set(p.order), Set(TodayCard.allCases))
        XCTAssertLessThan(p.order.firstIndex(of: .music)!, p.order.firstIndex(of: .calendar)!)
        XCTAssertEqual(p.hidden, [.books])
        let again = try JSONDecoder().decode(TodayPreferences.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(again, p)
    }

    func testCodableEmptyObjectIsDefault() throws {
        let p = try JSONDecoder().decode(TodayPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(p, TodayPreferences())
    }

    func testStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folders = LocalFolders(documents: dir.appendingPathComponent("Documents"), support: dir.appendingPathComponent("Support"))
        let store = TodayPreferencesStore(folders: folders)
        XCTAssertEqual(try store.load(), TodayPreferences())
        var p = TodayPreferences()
        p.setHidden(.shop, true)
        p.move(fromOffsets: IndexSet(integer: 3), toOffset: 0)
        try store.save(p)
        XCTAssertEqual(try store.load(), p)
        XCTAssertTrue(store.fileURL.path.hasSuffix("Profile/today.json"))
        XCTAssertEqual(TodayPreferencesStore.relativePath, "Profile/today.json")
    }
}

final class TodayConnectTests: XCTestCase {
    func testOnlyLoggedOutServicesWithoutDataOnPhone() {
        let loggedIn: [ServiceID: Bool] = [.tvfrog: false, .bookfrog: false, .halffrog: true, .frogshop: false]
        // Books has a cached library: its card shows from the mirror, so no "Connect" for it.
        let missing = TodayConnect.missing(loggedIn: loggedIn, withData: [.books])
        XCTAssertEqual(missing, [.tvfrog, .frogshop])
        XCTAssertFalse(missing.contains(.exploreit), "Diary services never appear on Today")
        XCTAssertEqual(TodayConnect.card(for: .tvfrog), .tvShows)
        XCTAssertEqual(TodayConnect.card(for: .nowfrog), .presence)
        XCTAssertNil(TodayConnect.card(for: .smileai))
    }
}
