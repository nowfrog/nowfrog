import XCTest
@testable import NowfrogCore

final class CalendarQueriesTests: XCTestCase {
    let rome = calendar("Europe/Rome")
    let home = EventCalendar(id: testCalendarID, name: "Home")

    private func dayString(_ d: Date) -> String { String(wall(d).prefix(10)) }

    // MARK: Grids

    func testMonthGridAndWeekStartOnTheCalendarsFirstWeekday() {
        var monday = rome
        monday.firstWeekday = 2
        let grid = CalendarQueries.monthGrid(for: at(2026, 12, 15), calendar: monday)
        XCTAssertEqual(grid.count, 42)
        XCTAssertEqual(wall(grid.first!), "2026-11-30 00:00")
        XCTAssertEqual(wall(grid.last!), "2027-01-10 00:00")
        var sunday = rome
        sunday.firstWeekday = 1
        XCTAssertEqual(wall(CalendarQueries.monthGrid(for: at(2026, 12, 15), calendar: sunday).first!), "2026-11-29 00:00")
        XCTAssertEqual(wall(CalendarQueries.monthGrid(for: at(2027, 2, 14), calendar: monday).first!), "2027-02-01 00:00")
        // March 2026 changes to summer time: every cell is still a different midnight.
        let march = CalendarQueries.monthGrid(for: at(2026, 3, 10), calendar: monday)
        XCTAssertTrue(march.allSatisfy { wall($0).hasSuffix("00:00") })
        XCTAssertEqual(Set(march).count, 42)

        let week = CalendarQueries.week(containing: at(2026, 12, 13, 23), calendar: monday)
        XCTAssertEqual(week.map(dayString), ["2026-12-07", "2026-12-08", "2026-12-09", "2026-12-10", "2026-12-11", "2026-12-12", "2026-12-13"])
        XCTAssertEqual(CalendarQueries.week(containing: at(2026, 12, 13, 23), calendar: sunday).map(dayString).first, "2026-12-13")
    }

    // MARK: Days, reminders and the agenda

    func testADayShowsAllDayItemsOnTopAndTheRestByTime() {
        let trip = allDayEvent(EventDay(2026, 12, 13), EventDay(2026, 12, 15), title: "Trip")
        let lunch = timedEvent(at(2026, 12, 14, 13), 60, title: "Lunch")
        let party = timedEvent(at(2026, 12, 13, 22), 4 * 60, title: "Party")
        let hidden = EventCalendar(name: "Hidden", isHidden: true)
        let secret = timedEvent(at(2026, 12, 14, 9), 60, title: "Secret", calendarId: hidden.id)
        let occ = CalendarQueries.visibleOccurrences([trip, lunch, party, secret], calendars: [home, hidden],
                                                     from: at(2026, 12, 14, 0), to: at(2026, 12, 15, 0), calendar: rome)
        XCTAssertEqual(occ.map(\.event.title), ["Trip", "Party", "Lunch"])

        let list = UUID()
        let milk = Reminder(listId: list, title: "Milk", due: DueDate(date: at(2026, 12, 14, 0), hasTime: false))
        let call = Reminder(listId: list, title: "Call", due: DueDate(date: at(2026, 12, 14, 11), hasTime: true),
                            completedAt: at(2026, 12, 14, 11, 5))
        let other = Reminder(listId: list, title: "Other day", due: DueDate(date: at(2026, 12, 15, 0), hasTime: false))
        let undated = Reminder(listId: list, title: "Undated")
        let reminders = [milk, call, other, undated]
        XCTAssertEqual(CalendarQueries.remindersDue(reminders, from: at(2026, 12, 14, 0), to: at(2026, 12, 15, 0)).map(\.title),
                       ["Milk", "Call"])

        let items = CalendarQueries.dayItems(on: at(2026, 12, 14, 15), occurrences: occ, reminders: reminders, calendar: rome)
        XCTAssertEqual(wall(items.day), "2026-12-14 00:00")
        XCTAssertEqual(items.allDay.map(\.title), ["Trip", "Milk"])
        XCTAssertEqual(items.timed.map(\.title), ["Party", "Call", "Lunch"], "completed reminders stay, ticked")
        XCTAssertEqual(items.all.map(\.id), items.allDay.map(\.id) + items.timed.map(\.id))
        XCTAssertEqual(items.timed[1].id, "reminder:\(call.id.uuidString)")
        XCTAssertTrue(items.allDay[1].isAllDay)
    }

