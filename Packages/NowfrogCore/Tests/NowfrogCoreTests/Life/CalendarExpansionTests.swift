import XCTest
@testable import NowfrogCore

let testCalendarID = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!

/// A timed event starting at `start` and lasting `minutes`.
func timedEvent(_ start: Date, _ minutes: Int, zone: String = "Europe/Rome", title: String = "E",
                _ rule: EventRecurrence? = nil, calendarId: UUID = testCalendarID) -> CalendarEvent {
    CalendarEvent(calendarId: calendarId, title: title,
                  time: .timed(start: start, end: start.addingTimeInterval(Double(minutes) * 60), timeZone: zone),
                  recurrence: rule)
}

func allDayEvent(_ first: EventDay, _ last: EventDay, title: String = "A", _ rule: EventRecurrence? = nil,
                 calendarId: UUID = testCalendarID) -> CalendarEvent {
    CalendarEvent(calendarId: calendarId, title: title, time: .allDay(first: first, last: last), recurrence: rule)
}

final class CalendarExpansionTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    /// Occurrences overlapping [from, to), as "start → end" in Rome wall time.
    private func render(_ e: CalendarEvent, _ from: Date, _ to: Date) -> [String] {
        EventExpansion.occurrences(of: e, from: from, to: to, calendar: rome).map { "\(wall($0.start)) → \(wall($0.end))" }
    }

    private func days(_ e: CalendarEvent, _ from: Date, _ to: Date) -> [String] {
        EventExpansion.occurrences(of: e, from: from, to: to, calendar: rome).map(\.day.description)
    }

    // MARK: EventDay

    func testEventDayArithmetic() {
        XCTAssertEqual(EventDay(1970, 1, 1).dayNumber, 0)
        XCTAssertEqual(EventDay(2000, 3, 1).dayNumber - EventDay(2000, 2, 28).dayNumber, 2)
        XCTAssertEqual(EventDay(2100, 3, 1).dayNumber - EventDay(2100, 2, 28).dayNumber, 1)
        for n in stride(from: -800_000, through: 800_000, by: 997) {
            XCTAssertEqual(EventDay(dayNumber: n).dayNumber, n)
        }
        XCTAssertEqual(EventDay(2026, 12, 8).weekday, 3, "Tuesday")
        XCTAssertEqual(EventDay(1969, 12, 31).weekday, 4, "Wednesday")
        XCTAssertEqual(EventDay(2026, 12, 31).adding(days: 1), EventDay(2027, 1, 1))
        XCTAssertEqual(EventDay(2026, 12, 1).days(to: EventDay(2027, 1, 1)), 31)
        XCTAssertEqual(EventDay(string: "2028-02-29"), EventDay(2028, 2, 29))
        XCTAssertNil(EventDay(string: "2027-02-29"))
        XCTAssertNil(EventDay(string: "2027-13-01"))
        XCTAssertNil(EventDay(string: "tomorrow"))
        XCTAssertEqual(EventDay(2026, 12, 8).description, "2026-12-08")
        XCTAssertTrue(EventDay(2026, 12, 8) < EventDay(2027, 1, 1))
    }

    func testEventDayAgreesWithFoundation() {
        XCTAssertEqual(wall(EventDay(2026, 3, 29).start(in: rome)), "2026-03-29 00:00")
        XCTAssertEqual(EventDay(at(2026, 12, 8, 23, 30), in: rome), EventDay(2026, 12, 8))
        XCTAssertEqual(EventDay(at(2026, 12, 8, 0, 30), in: calendar("UTC")), EventDay(2026, 12, 7))
        for n in stride(from: 15_000, to: 25_000, by: 37) {
            let d = EventDay(dayNumber: n)
            let noon = d.start(in: rome).addingTimeInterval(12 * 3600)
            XCTAssertEqual(d.weekday, rome.component(.weekday, from: noon), d.description)
            XCTAssertEqual(EventDay(d.start(in: rome), in: rome), d)
        }
    }

    // MARK: Series stepping (Recurrence)

    private func steps(_ start: EventDay, _ unit: RepeatUnit, _ n: Int, _ weekdays: [Int] = [], count: Int) -> [String] {
        var out: [String] = []
        var d = start
        for _ in 0..<count {
            guard let next = Recurrence.nextSeriesDay(after: d, unit: unit, interval: n, weekdays: weekdays,
                                                      anchor: start, calendar: rome) else {
                out.append("end")
                break
            }
            out.append(next.description)
            d = next
        }
        return out
    }

    func testSeriesSteppingByDaysAndWeeks() {
        XCTAssertEqual(steps(EventDay(2026, 12, 8), .day, 3, count: 3), ["2026-12-11", "2026-12-14", "2026-12-17"])
        // Steps count from the anchor, so any day can be the starting point.
        XCTAssertEqual(Recurrence.nextSeriesDay(after: EventDay(2026, 12, 9), unit: .day, interval: 3, weekdays: [],
                                                anchor: EventDay(2026, 12, 8), calendar: rome), EventDay(2026, 12, 11))
        XCTAssertEqual(Recurrence.nextSeriesDay(after: EventDay(2026, 11, 1), unit: .day, interval: 3, weekdays: [],
                                                anchor: EventDay(2026, 12, 8), calendar: rome), EventDay(2026, 12, 8))
        // Every 2 weeks on Monday and Wednesday, from Tuesday 8 December (weeks run Monday to Sunday).
        XCTAssertEqual(steps(EventDay(2026, 12, 8), .week, 2, [2, 4], count: 4),
                       ["2026-12-09", "2026-12-21", "2026-12-23", "2027-01-04"])
        // No weekdays: the anchor's weekday.
        XCTAssertEqual(steps(EventDay(2026, 12, 8), .week, 1, count: 2), ["2026-12-15", "2026-12-22"])
        // A Sunday anchor is the last day of its week.
        XCTAssertEqual(steps(EventDay(2026, 12, 13), .week, 3, count: 2), ["2027-01-03", "2027-01-24"])
        XCTAssertEqual(steps(EventDay(2026, 12, 8), .day, 0, count: 1), ["2026-12-09"], "interval 0 means 1")
        XCTAssertEqual(steps(EventDay(2026, 12, 8), .week, 20_000, count: 1), ["end"])
    }

    func testSeriesSteppingByMonthsAndYearsClampsTheDay() {
        XCTAssertEqual(steps(EventDay(2026, 1, 31), .month, 1, count: 4), ["2026-02-28", "2026-03-31", "2026-04-30", "2026-05-31"])
        XCTAssertEqual(steps(EventDay(2026, 1, 31), .month, 2, count: 4), ["2026-03-31", "2026-05-31", "2026-07-31", "2026-09-30"])
        XCTAssertEqual(steps(EventDay(2028, 2, 29), .year, 1, count: 4), ["2029-02-28", "2030-02-28", "2031-02-28", "2032-02-29"])
        XCTAssertEqual(steps(EventDay(2028, 2, 29), .year, 4, count: 2), ["2032-02-29", "2036-02-29"])
    }

    // MARK: Expansion

    func testDailyTimedSeriesKeepsTheWallClockAcrossDST() {
        let e = timedEvent(at(2026, 3, 27, 9), 60, EventRecurrence(unit: .day))
        XCTAssertEqual(render(e, at(2026, 3, 27, 0), at(2026, 3, 31, 0)), [
            "2026-03-27 09:00 → 2026-03-27 10:00", "2026-03-28 09:00 → 2026-03-28 10:00",
            "2026-03-29 09:00 → 2026-03-29 10:00", "2026-03-30 09:00 → 2026-03-30 10:00",
        ])
        let fall = timedEvent(at(2026, 10, 24, 9), 60, EventRecurrence(unit: .day))
        XCTAssertEqual(render(fall, at(2026, 10, 25, 0), at(2026, 10, 27, 0)),
                       ["2026-10-25 09:00 → 2026-10-25 10:00", "2026-10-26 09:00 → 2026-10-26 10:00"])
    }

    func testAnOvernightOccurrenceKeepsItsWallClockEndAcrossDST() {
        let e = timedEvent(at(2026, 3, 27, 22), 8 * 60, EventRecurrence(unit: .day))
        let occ = EventExpansion.occurrences(of: e, from: at(2026, 3, 28, 12), to: at(2026, 3, 29, 0), calendar: rome)
        XCTAssertEqual(occ.map { "\(wall($0.start)) → \(wall($0.end))" }, ["2026-03-28 22:00 → 2026-03-29 06:00"])
        XCTAssertEqual(occ.first.map { $0.end.timeIntervalSince($0.start) }, 7 * 3600)
        XCTAssertEqual(occ.first?.firstDay, EventDay(2026, 3, 28))
        XCTAssertEqual(occ.first?.lastDay, EventDay(2026, 3, 29))
    }

    func testAnEventKeepsTheWallClockOfItsOwnTimeZone() {
        let ny = calendar("America/New_York")
        let e = timedEvent(at(2026, 3, 6, 9, 0, ny), 60, zone: "America/New_York", EventRecurrence(unit: .day))
        // The US moves its clocks on 8 March, Europe on 29 March: seen from Rome the time shifts by an hour.
        XCTAssertEqual(render(e, at(2026, 3, 6, 0), at(2026, 3, 10, 0)), [
            "2026-03-06 15:00 → 2026-03-06 16:00", "2026-03-07 15:00 → 2026-03-07 16:00",
            "2026-03-08 14:00 → 2026-03-08 15:00", "2026-03-09 14:00 → 2026-03-09 15:00",
        ])
    }

    func testMonthlyOnThe31stAndYearlyOn29February() {
        let monthly = timedEvent(at(2026, 1, 31, 9), 30, EventRecurrence(unit: .month))
        XCTAssertEqual(days(monthly, at(2026, 2, 1, 0), at(2026, 5, 1, 0)), ["2026-02-28", "2026-03-31", "2026-04-30"])
        let leap = allDayEvent(EventDay(2028, 2, 29), EventDay(2028, 2, 29), EventRecurrence(unit: .year))
        XCTAssertEqual(days(leap, at(2029, 1, 1, 0), at(2033, 1, 1, 0)), ["2029-02-28", "2030-02-28", "2031-02-28", "2032-02-29"])
    }

    func testUntilIsInclusiveAndCountIncludesDeletedOccurrences() {
        let until = timedEvent(at(2026, 12, 1, 10), 60, EventRecurrence(unit: .day, until: EventDay(2026, 12, 4)))
        XCTAssertEqual(days(until, at(2026, 11, 1, 0), at(2027, 1, 1, 0)), ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04"])

        var counted = timedEvent(at(2026, 12, 1, 10), 60, EventRecurrence(unit: .day, count: 4))
        counted.exceptions = [EventDay(2026, 12, 2)]
        XCTAssertEqual(days(counted, at(2026, 11, 1, 0), at(2027, 1, 1, 0)), ["2026-12-01", "2026-12-03", "2026-12-04"])
        XCTAssertEqual(days(counted, at(2026, 12, 4, 0), at(2027, 1, 1, 0)), ["2026-12-04"])

        let early = timedEvent(at(2026, 12, 1, 10), 60, EventRecurrence(unit: .day, until: EventDay(2026, 11, 1)))
        XCTAssertEqual(days(early, at(2026, 11, 1, 0), at(2027, 1, 1, 0)), ["2026-12-01"], "the start always happens")
    }

    func testTheStartIsAnOccurrenceEvenOffTheChosenWeekdays() {
        // Tuesday 8 December, repeating on Mondays.
        let e = timedEvent(at(2026, 12, 8, 18), 60, EventRecurrence(unit: .week, weekdays: [2]))
        XCTAssertEqual(days(e, at(2026, 12, 1, 0), at(2026, 12, 22, 0)), ["2026-12-08", "2026-12-14", "2026-12-21"])
    }

    func testAllDayEventsSpanWholeDays() {
        let trip = allDayEvent(EventDay(2026, 12, 30), EventDay(2027, 1, 1))
        let inRange = EventExpansion.occurrences(of: trip, from: at(2027, 1, 1, 0), to: at(2027, 1, 2, 0), calendar: rome)
        XCTAssertEqual(inRange.map { "\(wall($0.start)) → \(wall($0.end))" }, ["2026-12-30 00:00 → 2027-01-02 00:00"])
        XCTAssertEqual(inRange.first?.firstDay, EventDay(2026, 12, 30))
        XCTAssertEqual(inRange.first?.lastDay, EventDay(2027, 1, 1))
        XCTAssertTrue(inRange.first?.isAllDay ?? false)
        XCTAssertEqual(render(trip, at(2027, 1, 2, 0), at(2027, 1, 3, 0)), [])
        XCTAssertEqual(render(trip, at(2026, 12, 29, 0), at(2026, 12, 30, 0)), [])

        let dst = allDayEvent(EventDay(2026, 3, 29), EventDay(2026, 3, 29))
        let occ = EventExpansion.occurrences(of: dst, from: at(2026, 3, 29, 0), to: at(2026, 3, 30, 0), calendar: rome)
        XCTAssertEqual(occ.first.map { $0.end.timeIntervalSince($0.start) }, 23 * 3600)

        // Friday to Sunday every week.
        let weekend = allDayEvent(EventDay(2026, 12, 11), EventDay(2026, 12, 13), EventRecurrence(unit: .week))
        XCTAssertEqual(days(weekend, at(2026, 12, 14, 0), at(2026, 12, 21, 0)), ["2026-12-18"])
        XCTAssertEqual(days(weekend, at(2026, 12, 20, 12), at(2026, 12, 21, 0)), ["2026-12-18"], "found by its last day")
    }

    func testAllDayDaysDoNotDependOnTheTimeZone() {
        let ny = calendar("America/New_York")
        let e = allDayEvent(EventDay(2026, 12, 25), EventDay(2026, 12, 25))
        let occ = EventExpansion.occurrences(of: e, from: at(2026, 12, 25, 0, 0, ny), to: at(2026, 12, 26, 0, 0, ny), calendar: ny)
        XCTAssertEqual(occ.map { wall($0.start, ny) }, ["2026-12-25 00:00"])
    }

    func testFarRangesMatchStepByStepExpansion() {
        let rules: [(Date, EventRecurrence)] = [
            (at(2000, 1, 1, 8), EventRecurrence(unit: .day, interval: 3)),
            (at(2001, 5, 7, 19), EventRecurrence(unit: .week, interval: 2, weekdays: [2, 6])),
            (at(2000, 1, 31, 9), EventRecurrence(unit: .month)),
            (at(2004, 2, 29, 9), EventRecurrence(unit: .year)),
        ]
        let from = at(2026, 11, 20, 0), to = at(2027, 3, 10, 0)
        for (start, rule) in rules {
            let e = timedEvent(start, 90, rule)
            let anchor = EventDay(start, in: rome)
            var expected: [String] = []
            var d = anchor
            while d < EventDay(2027, 3, 10) {
                if d >= EventDay(2026, 11, 20) { expected.append(d.description) }
                d = Recurrence.nextSeriesDay(after: d, unit: rule.unit, interval: rule.interval, weekdays: rule.weekdays,
                                             anchor: anchor, calendar: rome)!
            }
            XCTAssertEqual(days(e, from, to), expected, "\(rule)")
            XCTAssertFalse(expected.isEmpty)
        }
    }

    func testZeroLengthEventsAndOccurrenceIDs() {
        let e = timedEvent(at(2026, 12, 8, 9), 0)
        XCTAssertEqual(render(e, at(2026, 12, 8, 9), at(2026, 12, 8, 10)).count, 1)
        XCTAssertEqual(render(e, at(2026, 12, 8, 8), at(2026, 12, 8, 9)).count, 0)
        let occ = EventExpansion.occurrences(of: e, from: at(2026, 12, 8, 0), to: at(2026, 12, 9, 0), calendar: rome)
        XCTAssertEqual(occ.first?.id, "\(e.id.uuidString)@2026-12-08")
        XCTAssertEqual(EventExpansion.occurrence(of: e, on: EventDay(2026, 12, 8), calendar: rome)?.start, at(2026, 12, 8, 9))
    }

    // MARK: Files

    func testEventsRoundTripAndHandWrittenFilesAreRead() throws {
        var e = timedEvent(at(2026, 12, 14, 9), 45, EventRecurrence(unit: .week, interval: 2, weekdays: [2, 4], count: 10))
        e.location = "Office"
        e.notes = "Bring slides"
        e.alerts = [EventAlert(minutesBefore: 15)]
        e.exceptions = [EventDay(2026, 12, 16)]
        let data = try JSONFileStore.makeEncoder().encode(e)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(CalendarEvent.self, from: data), e)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"repeat\""), text)
        XCTAssertTrue(text.contains("\"timeZone\" : \"Europe\\/Rome\"") || text.contains("\"timeZone\" : \"Europe/Rome\""), text)
        XCTAssertFalse(text.contains("startDay"), text)

        let trip = allDayEvent(EventDay(2026, 12, 20), EventDay(2026, 12, 23), EventRecurrence(unit: .year, until: EventDay(2030, 1, 1)))
        let tripText = String(decoding: try JSONFileStore.makeEncoder().encode(trip), as: UTF8.self)
        XCTAssertTrue(tripText.contains("\"startDay\" : \"2026-12-20\""), tripText)
        XCTAssertTrue(tripText.contains("\"until\" : \"2030-01-01\""), tripText)
        XCTAssertFalse(tripText.contains("\"start\""), tripText)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(CalendarEvent.self, from: Data(tripText.utf8)), trip)

        let minimal = #"{"id": "00000000-0000-0000-0000-000000000001", "title": "Dentist", "start": "2026-12-14T09:00:00Z"}"#
        let dentist = try JSONFileStore.makeDecoder().decode(CalendarEvent.self, from: Data(minimal.utf8))
        guard case .timed(let s, let end, let zone) = dentist.time else { return XCTFail() }
        XCTAssertEqual(end.timeIntervalSince(s), 3600, "an hour by default")
        XCTAssertEqual(zone, TimeZone.current.identifier)
        XCTAssertEqual(dentist.alerts, [])

        let allDay = #"{"id": "00000000-0000-0000-0000-000000000002", "title": "Trip", "allDay": true, "startDay": "2026-12-20", "repeat": {"unit": "year"}, "alerts": [{"minutesBefore": 900}]}"#
        let t = try JSONFileStore.makeDecoder().decode(CalendarEvent.self, from: Data(allDay.utf8))
        XCTAssertEqual(t.time, .allDay(first: EventDay(2026, 12, 20), last: EventDay(2026, 12, 20)))
        XCTAssertEqual(t.recurrence, EventRecurrence(unit: .year))
        XCTAssertEqual(t.alerts, [EventAlert(minutesBefore: 900)])

        let bad = #"{"id": "00000000-0000-0000-0000-000000000003", "title": "X", "allDay": true, "startDay": "2026-02-30"}"#
        XCTAssertThrowsError(try JSONFileStore.makeDecoder().decode(CalendarEvent.self, from: Data(bad.utf8)))
    }
}
