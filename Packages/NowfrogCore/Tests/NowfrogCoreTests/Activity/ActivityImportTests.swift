import XCTest
@testable import NowfrogCore

/// Imports, first syncs and backfills are not actions: they must not light up the Activity map or Today's counts.
final class ActivityImportTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    private func event(_ section: AppSection, _ kind: ActivityKind, _ date: Date, origin: ActivityOrigin? = nil,
                       title: String = "x") -> ActivityEvent {
        ActivityEvent(section: section, kind: kind, itemId: UUID().uuidString, title: title, at: date, value: nil,
                      origin: origin)
    }

    /// `n` events, one every `every` seconds from `start`.
    private func run(_ section: AppSection, _ kind: ActivityKind, from start: Date, count n: Int,
                     every: TimeInterval) -> [ActivityEvent] {
        (0..<n).map { event(section, kind, start.addingTimeInterval(Double($0) * every)) }
    }

    // MARK: Origin in the log

    func testOriginRoundTripsAndOldLinesReadAsUserActions() throws {
        let dir = try makeTempDir(self)
        let log = ActivityLog(directory: dir)
        let t = at(2026, 9, 21, 9, 0, rome)
        try log.append([event(.shop, .created, t, origin: .import), event(.shop, .sold, t)])
        // A line written before `origin` existed.
        let old = #"{"at":"2026-09-21T07:00:00Z","id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","itemId":"1","kind":"created","section":"shop","title":"Old"}"#
        let handle = try FileHandle(forUpdating: log.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((old + "\n").utf8))
        try handle.close()

        let events = try log.read().events
        XCTAssertEqual(events.map(\.origin), [.import, nil, nil])
        XCTAssertEqual(events.map(\.isUserAction), [false, true, true])
        // A user action is written exactly as before: no `origin` key.
        let text = try String(contentsOf: log.url, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertTrue(lines[0].contains(#""origin":"import""#))
        XCTAssertFalse(lines[1].contains("origin"))
        // Unknown origins written by a later version read back as they are (and are not counted).
        let future = try JSONDecoder().decode(ActivityOrigin.self, from: Data(#""restore""#.utf8))
        XCTAssertEqual(future.rawValue, "restore")
    }

    // MARK: The 21 Sep spike, reproduced

    /// The Shop's first download logs one `created` per item at the server's `creato_il`. An inventory built by a
    /// bulk import on the PC has hundreds of items created within the same minutes: the first sync of N items used
    /// to log N actions on the import day.
    func testShopFirstSyncOfABulkImportIsNotCounted() {
        var items: [ShopItem] = []
        let base = at(2026, 9, 21, 9, 13, rome)
        for i in 1...300 {
            // About two per second, as the PC's importer wrote them.
            items.append(ShopItem(id: i, title: "Item \(i)", createdAt: ShopDate.string(base.addingTimeInterval(Double(i) * 0.5))))
        }
        // Three items added by hand on other days, and one sold.
        items.append(ShopItem(id: 1001, title: "Hand 1", createdAt: ShopDate.string(at(2026, 10, 2, 18, 0, rome))))
        items.append(ShopItem(id: 1002, title: "Hand 2", createdAt: ShopDate.string(at(2026, 10, 2, 18, 4, rome))))
        items.append(ShopItem(id: 1003, title: "Hand 3", createdAt: ShopDate.string(at(2026, 11, 7, 10, 0, rome))))
        items.append(ShopItem(id: 1004, title: "Sold", state: "venduto", createdAt: ShopDate.string(at(2026, 11, 8, 10, 0, rome)),
                              trashedAt: ShopDate.string(at(2026, 11, 20, 10, 0, rome))))
        let events = ShopActivity.events(old: nil, new: ShopSnapshot(items: items))
        XCTAssertEqual(events.count, 305)
        XCTAssertEqual(events.filter { $0.origin == .import }.count, 300)
        XCTAssertTrue(events.filter { $0.origin == .import }.allSatisfy { $0.kind == .created })

        let map = ActivityHeatmap.make(ActivityStamp.counted(events), now: at(2026, 12, 9, 15, 0, rome), calendar: rome)
        XCTAssertEqual(map.total, 5)
        XCTAssertEqual(map.max, 2)
        XCTAssertEqual(map.busiest.map { wall($0.date, rome) }, "2026-10-02 00:00")
    }

    func testShopEventIdsDoNotChangeWithTheOrigin() {
        let items = (1...30).map { ShopItem(id: $0, title: "\($0)", createdAt: "2026-09-21T07:13:\(String(format: "%02d", $0))Z") }
        let events = ShopActivity.events(old: nil, new: ShopSnapshot(items: items))
        XCTAssertEqual(events.map(\.id), items.map { ShopActivity.eventId("created:\($0.id)") })
    }

    // MARK: Retroactive rule for logs already written

    func testStoredBurstWithoutOriginIsNotCounted() {
        let t = at(2026, 9, 21, 9, 13, rome)
        var events = run(.shop, .created, from: t, count: 1760, every: 1.5)
        events += [event(.shop, .sold, at(2026, 9, 21, 18, 0, rome)), event(.reminders, .completed, at(2026, 9, 21, 19, 0, rome))]
        let kept = ActivityCounting.countable(events)
        XCTAssertEqual(kept.map(\.kind), [.sold, .completed])
    }

    func testBurstNeedsTwentyFastEventsOfOneKind() {
        let t = at(2026, 9, 21, 9, 0, rome)
        // 19 at once: below the size.
        XCTAssertEqual(ActivityCounting.countable(run(.shop, .created, from: t, count: 19, every: 0)).count, 19)
        // 20, one a second: an import.
        XCTAssertEqual(ActivityCounting.countable(run(.shop, .created, from: t, count: 20, every: 1)).count, 0)
        // Twenty articles opened one every 30 s: a person skimming, kept.
        XCTAssertEqual(ActivityCounting.countable(run(.rss, .read, from: t, count: 20, every: 30)).count, 20)
        // Two sections or two kinds interleaved are separate runs.
        let mixed = run(.shop, .created, from: t, count: 12, every: 1) + run(.books, .bookAdded, from: t, count: 12, every: 1)
        XCTAssertEqual(ActivityCounting.countable(mixed).count, 24)
    }

    func testCounterTapsAndBankLinesAreNeverABurst() {
        let t = at(2026, 9, 21, 9, 0, rome)
        // Tapping a counter fast is the point of a counter.
        XCTAssertEqual(ActivityCounting.countable(run(.counters, .counted, from: t, count: 60, every: 0.5)).count, 60)
        // Bank lines carry the day only: many share midnight, each is a real payment on that day.
        let midnight = rome.startOfDay(for: t)
        XCTAssertEqual(ActivityCounting.countable(run(.finance, .spent, from: midnight, count: 25, every: 0)).count, 25)
    }

    func testMarkedEventsAreNeverCounted() {
        let t = at(2026, 9, 21, 9, 0, rome)
        let events = [event(.rss, .created, t, origin: .import), event(.presence, .measured, t, origin: .sync),
                      event(.rss, .read, t)]
        XCTAssertEqual(ActivityCounting.countable(events).map(\.kind), [.read])
    }

    func testBurstsKeepTheOrderAndThePeopleAround() {
        let t = at(2026, 9, 21, 9, 0, rome)
        let before = event(.shop, .created, t.addingTimeInterval(-600))
        let after = event(.shop, .created, t.addingTimeInterval(600))
        let burst = run(.shop, .created, from: t, count: 40, every: 0.2)
        let kept = ActivityCounting.countable([after] + burst + [before])
        XCTAssertEqual(kept.map(\.id), [after.id, before.id])
    }

    // MARK: Sources

    func testBookBackfillAddedIsAnImportButDatesAreKept() {
        var a = Book(id: "a")
        a.title = "A"
        a.added = Date(timeIntervalSince1970: 1_700_000_000)
        a.startedAt = Date(timeIntervalSince1970: 1_700_100_000)
        a.finishedAt = Date(timeIntervalSince1970: 1_700_200_000)
        let events = BookActivity.backfill(books: [a], existing: [])
        XCTAssertEqual(events.map(\.kind), [.bookAdded, .bookStarted, .bookFinished])
        XCTAssertEqual(events.map(\.origin), [.import, nil, nil])
    }

    // MARK: Today

    func testTodayCountsLeaveImportsOut() {
        let now = at(2026, 9, 21, 20, 0, rome)
        var events = run(.shop, .created, from: at(2026, 9, 21, 9, 0, rome), count: 50, every: 1)
        events.append(event(.rss, .created, at(2026, 9, 21, 10, 0, rome), origin: .import))
        events.append(event(.reminders, .completed, at(2026, 9, 21, 11, 0, rome)))
        let recent = TodayActivity.recent(events, now: now, calendar: rome, days: 7)
        XCTAssertEqual(recent.map(\.kind), [.completed])
        XCTAssertEqual(TodayActivity.summary(recent, now: now, calendar: rome).today, 1)
    }
}
