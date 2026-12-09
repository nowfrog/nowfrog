import XCTest
@testable import NowfrogCore

final class ActivityHeatmapTests: XCTestCase {
    let rome: Calendar = {
        var c = calendar("Europe/Rome")
        c.firstWeekday = 2 // Monday
        return c
    }()

    private func stamp(_ section: AppSection, _ date: Date, kind: ActivityKind = .created, title: String? = nil,
                       count: Int = 1) -> ActivityStamp {
        ActivityStamp(section: section, kind: kind, title: title, at: date, count: count)
    }

    private func day(_ map: ActivityHeatmap, _ date: Date) -> ActivityHeatmap.Day? {
        map.weeks.joined().compactMap { $0 }.first { $0.date == rome.startOfDay(for: date) }
    }

    // MARK: Grid

    func testEmptyGridCoversAYearOfWeeksEndingToday() {
        let now = at(2026, 12, 9, 15, 0, rome) // a Wednesday
        let map = ActivityHeatmap.make([], now: now, calendar: rome)
        XCTAssertEqual(map.weeks.count, 53)
        XCTAssertTrue(map.weeks.allSatisfy { $0.count == 7 })
        XCTAssertEqual(map.total, 0)
        XCTAssertEqual(map.activeDays, 0)
        XCTAssertNil(map.busiest)
        let days = map.weeks.joined().compactMap { $0 }
        XCTAssertTrue(days.allSatisfy { $0.count == 0 && $0.level == 0 })
        // Columns start on the calendar's first weekday (Monday here).
        XCTAssertEqual(rome.component(.weekday, from: map.weeks[0][0]!.date), 2)
        // The last column is this week: Mon, Tue, Wed (today), then nothing in the future.
        XCTAssertEqual(map.weeks[52].prefix(3).compactMap { $0 }.map { wall($0.date, rome) },
                       ["2026-12-07 00:00", "2026-12-08 00:00", "2026-12-09 00:00"])
        XCTAssertTrue(map.weeks[52].suffix(4).allSatisfy { $0 == nil })
        XCTAssertEqual(days.count, 52 * 7 + 3)
        XCTAssertEqual(map.firstDay, map.weeks[0][0]!.date)
    }

