import XCTest
@testable import NowfrogCore

final class SubscriptionMathTests: XCTestCase {
    let cal = calendar()
    var today: Date { at(2026, 12, 9, 15) }

    private func sub(_ name: String, _ amount: String, _ currency: String = "EUR", _ cycle: BillingCycle = .monthly,
                     start: Date? = nil, next: Date? = nil, remind: Int = 1, active: Bool = true) -> SubscriptionItem {
        let s = start ?? cal.startOfDay(for: at(2026, 1, 15))
        return SubscriptionItem(name: name, amount: Decimal(string: amount)!, currency: currency, cycle: cycle, startDate: s,
                            nextRenewal: next ?? s, remindDaysBefore: remind, active: active)
    }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.startOfDay(for: at(y, m, d)) }

    func testRenewalsFollowTheStartDateWithoutDrifting() {
        let start = day(2026, 1, 31)
        var d = start
        var got: [String] = []
        for _ in 0..<3 {
            d = SubscriptionMath.renewal(after: d, start: start, cycle: .monthly, calendar: cal)!
            got.append(wall(d, cal))
        }
        XCTAssertEqual(got, ["2026-02-28 00:00", "2026-03-31 00:00", "2026-04-30 00:00"])
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: day(2026, 1, 31), start: day(2026, 1, 31), cycle: .quarterly, calendar: cal), cal), "2026-04-30 00:00")
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: day(2026, 4, 30), start: day(2026, 1, 31), cycle: .quarterly, calendar: cal), cal), "2026-07-31 00:00")
        // A renewal moved by hand to another day keeps that day.
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: day(2026, 3, 1), start: day(2026, 1, 31), cycle: .quarterly, calendar: cal), cal), "2026-06-01 00:00")
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: day(2026, 12, 8), start: day(2026, 12, 1), cycle: .weekly, calendar: cal), cal), "2026-12-15 00:00")
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: day(2026, 12, 9), start: day(2026, 10, 9), cycle: .everyNMonths(2), calendar: cal), cal), "2027-02-09 00:00")
        let leap = day(2028, 2, 29)
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: leap, start: leap, cycle: .yearly, calendar: cal), cal), "2029-02-28 00:00")
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: day(2031, 2, 28), start: leap, cycle: .yearly, calendar: cal), cal), "2032-02-29 00:00")
        // Across the spring DST change the day stays the same.
        XCTAssertEqual(wall(SubscriptionMath.renewal(after: day(2026, 3, 25), start: day(2026, 3, 25), cycle: .weekly, calendar: cal), cal), "2026-04-01 00:00")
    }

    func testFirstRenewalOnOrAfterToday() {
        XCTAssertEqual(wall(SubscriptionMath.firstRenewal(start: day(2026, 1, 15), cycle: .monthly, onOrAfter: today, calendar: cal), cal), "2026-12-15 00:00")
        XCTAssertEqual(wall(SubscriptionMath.firstRenewal(start: day(2026, 1, 9), cycle: .monthly, onOrAfter: today, calendar: cal), cal), "2026-12-09 00:00")
        XCTAssertEqual(wall(SubscriptionMath.firstRenewal(start: day(2027, 3, 1), cycle: .yearly, onOrAfter: today, calendar: cal), cal), "2027-03-01 00:00")
    }

    func testAdvancePassesEveryRenewalUpToToday() {
        let s = sub("Netflix", "12.99", next: day(2026, 10, 15))
        let (moved, passed) = SubscriptionMath.advance(s, today: today, calendar: cal)
        XCTAssertEqual(passed.map { wall($0, cal) }, ["2026-10-15 00:00", "2026-11-15 00:00"])
        XCTAssertEqual(wall(moved.nextRenewal, cal), "2026-12-15 00:00")

        let dueToday = sub("Gym", "40", next: day(2026, 12, 9))
        let (m2, p2) = SubscriptionMath.advance(dueToday, today: today, calendar: cal)
        XCTAssertEqual(p2.count, 1)
        XCTAssertEqual(wall(m2.nextRenewal, cal), "2027-01-09 00:00")

        let paused = sub("Old", "5", next: day(2026, 1, 15), active: false)
        let (m3, p3) = SubscriptionMath.advance(paused, today: today, calendar: cal)
        XCTAssertEqual(p3, [])
        XCTAssertEqual(m3, paused)
    }

    func testMonthlyAndYearlyEquivalents() {
        func check(_ cycle: BillingCycle, _ amount: String, _ monthly: String, _ yearly: String, line: UInt = #line) {
            let s = sub("x", amount, "EUR", cycle)
            XCTAssertEqual(SubscriptionMath.rounded(SubscriptionMath.monthlyCost(s)), Decimal(string: monthly)!, line: line)
            XCTAssertEqual(SubscriptionMath.rounded(SubscriptionMath.yearlyCost(s)), Decimal(string: yearly)!, line: line)
        }
        check(.monthly, "9.99", "9.99", "119.88")
        check(.yearly, "120", "10", "120")
        check(.quarterly, "30", "10", "120")
        check(.weekly, "3", "13", "156")
        check(.everyNMonths(6), "60", "10", "120")
        check(.everyNMonths(0), "60", "60", "720")
        check(.yearly, "100", "8.33", "100")
    }

    func testTotalsInEuroReportMissingRates() {
        let subs = [
            sub("A", "10"),
            sub("B", "10", "usd"),
            sub("C", "5", "GBP"),
            sub("D", "100", active: false),
        ]
        let t = SubscriptionMath.totals(subs, eurPerUnit: ["USD": Decimal(string: "0.9")!])
        XCTAssertEqual(SubscriptionMath.rounded(t.monthlyEUR), 19)
        XCTAssertEqual(SubscriptionMath.rounded(t.yearlyEUR), 228)
        XCTAssertEqual(t.missingRates, ["GBP"])
        XCTAssertEqual(t.excluded, [subs[2].id])
    }

    func testUpcomingRenewals() {
        let subs = [
            sub("Later", "1", next: day(2026, 12, 20)),
            sub("Soon", "1", next: day(2026, 12, 12)),
            sub("Today", "1", next: day(2026, 12, 9)),
            sub("Also soon", "1", next: day(2026, 12, 12)),
            sub("Off", "1", next: day(2026, 12, 10), active: false),
        ]
        let up = SubscriptionMath.upcoming(subs, days: 7, today: today, calendar: cal)
        XCTAssertEqual(up.map(\.subscription.name), ["Today", "Soon", "Also soon"])
        XCTAssertEqual(up.map(\.daysAway), [0, 3, 3])
    }

    func testNotificationPlan() {
        let subs = [
            sub("Netflix", "12.99", next: day(2026, 12, 15), remind: 2),
            sub("Gym", "40", next: day(2026, 12, 10), remind: 0),
            sub("Passed", "1", next: day(2026, 12, 10), remind: 3),
            sub("Off", "1", next: day(2026, 12, 20), active: false),
            sub("Spotify", "10.5", "USD", next: day(2026, 12, 11), remind: 1),
        ]
        let plan = SubscriptionMath.notificationPlan(subs, now: today, calendar: cal)
        XCTAssertEqual(plan.map(\.title), ["Gym renews today", "Spotify renews tomorrow", "Netflix renews in 2 days"])
        XCTAssertEqual(plan.map { wall($0.at, cal) }, ["2026-12-10 09:00", "2026-12-10 09:00", "2026-12-13 09:00"])
        XCTAssertEqual(plan[0].body, "40.00 EUR · monthly")
        XCTAssertEqual(plan[1].body, "10.50 USD · monthly")
        XCTAssertEqual(plan[0].id, "subscription.\(subs[1].id.uuidString)")
    }

    func testCyclesAreReadableStrings() throws {
        for (cycle, text) in [(BillingCycle.weekly, "weekly"), (.monthly, "monthly"), (.quarterly, "quarterly"),
                              (.yearly, "yearly"), (.everyNMonths(3), "every-3-months")] {
            let data = try JSONEncoder().encode([cycle])
            XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"\(text)\"]")
            XCTAssertEqual(try JSONDecoder().decode([BillingCycle].self, from: data), [cycle])
        }
        XCTAssertThrowsError(try JSONDecoder().decode([BillingCycle].self, from: Data(#"["fortnightly"]"#.utf8)))
        XCTAssertEqual(BillingCycle.everyNMonths(2).label, "every 2 months")
    }

    func testFormatAmount() {
        XCTAssertEqual(SubscriptionMath.format(Decimal(string: "10")!), "10.00")
        XCTAssertEqual(SubscriptionMath.format(Decimal(string: "10.5")!), "10.50")
        XCTAssertEqual(SubscriptionMath.format(Decimal(string: "9.999")!), "10.00")
        XCTAssertEqual(SubscriptionMath.format(Decimal(string: "-3.2")!), "-3.20")
    }
}

final class SubscriptionStoreTests: XCTestCase {
    let cal = calendar()

    private func makeStore(_ dir: URL, _ clock: TestClock) -> SubscriptionStore {
        SubscriptionStore(directory: dir, now: clock.closure, calendar: cal)
    }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.startOfDay(for: at(y, m, d)) }

    private func draft(_ name: String, start: Date, next: Date? = nil) -> SubscriptionItem {
        SubscriptionItem(name: name, amount: Decimal(string: "12.99")!, currency: "eur", cycle: .monthly, startDate: start,
                     nextRenewal: next ?? start, remindDaysBefore: 1, category: "Video")
    }

    func testAddWritesAReadableFileAndReloads() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        let s = try await store.add(draft(" Netflix ", start: day(2026, 12, 20)))
        XCTAssertEqual(s.name, "Netflix")
        XCTAssertEqual(s.currency, "EUR")
        let text = try String(contentsOf: dir.appendingPathComponent("subscriptions.json"), encoding: .utf8)
        XCTAssertTrue(text.contains("\"amount\" : 12.99"), text)
        XCTAssertTrue(text.contains("\"cycle\" : \"monthly\""), text)

        let again = makeStore(dir, clock)
        let report = await again.load()
        XCTAssertEqual(report, LoadReport(loaded: 1, skipped: []))
        let all = await again.all()
        XCTAssertEqual(all, [s])
    }

    func testValidation() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9, 10)))
        var bad = draft("", start: day(2026, 12, 20))
        do { _ = try await store.add(bad); XCTFail() } catch LifeStoreError.invalid {}
        bad = draft("X", start: day(2026, 12, 20))
        bad.amount = -1
        do { _ = try await store.add(bad); XCTFail() } catch LifeStoreError.invalid {}
        bad.amount = 1
        bad.currency = "euro"
        do { _ = try await store.add(bad); XCTFail() } catch LifeStoreError.invalid {}
    }

    func testAnOldStartDateStartsFromTheNextRenewalWithoutBackfilling() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let s = try await store.add(draft("Netflix", start: day(2025, 3, 15)))
        XCTAssertEqual(wall(s.nextRenewal, cal), "2026-12-15 00:00")
        XCTAssertEqual(try ActivityLog(directory: dir).read().events, [])
    }

    func testRefreshLogsEachRenewalAsSpent() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        let s = try await store.add(draft("Netflix", start: day(2026, 12, 15)))
        clock.now = at(2027, 2, 16, 8)
        let events = try await store.refresh()
        XCTAssertEqual(events.map { wall($0.at, cal) }, ["2026-12-15 00:00", "2027-01-15 00:00", "2027-02-15 00:00"])
        XCTAssertEqual(events.map(\.value), Array(repeating: Decimal(string: "12.99")!, count: 3))
        XCTAssertEqual(events.map(\.kind), [.spent, .spent, .spent])
        XCTAssertEqual(events.first?.itemId, s.id.uuidString)
        let after = await store.all().first
        XCTAssertEqual(wall(after?.nextRenewal, cal), "2027-03-15 00:00")
        XCTAssertEqual(try ActivityLog(directory: dir).read().events.count, 3)
        let again = try await store.refresh()
        XCTAssertEqual(again, [])
        // Persisted.
        let reloaded = await makeStore(dir, clock).all().first
        XCTAssertEqual(wall(reloaded?.nextRenewal, cal), "2027-03-15 00:00")
    }

    func testStartingTodayCountsTodaysPayment() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let s = try await store.add(draft("Gym", start: day(2026, 12, 9)))
        XCTAssertEqual(wall(s.nextRenewal, cal), "2027-01-09 00:00")
        XCTAssertEqual(try ActivityLog(directory: dir).read().events.count, 1)
    }

    func testUpdateAndDelete() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9, 10)))
        var s = try await store.add(draft("Netflix", start: day(2026, 12, 20)))
        s.amount = Decimal(string: "15.49")!
        s.active = false
        try await store.update(s)
        let got = await store.all().first
        XCTAssertEqual(got?.amount, Decimal(string: "15.49"))
        XCTAssertEqual(got?.active, false)
        try await store.delete(s.id)
        let none = await store.all()
        XCTAssertEqual(none, [])
        do { try await store.delete(s.id); XCTFail() } catch LifeStoreError.notFound {}
    }

    func testCorruptFileIsMovedAsideAndReported() async throws {
        let dir = try makeTempDir(self)
        try Data("{ nope".utf8).write(to: dir.appendingPathComponent("subscriptions.json"))
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let report = await store.load()
        XCTAssertEqual(report.loaded, 0)
        XCTAssertEqual(report.skipped.map(\.name), ["subscriptions.json"])
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("subscriptions.json.corrupt-") }, "\(names)")
    }

    func testRatesComeFromAnOptionalFile() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        var rates = await store.rates()
        XCTAssertEqual(rates, [:])
        try Data(#"{ "usd": 0.92, "GBP": 1.17 }"#.utf8).write(to: dir.appendingPathComponent("rates.json"))
        rates = await store.rates()
        XCTAssertEqual(rates, ["USD": Decimal(string: "0.92")!, "GBP": Decimal(string: "1.17")!])
    }

    func testHandWrittenFileLoadsWithDefaults() async throws {
        let dir = try makeTempDir(self)
        let json = #"""
        { "subscriptions": [ { "id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "name": "Hand", "amount": 4.99,
          "currency": "EUR", "cycle": "every-2-months", "startDate": "2026-12-20T00:00:00Z", "nextRenewal": "2026-12-20T00:00:00Z" } ] }
        """#
        try Data(json.utf8).write(to: dir.appendingPathComponent("subscriptions.json"))
        let s = await makeStore(dir, TestClock(at(2026, 12, 9, 10))).all().first
        XCTAssertEqual(s?.cycle, .everyNMonths(2))
        XCTAssertEqual(s?.active, true)
        XCTAssertEqual(s?.remindDaysBefore, 1)
        XCTAssertEqual(s?.category, "")
        XCTAssertEqual(s?.amount, Decimal(string: "4.99"))
    }

    func testChangesStream() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9, 10)))
        var it = await store.changes().makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first, [])
        _ = try await store.add(draft("A", start: day(2026, 12, 20)))
        let second = await it.next()
        XCTAssertEqual(second?.count, 1)
    }
}
