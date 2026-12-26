import XCTest
@testable import NowfrogCore

final class CalendarStoreTests: XCTestCase {
    let cal = calendar()

    private func makeStore(_ dir: URL, _ clock: TestClock) -> CalendarStore {
        CalendarStore(directory: dir, now: clock.closure, calendar: cal)
    }

    /// The days of the snapshot's occurrences in [from, to), "title@day", in order.
    private func occurrences(_ store: CalendarStore, _ from: Date, _ to: Date) async -> [String] {
        let snap = await store.snapshot()
        return CalendarQueries.visibleOccurrences(snap.events, calendars: snap.calendars, from: from, to: to, calendar: cal)
            .map { "\($0.event.title)@\($0.day.description.suffix(5))" }
    }

    func testCalendarsAndEventsLiveInOneFilePerCalendar() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 8, 10))
        let store = makeStore(dir, clock)
        let home = try await store.createCalendar(name: " Home ", colorHex: "#34C759")
        let work = try await store.createCalendar(name: "Work", colorHex: "#FF9F0A")
        XCTAssertEqual(home.name, "Home")
        var draft = timedEvent(at(2026, 12, 14, 9), 60, title: " Dentist ", calendarId: home.id)
        draft.location = "Via Roma 1"
        draft.alerts = [EventAlert(minutesBefore: 60), EventAlert(minutesBefore: 15), EventAlert(minutesBefore: 60)]
        let dentist = try await store.add(draft)
        XCTAssertEqual(dentist.title, "Dentist")
        XCTAssertEqual(dentist.createdAt, at(2026, 12, 8, 10))
        XCTAssertEqual(dentist.alerts, [EventAlert(minutesBefore: 60), EventAlert(minutesBefore: 15)], "unique, earliest first")

        let file = try JSONFileStore.makeDecoder().decode(CalendarFile.self,
            from: Data(contentsOf: dir.appendingPathComponent("\(home.id.uuidString).json")))
        XCTAssertEqual(file.calendar, home)
        XCTAssertEqual(file.events, [dentist])
        let index = try JSONFileStore.makeDecoder().decode(CalendarsIndex.self,
            from: Data(contentsOf: dir.appendingPathComponent("calendars.json")))
        XCTAssertEqual(index.order, [home.id, work.id])

        try await store.setHidden(work.id, true)
        let again = makeStore(dir, clock)
        let report = await again.load()
        XCTAssertEqual(report, LoadReport(loaded: 2, skipped: []))
        let snap = await again.snapshot()
        XCTAssertEqual(snap.calendars.map(\.name), ["Home", "Work"])
        XCTAssertEqual(snap.calendars.map(\.isHidden), [false, true])
        XCTAssertEqual(snap.events, [dentist])
    }

    func testValidation() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 8, 10)))
        let c = try await store.createCalendar(name: "C", colorHex: "#000000")
        let untitled = try await store.add(timedEvent(at(2026, 12, 14, 9), 30, title: "  ", calendarId: c.id))
        XCTAssertEqual(untitled.title, "New Event")
        do { _ = try await store.add(timedEvent(at(2026, 12, 14, 9), -30, calendarId: c.id)); XCTFail() } catch LifeStoreError.invalid {}
        do { _ = try await store.add(allDayEvent(EventDay(2026, 12, 3), EventDay(2026, 12, 2), calendarId: c.id)); XCTFail() } catch LifeStoreError.invalid {}
        do { _ = try await store.add(timedEvent(at(2026, 12, 14, 9), 30, calendarId: UUID())); XCTFail() } catch LifeStoreError.notFound {}
        do { _ = try await store.createCalendar(name: "", colorHex: "#000000"); XCTFail() } catch LifeStoreError.invalid {}
        // Repeat rules are tidied: weekdays only for weeks, interval at least 1, count at least 1.
        let tidy = try await store.add(timedEvent(at(2026, 12, 14, 9), 30,
            EventRecurrence(unit: .day, interval: 0, weekdays: [3, 9, 3], count: 0), calendarId: c.id))
        XCTAssertEqual(tidy.recurrence, EventRecurrence(unit: .day, interval: 1, weekdays: [], count: 1))
        let weekly = try await store.add(timedEvent(at(2026, 12, 14, 9), 30,
            EventRecurrence(unit: .week, weekdays: [6, 2, 9, 2]), calendarId: c.id))
        XCTAssertEqual(weekly.recurrence?.weekdays, [2, 6])
    }

    func testDefaultCalendarIsCreatedOnceAndDeletedCalendarsGoToTheTrash() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 8, 10)))
        let a = try await store.defaultCalendarID()
        let b = try await store.defaultCalendarID()
        XCTAssertEqual(a, b)
        let names = await store.snapshot().calendars.map(\.name)
        XCTAssertEqual(names, ["Calendar"])
        _ = try await store.add(timedEvent(at(2026, 12, 14, 9), 30, calendarId: a))
        try await store.deleteCalendar(a)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".trash/\(a.uuidString).json").path))
        let snap = await store.snapshot()
        XCTAssertEqual(snap.calendars, [])
        XCTAssertEqual(snap.events, [])
    }

    func testUnreadableFilesAreSkippedAndDuplicateEventsDropped() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 8, 10)))
        let c = try await store.createCalendar(name: "C", colorHex: "#000000")
        let e = try await store.add(timedEvent(at(2026, 12, 14, 9), 30, calendarId: c.id))
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        let copy = CalendarFile(calendar: EventCalendar(name: "Copy"), events: [e])
        try JSONFileStore.makeEncoder().encode(copy).write(to: dir.appendingPathComponent("zzz.json"))
        let again = makeStore(dir, TestClock(at(2026, 12, 8, 10)))
        let report = await again.load()
        XCTAssertEqual(report.loaded, 2)
        XCTAssertEqual(report.skipped.map(\.name), ["broken.json"])
        let events = await again.snapshot().events
        XCTAssertEqual(events.map(\.id), [e.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("broken.json").path), "left untouched")
    }

    func testMovingAnEventToAnotherCalendar() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 8, 10)))
        let a = try await store.createCalendar(name: "A", colorHex: "#000000")
        let b = try await store.createCalendar(name: "B", colorHex: "#FFFFFF")
        var e = try await store.add(timedEvent(at(2026, 12, 14, 9), 30, calendarId: a.id))
        e.calendarId = b.id
        try await store.update(e)
        let fileA = try JSONFileStore.makeDecoder().decode(CalendarFile.self, from: Data(contentsOf: dir.appendingPathComponent("\(a.id.uuidString).json")))
        let fileB = try JSONFileStore.makeDecoder().decode(CalendarFile.self, from: Data(contentsOf: dir.appendingPathComponent("\(b.id.uuidString).json")))
        XCTAssertEqual(fileA.events, [])
        XCTAssertEqual(fileB.events.map(\.id), [e.id])
    }

    // MARK: Repeating events

    /// The series as the editor would show it for one occurrence: same fields, that occurrence's time.
    private func copy(of series: CalendarEvent, on day: EventDay, title: String) -> CalendarEvent {
        var e = series
        let o = EventExpansion.occurrence(of: series, on: day, calendar: cal)!
        e.time = .timed(start: o.start, end: o.end, timeZone: "Europe/Rome")
        e.title = title
        return e
    }

    /// A daily 09:00 series from Monday 14 December.
    private func makeSeries(_ rule: EventRecurrence = EventRecurrence(unit: .day)) async throws -> (CalendarStore, CalendarEvent) {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 8, 10)))
        let c = try await store.createCalendar(name: "C", colorHex: "#000000")
        let s = try await store.add(timedEvent(at(2026, 12, 14, 9), 60, title: "Gym", rule, calendarId: c.id))
        return (store, s)
    }

    func testEditingThisEventDetachesIt() async throws {
        let (store, series) = try await makeSeries()
        var edited = series
        edited.title = "Gym (late)"
        edited.time = .timed(start: at(2026, 12, 16, 18), end: at(2026, 12, 16, 19), timeZone: "Europe/Rome")
        try await store.updateOccurrence(edited, day: EventDay(2026, 12, 16), scope: .thisEvent)

        let got = await occurrences(store, at(2026, 12, 14, 0), at(2026, 12, 18, 0))
        XCTAssertEqual(got, ["Gym@12-14", "Gym@12-15", "Gym (late)@12-16", "Gym@12-17"])
        let snap = await store.snapshot()
        let master = snap.events.first { $0.id == series.id }!
        XCTAssertEqual(master.exceptions, [EventDay(2026, 12, 16)])
        let detached = snap.events.first { $0.id != series.id }!
        XCTAssertEqual(detached.seriesId, series.id)
        XCTAssertEqual(detached.originalDay, EventDay(2026, 12, 16))
        XCTAssertNil(detached.recurrence)
    }

    func testEditingFutureEventsSplitsTheSeries() async throws {
        let (store, series) = try await makeSeries()
        // An occurrence deleted and one edited after the split point move to the new series.
        try await store.deleteOccurrence(seriesId: series.id, day: EventDay(2026, 12, 19), scope: .thisEvent)
        try await store.updateOccurrence(copy(of: series, on: EventDay(2026, 12, 20), title: "Gym (moved)"), day: EventDay(2026, 12, 20), scope: .thisEvent)

        var edited = series
        edited.title = "Gym (evening)"
        edited.time = .timed(start: at(2026, 12, 17, 18), end: at(2026, 12, 17, 19), timeZone: "Europe/Rome")
        try await store.updateOccurrence(edited, day: EventDay(2026, 12, 17), scope: .futureEvents)

        let got = await occurrences(store, at(2026, 12, 14, 0), at(2026, 12, 22, 0))
        XCTAssertEqual(got, ["Gym@12-14", "Gym@12-15", "Gym@12-16", "Gym (evening)@12-17", "Gym (evening)@12-18",
                             "Gym (moved)@12-20", "Gym (evening)@12-21"])
        let snap = await store.snapshot()
        let old = snap.events.first { $0.id == series.id }!
        XCTAssertEqual(old.recurrence?.until, EventDay(2026, 12, 16))
        XCTAssertEqual(old.exceptions, [])
        let new = snap.events.first { $0.title == "Gym (evening)" }!
        XCTAssertNotEqual(new.id, series.id)
        XCTAssertEqual(new.exceptions, [EventDay(2026, 12, 19), EventDay(2026, 12, 20)])
        XCTAssertEqual(snap.events.first { $0.title == "Gym (moved)" }?.seriesId, new.id)
        XCTAssertEqual(snap.events.count, 3)
    }

    func testEditingFutureEventsSplitsTheCount() async throws {
        let (store, series) = try await makeSeries(EventRecurrence(unit: .day, count: 5))
        let edited = copy(of: series, on: EventDay(2026, 12, 16), title: "Later")
        try await store.updateOccurrence(edited, day: EventDay(2026, 12, 16), scope: .futureEvents)
        let got = await occurrences(store, at(2026, 12, 1, 0), at(2027, 1, 1, 0))
        XCTAssertEqual(got, ["Gym@12-14", "Gym@12-15", "Later@12-16", "Later@12-17", "Later@12-18"])
        let snap = await store.snapshot()
        XCTAssertEqual(snap.events.first { $0.id == series.id }?.recurrence?.count, 2)
        XCTAssertEqual(snap.events.first { $0.title == "Later" }?.recurrence?.count, 3)
    }

    func testEditingAllEventsChangesPastOnesWithoutMovingTheSeries() async throws {
        let (store, series) = try await makeSeries()
        // Edited from the 17 Dec occurrence, with a new evening time: the series still starts on 14 Dec.
        var edited = series
        edited.title = "Gym (evening)"
        edited.time = .timed(start: at(2026, 12, 17, 18), end: at(2026, 12, 17, 19), timeZone: "Europe/Rome")
        try await store.updateOccurrence(edited, day: EventDay(2026, 12, 17), scope: .allEvents)
        let got = await occurrences(store, at(2026, 12, 14, 0), at(2026, 12, 17, 0))
        XCTAssertEqual(got, ["Gym (evening)@12-14", "Gym (evening)@12-15", "Gym (evening)@12-16"])
        let snap = await store.snapshot()
        XCTAssertEqual(snap.events.map(\.id), [series.id])
        XCTAssertEqual(snap.events.first?.startDay(Calendar(identifier: .gregorian)), EventDay(2026, 12, 14))
    }

    func testDeletingAllEventsRemovesTheSeries() async throws {
        let (store, series) = try await makeSeries()
        try await store.deleteOccurrence(seriesId: series.id, day: EventDay(2026, 12, 17), scope: .allEvents)
        let snap = await store.snapshot()
        XCTAssertTrue(snap.events.isEmpty)
    }

    func testEditingFutureEventsFromTheFirstEditsTheWholeSeries() async throws {
        let (store, series) = try await makeSeries()
        var edited = series
        edited.title = "Run"
        try await store.updateOccurrence(edited, day: EventDay(2026, 12, 14), scope: .futureEvents)
        let snap = await store.snapshot()
        XCTAssertEqual(snap.events.map(\.id), [series.id])
        XCTAssertEqual(snap.events.first?.title, "Run")
    }

    func testChangingTheRepeatPatternDropsTheSeriesOwnChanges() async throws {
        let (store, series) = try await makeSeries()
        try await store.deleteOccurrence(seriesId: series.id, day: EventDay(2026, 12, 15), scope: .thisEvent)
        try await store.updateOccurrence(copy(of: series, on: EventDay(2026, 12, 16), title: "Moved"), day: EventDay(2026, 12, 16), scope: .thisEvent)

        // Only the time changes: the series keeps its exceptions and edited occurrences.
        var later = await store.snapshot().events.first { $0.id == series.id }!
        later.time = .timed(start: at(2026, 12, 14, 10), end: at(2026, 12, 14, 11), timeZone: "Europe/Rome")
        try await store.update(later)
        var snap = await store.snapshot()
        XCTAssertEqual(snap.events.count, 2)
        XCTAssertEqual(snap.events.first { $0.id == series.id }?.exceptions.count, 2)

        // The pattern changes: they go.
        var weekly = snap.events.first { $0.id == series.id }!
        weekly.recurrence = EventRecurrence(unit: .week)
        try await store.update(weekly)
        snap = await store.snapshot()
        XCTAssertEqual(snap.events.map(\.id), [series.id])
        XCTAssertEqual(snap.events.first?.exceptions, [])
    }

    func testDeletingOccurrences() async throws {
        let (store, series) = try await makeSeries()
        try await store.deleteOccurrence(seriesId: series.id, day: EventDay(2026, 12, 15), scope: .thisEvent)
        try await store.updateOccurrence(copy(of: series, on: EventDay(2026, 12, 18), title: "Moved"), day: EventDay(2026, 12, 18), scope: .thisEvent)
        var got = await occurrences(store, at(2026, 12, 14, 0), at(2026, 12, 20, 0))
        XCTAssertEqual(got, ["Gym@12-14", "Gym@12-16", "Gym@12-17", "Moved@12-18", "Gym@12-19"])

        // Deleting from the 17th on removes the edited occurrence after it too.
        try await store.deleteOccurrence(seriesId: series.id, day: EventDay(2026, 12, 17), scope: .futureEvents)
        got = await occurrences(store, at(2026, 12, 14, 0), at(2027, 1, 1, 0))
        XCTAssertEqual(got, ["Gym@12-14", "Gym@12-16"])
        var snap = await store.snapshot()
        XCTAssertEqual(snap.events.count, 1)
        XCTAssertEqual(snap.events.first?.recurrence?.until, EventDay(2026, 12, 16))

        // From the first occurrence: the whole series.
        try await store.deleteOccurrence(seriesId: series.id, day: EventDay(2026, 12, 14), scope: .futureEvents)
        snap = await store.snapshot()
        XCTAssertEqual(snap.events, [])
    }

    func testDeletingASeriesDeletesItsEditedOccurrences() async throws {
        let (store, series) = try await makeSeries()
        try await store.updateOccurrence(copy(of: series, on: EventDay(2026, 12, 18), title: "Moved"), day: EventDay(2026, 12, 18), scope: .thisEvent)
        try await store.delete(series.id)
        let events = await store.snapshot().events
        XCTAssertEqual(events, [])
        do { try await store.delete(series.id); XCTFail() } catch LifeStoreError.notFound {}
    }

    func testThisEventOnASingleEventEditsIt() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 8, 10)))
        let c = try await store.createCalendar(name: "C", colorHex: "#000000")
        var e = try await store.add(timedEvent(at(2026, 12, 14, 9), 60, calendarId: c.id))
        e.title = "Renamed"
        try await store.updateOccurrence(e, day: EventDay(2026, 12, 14), scope: .thisEvent)
        try await store.deleteOccurrence(seriesId: e.id, day: EventDay(2026, 12, 14), scope: .thisEvent)
        let events = await store.snapshot().events
        XCTAssertEqual(events, [])
    }

    func testChangesAreLoggedAsActivity() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 8, 10))
        let store = makeStore(dir, clock)
        let c = try await store.createCalendar(name: "C", colorHex: "#000000")
        var e = try await store.add(timedEvent(at(2026, 12, 14, 9), 60, title: "Dentist", calendarId: c.id))
        e.title = "Dentist (moved)"
        try await store.update(e)
        try await store.delete(e.id)
        let log = try ActivityLog(directory: dir).read()
        XCTAssertEqual(log.events.map(\.kind), [.created, .edited, .deleted])
        XCTAssertEqual(log.events.map(\.section), [.calendar, .calendar, .calendar])
        XCTAssertEqual(log.events.map(\.title), ["Dentist", "Dentist (moved)", "Dentist (moved)"])
        XCTAssertEqual(log.events.first?.itemId, e.id.uuidString)
        let snap = await store.snapshot()
        XCTAssertEqual(snap.calendars.count, 1, "activity.jsonl is not read as a calendar")
    }

    func testChangesAreBroadcast() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 8, 10)))
        let stream = await store.changes()
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first?.calendars, [])
        _ = try await store.createCalendar(name: "C", colorHex: "#000000")
        let second = await iterator.next()
        XCTAssertEqual(second?.calendars.map(\.name), ["C"])
    }
}