    func testSundayFirstCalendar() {
        var us = calendar("America/New_York")
        us.firstWeekday = 1
        let now = at(2026, 12, 9, 15, 0, us)
        let map = ActivityHeatmap.make([], now: now, calendar: us)
        XCTAssertEqual(us.component(.weekday, from: map.weeks[0][0]!.date), 1)
        XCTAssertEqual(map.weeks[52].compactMap { $0 }.count, 4) // Sun … Wed
        XCTAssertEqual(ActivityHeatmap.weekdayOrder(us), [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(ActivityHeatmap.weekdayOrder(rome), [2, 3, 4, 5, 6, 7, 1])
    }

    func testEveryDayAppearsOnceAcrossBothDSTChanges() {
        let now = at(2026, 12, 9, 15, 0, rome)
        let map = ActivityHeatmap.make([], now: now, calendar: rome)
        let days = map.weeks.joined().compactMap { $0 }.map(\.date)
        XCTAssertEqual(Set(days).count, days.count)
        for (a, b) in zip(days, days.dropFirst()) {
            XCTAssertEqual(rome.dateComponents([.day], from: a, to: b).day, 1, wall(a, rome))
            XCTAssertEqual(rome.component(.hour, from: b), 0)
        }
        // 2026-03-29 (23 h) and 2026-10-25 (25 h) are both in.
        XCTAssertTrue(days.contains(at(2026, 3, 29, 0, 0, rome)))
        XCTAssertTrue(days.contains(at(2026, 10, 25, 0, 0, rome)))
    }

    // MARK: Bucketing

    func testLocalDayBoundaries() {
        let now = at(2026, 12, 9, 15, 0, rome)
        let utc = calendar("UTC")
        let stamps = [
            stamp(.books, at(2026, 12, 7, 23, 59, rome)),
            stamp(.books, at(2026, 12, 8, 0, 1, rome)),
            // 23:30 UTC on the 8th is 00:30 on the 9th in Rome.
            stamp(.games, at(2026, 12, 8, 23, 30, utc)),
        ]
        let map = ActivityHeatmap.make(stamps, now: now, calendar: rome)
        XCTAssertEqual(day(map, at(2026, 12, 7, 12, 0, rome))?.count, 1)
        XCTAssertEqual(day(map, at(2026, 12, 8, 12, 0, rome))?.count, 1)
        XCTAssertEqual(day(map, at(2026, 12, 9, 12, 0, rome))?.count, 1)
        XCTAssertEqual(map.total, 3)
        XCTAssertEqual(map.activeDays, 3)
    }

    func testLateEveningOnDSTDaysStaysOnThatDay() {
        let now = at(2026, 12, 9, 15, 0, rome)
        let stamps = [
            stamp(.movies, at(2026, 3, 29, 23, 30, rome)),
            stamp(.movies, at(2026, 3, 29, 3, 30, rome)),   // just after the jump
            stamp(.tvShows, at(2026, 10, 25, 23, 30, rome)),
            stamp(.tvShows, at(2026, 10, 25, 2, 30, rome)), // inside the repeated hour
        ]
        let map = ActivityHeatmap.make(stamps, now: now, calendar: rome)
        XCTAssertEqual(day(map, at(2026, 3, 29, 12, 0, rome))?.count, 2)
        XCTAssertEqual(day(map, at(2026, 3, 30, 12, 0, rome))?.count, 0)
        XCTAssertEqual(day(map, at(2026, 10, 25, 12, 0, rome))?.count, 2)
        XCTAssertEqual(day(map, at(2026, 10, 26, 12, 0, rome))?.count, 0)
    }

    func testStampCountsAddUpAndOutOfRangeIsIgnored() {
        let now = at(2026, 12, 9, 15, 0, rome)
        let stamps = [
            stamp(.music, at(2026, 12, 1, 9, 0, rome), kind: .listened, count: 12),
            stamp(.music, at(2026, 12, 1, 21, 0, rome), kind: .listened, count: 3),
            stamp(.books, at(2025, 1, 1, 9, 0, rome)),      // before the grid
            stamp(.books, at(2026, 12, 12, 9, 0, rome)),    // after today
        ]
        let map = ActivityHeatmap.make(stamps, now: now, calendar: rome)
        XCTAssertEqual(day(map, at(2026, 12, 1, 12, 0, rome))?.count, 15)
        XCTAssertEqual(map.total, 15)
        XCTAssertEqual(map.activeDays, 1)
        XCTAssertEqual(map.busiest?.date, at(2026, 12, 1, 0, 0, rome))
    }

    func testTheDiaryIsNeverCounted() {
        let now = at(2026, 12, 9, 15, 0, rome)
        let d = at(2026, 12, 9, 9, 0, rome)
        let stamps = [stamp(.journal, d), stamp(.exploreit, d), stamp(.smileai, d), stamp(.counters, d, kind: .counted)]
        let map = ActivityHeatmap.make(stamps, now: now, calendar: rome)
        XCTAssertEqual(map.total, 1)
        let b = ActivityHeatmap.breakdown(stamps, day: d, calendar: rome)
        XCTAssertEqual(b.map(\.section), [.counters])
        XCTAssertEqual(b.first?.count, 1)
    }

    func testStampsFromEventsKeepSectionKindTitleAndTime() {
        let e = ActivityEvent(section: .books, kind: .read, itemId: "b1", title: "Dune", at: at(2026, 12, 9, 8, 0, rome), value: 20)
        let s = ActivityStamp(e)
        XCTAssertEqual(s, stamp(.books, at(2026, 12, 9, 8, 0, rome), kind: .read, title: "Dune"))
    }

    // MARK: Levels

    func testLevels() {
        let now = at(2026, 12, 9, 15, 0, rome)
        let stamps = [
            stamp(.books, at(2026, 12, 1, 9, 0, rome), count: 1),
            stamp(.books, at(2026, 12, 2, 9, 0, rome), count: 4),
            stamp(.books, at(2026, 12, 3, 9, 0, rome), count: 200), // an import burst
        ]
        let map = ActivityHeatmap.make(stamps, now: now, calendar: rome)
        XCTAssertEqual(map.max, 200)
        XCTAssertEqual(map.level(0), 0)
        XCTAssertEqual(map.level(200), 4)
        XCTAssertGreaterThanOrEqual(map.level(1), 1)
        // Monotonic, and an ordinary day still shows up next to the burst.
        var last = 0
        for c in 0...200 {
            let l = map.level(c)
            XCTAssertGreaterThanOrEqual(l, last)
            XCTAssertTrue((0...4).contains(l))
            last = l
        }
        XCTAssertGreaterThanOrEqual(map.level(4), 2)
        XCTAssertEqual(day(map, at(2026, 12, 3, 12, 0, rome))?.level, 4)

        let single = ActivityHeatmap.make([stamp(.books, at(2026, 12, 1, 9, 0, rome))], now: now, calendar: rome)
        XCTAssertEqual(single.level(1), 4)
    }

    // MARK: Labels

    func testMonthLabelsSitWhereTheWeekStartsANewMonth() {
        let now = at(2026, 12, 9, 15, 0, rome)
        let map = ActivityHeatmap.make([], now: now, calendar: rome)
        XCTAssertFalse(map.months.isEmpty)
        for label in map.months {
            let top = map.weeks[label.column][0]!.date
            XCTAssertEqual(rome.component(.month, from: top), rome.component(.month, from: label.month))
            XCTAssertEqual(rome.component(.day, from: label.month), 1)
            if label.column > 0 {
                let previous = map.weeks[label.column - 1][0]!.date
                XCTAssertNotEqual(rome.component(.month, from: previous), rome.component(.month, from: top))
            }
        }
        // Never two labels on top of each other.
        for (a, b) in zip(map.months, map.months.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.column - a.column, 3)
        }
        // The week of Mon 30 Nov is still November's column: December's label goes on the week of Mon 7 Dec.
        XCTAssertEqual(map.months.last.map { wall($0.month, rome) }, "2026-12-01 00:00")
        XCTAssertEqual(map.months.last.map { wall(map.weeks[$0.column][0]!.date, rome) }, "2026-12-07 00:00")
    }

    // MARK: Breakdown

    func testBreakdownBySectionBusiestFirstWithKindsAndTitles() {
        let d = at(2026, 12, 9, 9, 0, rome)
        let stamps = [
            stamp(.tvShows, d, kind: .watched, title: "Severance"),
            stamp(.tvShows, d.addingTimeInterval(60), kind: .watched, title: "Severance"),
            stamp(.tvShows, d.addingTimeInterval(120), kind: .watched, title: "Andor"),
            stamp(.finance, d, kind: .spent, title: "Groceries"),
            stamp(.music, d, kind: .listened, count: 2),
            stamp(.books, at(2026, 12, 8, 9, 0, rome), kind: .read, title: "Yesterday"),
        ]
        let rows = ActivityHeatmap.breakdown(stamps, day: d, calendar: rome)
        XCTAssertEqual(rows.map(\.section), [.tvShows, .music, .finance])
        XCTAssertEqual(rows.map(\.count), [3, 2, 1])
        XCTAssertEqual(rows[0].kinds.map(\.kind), [.watched])
        XCTAssertEqual(rows[0].kinds.map(\.count), [3])
        XCTAssertEqual(rows[0].titles, ["Severance", "Andor"])
        XCTAssertEqual(rows[1].titles, [])
    }

    // MARK: Batches (Music's plays)

    func testDailyStampsGroupByLocalDayAtNoon() {
        let times = [
            at(2026, 3, 28, 23, 50, rome),
            at(2026, 3, 29, 0, 10, rome),
            at(2026, 3, 29, 23, 59, rome), // the 23-hour day
            at(2026, 3, 30, 0, 0, rome),
        ]
        let stamps = ActivityStamp.daily(times.shuffled(), section: .music, kind: .listened, calendar: rome)
        XCTAssertEqual(stamps.map { wall($0.at, rome) }, ["2026-03-28 12:00", "2026-03-29 12:00", "2026-03-30 12:00"])
        XCTAssertEqual(stamps.map(\.count), [1, 2, 1])
        XCTAssertTrue(stamps.allSatisfy { $0.section == .music && $0.kind == .listened && $0.title == nil })
        let map = ActivityHeatmap.make(stamps, now: at(2026, 4, 1, 12, 0, rome), calendar: rome)
        XCTAssertEqual(day(map, at(2026, 3, 29, 12, 0, rome))?.count, 2)
        XCTAssertEqual(map.total, 4)
    }
}
