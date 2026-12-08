import XCTest
@testable import NowfrogCore

final class CounterStatsTests: XCTestCase {
    let cal = calendar()
    // Wednesday 9 December 2026, 15:00 in Rome.
    var now: Date { at(2026, 12, 9, 15) }

    private func ev(_ d: Date, _ delta: Int = 1) -> CounterEvent { CounterEvent(at: d, delta: delta) }

    func testTodayWeekMonthAndAllTime() {
        let events = [
            ev(at(2026, 11, 30, 9), 5),      // Monday of the previous week, previous month
            ev(at(2026, 12, 6, 23, 30)),     // Sunday: previous week (weeks start on Monday)
            ev(at(2026, 12, 7, 10)),         // Monday: this week
            ev(at(2026, 12, 9, 0, 10), 2),   // today
            ev(at(2026, 12, 9, 14), -1),     // today
        ]
        XCTAssertEqual(CounterStats.today(events, now: now, calendar: cal), 1)
        XCTAssertEqual(CounterStats.thisWeek(events, now: now, calendar: cal), 2)
        XCTAssertEqual(CounterStats.thisMonth(events, now: now, calendar: cal), 3)
        XCTAssertEqual(CounterStats.allTime(events), 8)
    }

    func testWeekStartsOnMondayWhateverTheCalendarSays() {
        var sundayFirst = cal
        sundayFirst.firstWeekday = 1
        let events = [ev(at(2026, 12, 6, 10)), ev(at(2026, 12, 7, 10))]
        XCTAssertEqual(CounterStats.thisWeek(events, now: now, calendar: sundayFirst), 1)
        // On a Sunday the week is the six days before it plus Sunday itself.
        let sunday = at(2026, 12, 13, 20)
        XCTAssertEqual(CounterStats.thisWeek(events + [ev(at(2026, 12, 13, 9))], now: sunday, calendar: sundayFirst), 2)
    }

    func testDaysFollowTheInjectedZone() {
        // 23:30 UTC on 8 December is already 9 December in Rome.
        let late = Date(timeIntervalSince1970: 1_796_772_600) // 2026-12-08T23:30:00Z
        XCTAssertEqual(CounterStats.today([ev(late)], now: now, calendar: calendar("Europe/Rome")), 1)
        XCTAssertEqual(CounterStats.today([ev(late)], now: at(2026, 12, 9, 15, 0, calendar("UTC")), calendar: calendar("UTC")), 0)
    }

    func testCurrentStreakDoesNotBreakBeforeTodayIsDone() {
        let days = [5, 6, 7, 8].map { ev(at(2026, 12, $0, 9)) }
        XCTAssertEqual(CounterStats.currentStreak(days, goal: nil, now: now, calendar: cal), 4)
        XCTAssertEqual(CounterStats.currentStreak(days + [ev(at(2026, 12, 9, 8))], goal: nil, now: now, calendar: cal), 5)
        // A missed yesterday breaks it.
        let gap = [5, 6, 7].map { ev(at(2026, 12, $0, 9)) }
        XCTAssertEqual(CounterStats.currentStreak(gap, goal: nil, now: now, calendar: cal), 0)
        XCTAssertEqual(CounterStats.currentStreak([], goal: nil, now: now, calendar: cal), 0)
    }

    func testStreaksUseTheDailyGoalAndNetTotals() {
        let events = [
            ev(at(2026, 12, 6, 9), 3),
            ev(at(2026, 12, 7, 9), 2),                            // below the goal
            ev(at(2026, 12, 8, 9), 4),
            ev(at(2026, 12, 9, 9)), ev(at(2026, 12, 9, 10), -1),  // nets to zero
        ]
        XCTAssertEqual(CounterStats.currentStreak(events, goal: 3, now: now, calendar: cal), 1)
        XCTAssertEqual(CounterStats.bestStreak(events, goal: 3, calendar: cal), 1)
        XCTAssertEqual(CounterStats.currentStreak(events, goal: nil, now: now, calendar: cal), 3)
        XCTAssertEqual(CounterStats.bestStreak(events, goal: nil, calendar: cal), 3)
        // A goal of zero or less behaves like no goal.
        XCTAssertEqual(CounterStats.bestStreak(events, goal: 0, calendar: cal), 3)
    }