    func testAgendaGroupsByDayAndSkipsEmptyDays() {
        let trip = allDayEvent(EventDay(2026, 12, 14), EventDay(2026, 12, 15), title: "Trip")
        let gym = timedEvent(at(2026, 12, 14, 7), 60, title: "Gym", EventRecurrence(unit: .week))
        let from = at(2026, 12, 14, 0), to = at(2026, 12, 28, 0)
        let occ = CalendarQueries.visibleOccurrences([gym, trip], calendars: [home], from: from, to: to, calendar: rome)
        let rent = Reminder(listId: UUID(), title: "Pay rent", due: DueDate(date: at(2026, 12, 17, 0), hasTime: false))
        let days = CalendarQueries.agenda(occurrences: occ, reminders: [rent], from: from, days: 14, calendar: rome)
        XCTAssertEqual(days.map { dayString($0.day) }, ["2026-12-14", "2026-12-15", "2026-12-17", "2026-12-21"])
        XCTAssertEqual(days.map { $0.all.map(\.title) }, [["Trip", "Gym"], ["Trip"], ["Pay rent"], ["Gym"]])
    }

    // MARK: Timeline layout

    private func entry(_ title: String, _ start: Date, _ minutes: Int) -> CalendarEntry {
        let e = timedEvent(start, minutes, title: title)
        return .event(EventExpansion.occurrence(of: e, on: EventDay(start, in: rome), calendar: rome)!)
    }

