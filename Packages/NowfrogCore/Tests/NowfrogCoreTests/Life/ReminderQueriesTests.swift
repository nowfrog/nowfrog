import XCTest
@testable import NowfrogCore

final class ReminderQueriesTests: XCTestCase {
    let cal = calendar()
    let home = ReminderList(name: "Home", order: 0)
    let work = ReminderList(name: "Work", order: 1)
    // Wednesday 9 December 2026, 15:00 in Rome.
    var now: Date { at(2026, 12, 9, 15) }

    private func r(_ title: String, list: ReminderList? = nil, due: DueDate? = nil, flagged: Bool = false,
                   completed: Date? = nil, order: Int = 0) -> Reminder {
        Reminder(listId: (list ?? home).id, title: title, due: due, flagged: flagged, completedAt: completed, order: order)
    }
    private func allDay(_ y: Int, _ m: Int, _ d: Int) -> DueDate { DueDate(date: cal.startOfDay(for: at(y, m, d)), hasTime: false) }
    private func timed(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> DueDate { DueDate(date: at(y, m, d, h, min), hasTime: true) }

    var sample: [Reminder] {
        [
            r("overdue all-day", due: allDay(2026, 12, 7)),
            r("this morning", due: timed(2026, 12, 9, 9)),
            r("tonight", list: work, due: timed(2026, 12, 9, 21), flagged: true),
            r("today all-day", due: allDay(2026, 12, 9), order: 2),
            r("tomorrow", due: timed(2026, 12, 10, 8)),
            r("next week", list: work, due: allDay(2026, 12, 16)),
            r("someday", flagged: true, order: 1),
            r("done", due: timed(2026, 12, 9, 10), flagged: true, completed: at(2026, 12, 9, 11)),
            r("done earlier", list: work, completed: at(2026, 12, 1, 11)),
        ]
    }

    func testTodayHasOverdueAndTodayNotCompleted() {
        let titles = ReminderQueries.today(sample, now: now, calendar: cal).map(\.title)
        XCTAssertEqual(titles, ["overdue all-day", "today all-day", "this morning", "tonight"])
    }

    func testScheduledIsGroupedByDay() {
        let groups = ReminderQueries.scheduled(sample, calendar: cal)
        XCTAssertEqual(groups.map { wall($0.day, cal) }, ["2026-12-07 00:00", "2026-12-09 00:00", "2026-12-10 00:00", "2026-12-16 00:00"])
        XCTAssertEqual(groups[1].reminders.map(\.title), ["today all-day", "this morning", "tonight"])
    }

    func testFlaggedAllAndCompleted() {
        XCTAssertEqual(ReminderQueries.flagged(sample).map(\.title).sorted(), ["someday", "tonight"])
        XCTAssertEqual(ReminderQueries.all(sample).count, 7)
        XCTAssertEqual(ReminderQueries.completed(sample).map(\.title), ["done", "done earlier"])
    }

    func testListContentsFollowTheirOrder() {
        let titles = ReminderQueries.inList(home.id, sample).map(\.title)
        XCTAssertEqual(titles, ["overdue all-day", "this morning", "tomorrow", "someday", "today all-day"])
    }

    func testCounts() {
        let counts = ReminderQueries.counts(sample, now: now, calendar: cal)
        XCTAssertEqual(counts[.today], 4)
        XCTAssertEqual(counts[.scheduled], 6)
        XCTAssertEqual(counts[.flagged], 2)
        XCTAssertEqual(counts[.all], 7)
        XCTAssertEqual(counts[.completed], 2)
    }

    func testOverdue() {
        XCTAssertTrue(ReminderQueries.isOverdue(r("x", due: timed(2026, 12, 9, 14, 59)), now: now, calendar: cal))
        XCTAssertFalse(ReminderQueries.isOverdue(r("x", due: timed(2026, 12, 9, 15, 1)), now: now, calendar: cal))
        XCTAssertFalse(ReminderQueries.isOverdue(r("x", due: allDay(2026, 12, 9)), now: now, calendar: cal))
        XCTAssertTrue(ReminderQueries.isOverdue(r("x", due: allDay(2026, 12, 8)), now: now, calendar: cal))
        XCTAssertFalse(ReminderQueries.isOverdue(r("x", due: allDay(2026, 12, 8), completed: now), now: now, calendar: cal))
    }

    func testNotificationPlanTakesTheNextSixtyTimedReminders() {
        var many: [Reminder] = []
        for i in 0..<70 {
            many.append(r("r\(i)", due: timed(2026, 12, 10 + i / 24, i % 24)))
        }
        let s = sample
        many += s
        let plan = ReminderQueries.notificationPlan(many, lists: [home, work], now: now, limit: 60)
        XCTAssertEqual(plan.count, 60)
        XCTAssertEqual(plan.first?.title, "tonight")
        XCTAssertEqual(plan.first?.body, "Work")
        XCTAssertEqual(plan.first?.id, "reminder.\(s[2].id.uuidString)")
        XCTAssertEqual(plan.map(\.at), plan.map(\.at).sorted())
        XCTAssertFalse(plan.contains { $0.title == "this morning" || $0.title == "done" || $0.title == "today all-day" })
    }

    func testNotificationBodyPrefersNotesAndTiesAreStable() {
        var a = r("a", due: timed(2026, 12, 10, 9))
        a.notes = "Buy oat milk"
        let b = r("b", due: timed(2026, 12, 10, 9))
        let c = r("c", due: timed(2026, 12, 10, 9))
        let plan = ReminderQueries.notificationPlan([c, a, b], lists: [home], now: now, limit: 60)
        XCTAssertEqual(plan.map(\.title), ["c", "a", "b"])
        XCTAssertEqual(plan[1].body, "Buy oat milk")
        XCTAssertEqual(ReminderQueries.notificationPlan([a], lists: [home], now: now, limit: 0), [])
    }
}