    func testBestStreakAcrossMonthsAndDST() {
        // Rome springs forward on 29 March 2026: that day has 23 hours.
        var events = (25...31).map { ev(at(2026, 3, $0, 9)) }
        events += (1...3).map { ev(at(2026, 4, $0, 23, 50)) }
        events += [ev(at(2026, 4, 10, 9))]
        XCTAssertEqual(CounterStats.bestStreak(events, goal: nil, calendar: cal), 10)
        // Autumn back (25 October 2026: 25 hours).
        let autumn = (24...27).map { ev(at(2026, 10, $0, 0, 30)) }
        XCTAssertEqual(CounterStats.bestStreak(autumn, goal: nil, calendar: cal), 4)
        XCTAssertEqual(CounterStats.currentStreak(autumn, goal: nil, now: at(2026, 10, 28, 9), calendar: cal), 4)
    }

    func testSeriesIsZeroFilledOldestFirstAndEndsToday() {
        let events = [ev(at(2026, 12, 3, 9), 2), ev(at(2026, 12, 9, 9)), ev(at(2026, 11, 1, 9), 7)]
        let s = CounterStats.series(events, days: 7, now: now, calendar: cal)
        XCTAssertEqual(s.map(\.total), [2, 0, 0, 0, 0, 0, 1])
        XCTAssertEqual(s.map { wall($0.day, cal) }.first, "2026-12-03 00:00")
        XCTAssertEqual(s.map { wall($0.day, cal) }.last, "2026-12-09 00:00")
        XCTAssertEqual(CounterStats.series(events, days: 0, now: now, calendar: cal), [])
    }

    func testSeriesAcrossDSTHasOneEntryPerDay() {
        let s = CounterStats.series([], days: 5, now: at(2026, 3, 31, 9), calendar: cal)
        XCTAssertEqual(s.map { wall($0.day, cal) }, ["2026-03-27 00:00", "2026-03-28 00:00", "2026-03-29 00:00",
                                                    "2026-03-30 00:00", "2026-03-31 00:00"])
    }

    func testRecordDayIsTheHighestEarliestDay() {
        let events = [ev(at(2026, 12, 1, 9), 3), ev(at(2026, 12, 2, 9), 4), ev(at(2026, 12, 3, 9), 4)]
        let r = CounterStats.recordDay(events, calendar: cal)
        XCTAssertEqual(r?.total, 4)
        XCTAssertEqual(wall(r?.day, cal), "2026-12-02 00:00")
        XCTAssertNil(CounterStats.recordDay([], calendar: cal))
        XCTAssertNil(CounterStats.recordDay([ev(at(2026, 12, 1, 9), -2)], calendar: cal))
    }

    func testHugeDeltasSaturateInsteadOfTrapping() {
        let events = [ev(at(2026, 12, 9, 9), Int.max), ev(at(2026, 12, 9, 10), Int.max), ev(at(2026, 12, 8, 9), Int.min)]
        XCTAssertEqual(CounterStats.today(events, now: now, calendar: cal), Int.max)
        XCTAssertEqual(CounterStats.allTime(events + [ev(at(2026, 12, 7, 9), Int.min)]), Int.min) // max, max (saturated), +min = -1, +min saturates
        _ = CounterStats.summary(Counter(name: "x", events: events), now: now, calendar: cal)
    }

    func testSummaryCollectsEverything() {
        let c = Counter(name: "Coffee", dailyGoal: nil, events: [ev(at(2026, 12, 8, 9)), ev(at(2026, 12, 9, 9), 2)])
        let s = CounterStats.summary(c, now: now, calendar: cal)
        XCTAssertEqual(s.today, 2)
        XCTAssertEqual(s.week, 3)
        XCTAssertEqual(s.month, 3)
        XCTAssertEqual(s.allTime, 3)
        XCTAssertEqual(s.currentStreak, 2)
        XCTAssertEqual(s.bestStreak, 2)
        XCTAssertEqual(s.record?.total, 2)
    }
}