    private func render(_ entries: [CalendarEntry], day: Date) -> [String] {
        let titles = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.title) })
        return CalendarQueries.layout(entries, day: day, calendar: rome)
            .map { "\(titles[$0.id]!) \($0.startMinute)-\($0.endMinute) \($0.column)/\($0.columns)" }
    }

    func testOverlappingEventsGoSideBySide() {
        let entries = [
            entry("D", at(2026, 12, 14, 12), 60),
            entry("A", at(2026, 12, 14, 9), 60),
            entry("B", at(2026, 12, 14, 9, 30), 90),
            entry("C", at(2026, 12, 14, 10, 30), 60),
        ]
        XCTAssertEqual(render(entries, day: at(2026, 12, 14, 0)),
                       ["A 540-600 0/2", "B 570-660 1/2", "C 630-690 0/2", "D 720-780 0/1"])
    }

    func testTimelineClipsToTheDayAndGivesShortItemsRoom() {
        let reminder = Reminder(listId: UUID(), title: "Call", due: DueDate(date: at(2026, 12, 14, 15), hasTime: true))
        let entries = [
            entry("Night", at(2026, 12, 13, 23), 120),
            entry("Late", at(2026, 12, 14, 23, 30), 90),
            entry("Zero", at(2026, 12, 14, 9), 0),
            .reminder(reminder),
            .event(EventExpansion.occurrence(of: allDayEvent(EventDay(2026, 12, 14), EventDay(2026, 12, 14), title: "AllDay"),
                                             on: EventDay(2026, 12, 14), calendar: rome)!),
        ]
        XCTAssertEqual(render(entries, day: at(2026, 12, 14, 0)),
                       ["Night 0-60 0/1", "Zero 540-560 0/1", "Call 900-930 0/1", "Late 1410-1440 0/1"])
        // On the day clocks go forward, positions follow the wall clock.
        XCTAssertEqual(render([entry("Gym", at(2026, 3, 29, 9), 60)], day: at(2026, 3, 29, 0)), ["Gym 540-600 0/1"])
    }

    // MARK: Search

    func testSearchMatchesTitleLocationAndNotesIgnoringCaseAndAccents() {
        let now = at(2026, 12, 8, 12)
        var cafe = timedEvent(at(2026, 12, 20, 9), 60, title: "Café with Luca")
        cafe.location = "Bar Centrale"
        var old = timedEvent(at(2026, 11, 1, 9), 60, title: "Old meeting")
        old.notes = "About the CAFE menu"
        let club = timedEvent(at(2026, 1, 5, 18), 60, title: "Cafe club", EventRecurrence(unit: .week))
        let dentist = timedEvent(at(2026, 12, 9, 9), 60, title: "Dentist")
        let ended = timedEvent(at(2026, 1, 1, 9), 60, title: "cafe daily", EventRecurrence(unit: .day, until: EventDay(2026, 1, 10)))
        let events = [cafe, old, club, dentist, ended]

        let results = CalendarQueries.search("  cafe ", events: events, now: now, calendar: rome)
        XCTAssertEqual(results.map(\.event.title), ["Cafe club", "Café with Luca", "Old meeting", "cafe daily"])
        XCTAssertEqual(results.map(\.isUpcoming), [true, true, false, false])
        XCTAssertEqual(wall(results[0].occurrence.start), "2026-12-14 18:00", "the next one")
        XCTAssertEqual(wall(results[3].occurrence.start), "2026-01-10 09:00", "the last one")
        XCTAssertEqual(CalendarQueries.search("luca centrale", events: events, now: now, calendar: rome).map(\.event.title),
                       ["Café with Luca"])
        XCTAssertEqual(CalendarQueries.search("   ", events: events, now: now, calendar: rome).count, 0)
    }

    // MARK: Notifications

    func testNotificationPlanFollowsRepeatsAndSkipsThePast() {
        let now = at(2026, 12, 8, 12)
        var dentist = timedEvent(at(2026, 12, 9, 9), 60, title: "Dentist")
        dentist.location = "Via Roma 1"
        dentist.alerts = [EventAlert(minutesBefore: 60), EventAlert(minutesBefore: 0)]
        var gym = timedEvent(at(2026, 12, 1, 7), 60, title: "Gym", EventRecurrence(unit: .day))
        gym.alerts = [EventAlert(minutesBefore: 10)]
        gym.exceptions = [EventDay(2026, 12, 9)]
        var past = timedEvent(at(2026, 12, 8, 11), 60, title: "Past")
        past.alerts = [EventAlert(minutesBefore: 5)]
        let silent = timedEvent(at(2026, 12, 10, 9), 60, title: "Silent")

        let plan = CalendarQueries.notificationPlan([dentist, gym, past, silent], now: now, calendar: rome, limit: 5)
        XCTAssertEqual(plan.map { "\($0.title) \(wall($0.at))" }, [
            "Dentist 2026-12-09 08:00", "Dentist 2026-12-09 09:00",
            "Gym 2026-12-10 06:50", "Gym 2026-12-11 06:50", "Gym 2026-12-12 06:50",
        ])
        XCTAssertTrue(plan.allSatisfy { $0.id.hasPrefix("calendar.") })
        XCTAssertEqual(Set(plan.map(\.id)).count, 5)
        XCTAssertTrue(plan[0].body.contains("Via Roma 1"), plan[0].body)
        XCTAssertEqual(CalendarQueries.notificationPlan([dentist], now: now, calendar: rome, limit: 0), [])

        // Beyond the horizon: nothing.
        var far = timedEvent(at(2028, 1, 1, 9), 60, title: "Far")
        far.alerts = [EventAlert(minutesBefore: 0)]
        XCTAssertEqual(CalendarQueries.notificationPlan([far], now: now, calendar: rome, horizonDays: 366), [])
    }

    func testAllDayAlertsKeepTheirWallClockAcrossDST() {
        // 28 March 2027 is the day clocks go forward in Rome.
        var birthday = allDayEvent(EventDay(2027, 3, 29), EventDay(2027, 3, 29), title: "Birthday", EventRecurrence(unit: .year))
        birthday.alerts = [EventAlert(minutesBefore: 900), EventAlert(minutesBefore: -540)]
        let plan = CalendarQueries.notificationPlan([birthday], now: at(2027, 3, 1), calendar: rome, limit: 2)
        XCTAssertEqual(plan.map { wall($0.at) }, ["2027-03-28 09:00", "2027-03-29 09:00"])
        let occ = EventExpansion.occurrence(of: birthday, on: EventDay(2027, 3, 29), calendar: rome)!
        XCTAssertEqual(wall(CalendarQueries.alertDate(EventAlert(minutesBefore: 7 * 1440 - 540), for: occ, calendar: rome)),
                       "2027-03-22 09:00")
    }
}
