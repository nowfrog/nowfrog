import Foundation

public struct CalendarSnapshot: Equatable, Sendable {
    /// In the user's order.
    public var calendars: [EventCalendar]
    /// Every event, calendar by calendar (series once each, with their edited occurrences as separate events).
    public var events: [CalendarEvent]

    public init(calendars: [EventCalendar], events: [CalendarEvent]) {
        self.calendars = calendars
        self.events = events
    }
}

/// Which occurrences of a repeating event a change applies to: one, it and the ones after it, or the whole series
/// (past occurrences included).
public enum EventEditScope: String, Sendable, Hashable {
    case thisEvent, futureEvents, allEvents
}

/// The Calendar section: `Documents/Calendar/<calendarId>.json` holds a calendar and its events,
/// `calendars.json` the order of the calendars. The files are the truth.
public actor CalendarStore {
    public let directory: URL
    public let activity: ActivityLog
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private struct Entry {
        var calendar: EventCalendar
        var events: [CalendarEvent]
        var url: URL
    }

    private var entries: [UUID: Entry] = [:]
    private var calendarOrder: [UUID] = []
    private var loaded = false
    public private(set) var lastReport = LoadReport(loaded: 0, skipped: [])
    private var listeners = Broadcaster<CalendarSnapshot>()

    static let indexName = "calendars"

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
        self.now = now
        self.calendar = calendar
    }

    // MARK: Reading

    @discardableResult
    public func load() -> LoadReport {
        var skipped: [SkippedFile] = []
        var order: [UUID] = []
        do {
            order = try JSONFileStore(directory: directory).read(CalendarsIndex.self, name: Self.indexName)?.order ?? []
        } catch JSONFileError.corrupt(let movedTo) {
            skipped.append(SkippedFile(name: "\(Self.indexName).json", reason: "Unreadable, moved to \(movedTo.lastPathComponent)"))
        } catch {
            skipped.append(SkippedFile(name: "\(Self.indexName).json", reason: SectionFiles.describe(error)))
        }

        var found: [UUID: Entry] = [:]
        var seenEvents = Set<UUID>()
        let decoder = JSONFileStore.makeDecoder()
        for url in SectionFiles.jsonFiles(in: directory, excluding: ["\(Self.indexName).json"]) {
            do {
                let file = try decoder.decode(CalendarFile.self, from: Data(contentsOf: url))
                if let other = found[file.calendar.id] {
                    skipped.append(SkippedFile(name: url.lastPathComponent, reason: "Same calendar id as \(other.url.lastPathComponent)"))
                    continue
                }
                var events: [CalendarEvent] = []
                for var e in file.events where !seenEvents.contains(e.id) {
                    seenEvents.insert(e.id)
                    e.calendarId = file.calendar.id
                    events.append(e)
                }
                found[file.calendar.id] = Entry(calendar: file.calendar, events: events, url: url)
            } catch {
                skipped.append(SkippedFile(name: url.lastPathComponent, reason: SectionFiles.describe(error)))
            }
        }
        entries = found
        calendarOrder = order
        loaded = true
        lastReport = LoadReport(loaded: found.count, skipped: skipped)
        listeners.send(makeSnapshot())
        return lastReport
    }

    private func ensureLoaded() {
        if !loaded { load() }
    }

    private func orderedCalendars(_ entries: [UUID: Entry]) -> [EventCalendar] {
        let position = Dictionary(calendarOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return entries.values.map(\.calendar).sorted {
            (position[$0.id] ?? .max, $0.order, $0.name, $0.id.uuidString) < (position[$1.id] ?? .max, $1.order, $1.name, $1.id.uuidString)
        }
    }

    private func makeSnapshot() -> CalendarSnapshot {
        let calendars = orderedCalendars(entries)
        return CalendarSnapshot(calendars: calendars, events: calendars.flatMap { entries[$0.id]?.events ?? [] })
    }

    public func snapshot() -> CalendarSnapshot {
        ensureLoaded()
        return makeSnapshot()
    }

    public func event(_ id: UUID) -> CalendarEvent? {
        ensureLoaded()
        return Self.locate(id, in: entries).map { entries[$0.calendar]!.events[$0.index] }
    }

    public func changes() -> AsyncStream<CalendarSnapshot> {
        ensureLoaded()
        return listeners.subscribe(initial: makeSnapshot())
    }

    // MARK: Calendars

    /// `id`: a calendar Claude created (its id comes from the Worker); refused when already in use.
    public func createCalendar(name: String, colorHex: String, id: UUID? = nil) throws -> EventCalendar {
        ensureLoaded()
        if let id, entries[id] != nil { throw LifeStoreError.invalid("That calendar already exists.") }
        let order = (entries.values.map(\.calendar.order).max() ?? -1).saturatingAdd(1)
        let cal = EventCalendar(id: id ?? UUID(), name: try Self.clean(name, "Give the calendar a name."), colorHex: colorHex,
                                order: order)
        let entry = Entry(calendar: cal, events: [], url: directory.appendingPathComponent("\(cal.id.uuidString).json"))
        try write(entry)
        entries[cal.id] = entry
        calendarOrder = orderedCalendars(entries).map(\.id)
        try writeIndex()
        publish()
        return cal
    }

    /// Name, colour and visibility; the order changes with `moveCalendars`.
    public func updateCalendar(_ updated: EventCalendar) throws {
        ensureLoaded()
        guard var entry = entries[updated.id] else { throw LifeStoreError.notFound }
        entry.calendar.name = try Self.clean(updated.name, "Give the calendar a name.")
        entry.calendar.colorHex = updated.colorHex
        entry.calendar.isHidden = updated.isHidden
        try write(entry)
        entries[updated.id] = entry
        publish()
    }

    public func setHidden(_ id: UUID, _ hidden: Bool) throws {
        ensureLoaded()
        guard var entry = entries[id] else { throw LifeStoreError.notFound }
        guard entry.calendar.isHidden != hidden else { return }
        entry.calendar.isHidden = hidden
        try write(entry)
        entries[id] = entry
        publish()
    }

    /// Moves the calendar's file, events included, to `Calendar/.trash/`.
    public func deleteCalendar(_ id: UUID) throws {
        ensureLoaded()
        guard let entry = entries[id] else { throw LifeStoreError.notFound }
        try SectionFiles.moveToTrash(entry.url, directory: directory)
        entries[id] = nil
        calendarOrder.removeAll { $0 == id }
        try writeIndex()
        publish()
    }

    public func moveCalendars(_ ids: [UUID]) throws {
        ensureLoaded()
        var order = ids.filter { entries[$0] != nil }
        order += orderedCalendars(entries).map(\.id).filter { !order.contains($0) }
        for (i, id) in order.enumerated() where entries[id]!.calendar.order != i {
            entries[id]!.calendar.order = i
            try write(entries[id]!)
        }
        calendarOrder = order
        try writeIndex()
        publish()
    }

    /// The first visible calendar (else the first), created ("Calendar") when there is none: where new events go.
    public func defaultCalendarID() throws -> UUID {
        ensureLoaded()
        let ordered = orderedCalendars(entries)
        if let c = ordered.first(where: { !$0.isHidden }) ?? ordered.first { return c.id }
        return try createCalendar(name: "Calendar", colorHex: EventCalendar.defaultColor).id
    }

    // MARK: Events

    public func add(_ event: CalendarEvent) throws -> CalendarEvent {
        ensureLoaded()
        var e = try normalize(event)
        guard entries[e.calendarId] != nil else { throw LifeStoreError.notFound }
        if Self.locate(e.id, in: entries) != nil { e.id = UUID() }
        e.createdAt = now()
        var working = entries
        working[e.calendarId]!.events.append(e)
        try commit(working, changed: [e.calendarId])
        log(.created, e)
        return e
    }

    /// Saves every field of an event; for a series, all its occurrences. Changing a series' repeat pattern or first
    /// day drops its deleted and separately edited occurrences, which no longer match its days.
    public func update(_ event: CalendarEvent) throws {
        ensureLoaded()
        var working = entries
        var changed = Set<UUID>()
        let e = try replaceWhole(event, in: &working, changed: &changed)
        try commit(working, changed: changed)
        log(.edited, e)
    }

    /// Saves an edit made on one occurrence (`day`) of the series `edited.id`: only that one (it becomes an event of
    /// its own) or that one and the ones after it (the series is split there). A single event is simply updated.
    public func updateOccurrence(_ edited: CalendarEvent, day: EventDay, scope: EventEditScope) throws {
        ensureLoaded()
        guard let at = Self.locate(edited.id, in: entries) else { throw LifeStoreError.notFound }
        let series = entries[at.calendar]!.events[at.index]
        guard let rule = series.recurrence else { return try update(edited) }
        var working = entries
        var changed = Set<UUID>()
        var logged: CalendarEvent
        switch scope {
        case .thisEvent:
            var single = try normalize(edited)
            guard working[single.calendarId] != nil else { throw LifeStoreError.notFound }
            single.id = UUID()
            single.recurrence = nil
            single.exceptions = []
            single.seriesId = series.id
            single.originalDay = day
            single.createdAt = now()
            var master = series
            master.exceptions = Array(Set(master.exceptions + [day])).sorted()
            Self.removeEvents(in: &working, changed: &changed) { $0.seriesId == series.id && $0.originalDay == day }
            Self.put(master, in: &working, changed: &changed)
            Self.put(single, in: &working, changed: &changed)
            logged = single
        case .allEvents:
            // The edit was made on the occurrence of `day`: move its date back to the series' first day, so the
            // whole series (past included) takes the new title, time, place, alerts and repeat without moving.
            var whole = edited
            whole.id = series.id
            whole.time = Self.shifted(edited.time, days: day.days(to: series.startDay(calendar)),
                                      calendar: edited.zoneCalendar(calendar))
            whole.exceptions = series.exceptions
            whole.seriesId = nil
            whole.originalDay = nil
            logged = try replaceWhole(whole, in: &working, changed: &changed)
        case .futureEvents:
            if day <= series.startDay(calendar) {
                logged = try replaceWhole(edited, in: &working, changed: &changed)
                break
            }
            let usedCount = EventExpansion.seriesDaysBefore(day, of: series, calendar: calendar).count
            Self.put(truncated(series, before: day, usedCount: usedCount), in: &working, changed: &changed)

            var next = try normalize(edited)
            guard working[next.calendarId] != nil else { throw LifeStoreError.notFound }
            next.id = UUID()
            next.seriesId = nil
            next.originalDay = nil
            next.createdAt = now()
            if var r = next.recurrence, r == rule, let count = rule.count {
                r.count = max(1, count - usedCount)
                next.recurrence = r
            }
            let samePattern = next.recurrence.map { $0.samePattern(as: rule) } ?? false
                && next.startDay(calendar) == day
            if samePattern {
                next.exceptions = series.exceptions.filter { $0 >= day }
                for (cid, entry) in working {
                    for i in entry.events.indices where entry.events[i].seriesId == series.id && (entry.events[i].originalDay ?? day) >= day {
                        working[cid]!.events[i].seriesId = next.id
                        changed.insert(cid)
                    }
                }
            } else {
                next.exceptions = []
                Self.removeEvents(in: &working, changed: &changed) { $0.seriesId == series.id && ($0.originalDay ?? day) >= day }
            }
            Self.put(next, in: &working, changed: &changed)
            logged = next
        }
        try commit(working, changed: changed)
        log(.edited, logged)
    }

    /// Deletes an event; for a series, all its occurrences, the separately edited ones included.
    public func delete(_ id: UUID) throws {
        ensureLoaded()
        guard let at = Self.locate(id, in: entries) else { throw LifeStoreError.notFound }
        let e = entries[at.calendar]!.events[at.index]
        var working = entries
        var changed = Set<UUID>()
        Self.removeEvents(in: &working, changed: &changed) { $0.id == id || $0.seriesId == id }
        try commit(working, changed: changed)
        log(.deleted, e)
    }

    /// Deletes one occurrence (`day`) of a series, or it and the ones after it. A single event is simply deleted.
    public func deleteOccurrence(seriesId: UUID, day: EventDay, scope: EventEditScope) throws {
        ensureLoaded()
        guard let at = Self.locate(seriesId, in: entries) else { throw LifeStoreError.notFound }
        let series = entries[at.calendar]!.events[at.index]
        guard series.recurrence != nil else { return try delete(seriesId) }
        var working = entries
        var changed = Set<UUID>()
        switch scope {
        case .thisEvent:
            var master = series
            master.exceptions = Array(Set(master.exceptions + [day])).sorted()
            Self.put(master, in: &working, changed: &changed)
            Self.removeEvents(in: &working, changed: &changed) { $0.seriesId == seriesId && $0.originalDay == day }
        case .allEvents:
            return try delete(seriesId)
        case .futureEvents:
            if day <= series.startDay(calendar) { return try delete(seriesId) }
            let usedCount = EventExpansion.seriesDaysBefore(day, of: series, calendar: calendar).count
            Self.put(truncated(series, before: day, usedCount: usedCount), in: &working, changed: &changed)
            Self.removeEvents(in: &working, changed: &changed) { $0.seriesId == seriesId && ($0.originalDay ?? day) >= day }
        }
        try commit(working, changed: changed)
        log(.deleted, series)
    }

    // MARK: Helpers

    /// `time` moved by whole days, keeping the wall-clock times of a timed event in its own zone.
    static func shifted(_ time: EventTime, days: Int, calendar: Calendar) -> EventTime {
        guard days != 0 else { return time }
        switch time {
        case .allDay(let first, let last):
            return .allDay(first: first.adding(days: days), last: last.adding(days: days))
        case .timed(let start, let end, let zone):
            let s = calendar.date(byAdding: .day, value: days, to: start) ?? start
            let e = calendar.date(byAdding: .day, value: days, to: end) ?? end
            return .timed(start: s, end: e, timeZone: zone)
        }
    }

    /// The whole-event replacement behind `update`, on a working copy.
    private func replaceWhole(_ event: CalendarEvent, in working: inout [UUID: Entry], changed: inout Set<UUID>) throws -> CalendarEvent {
        guard let at = Self.locate(event.id, in: working) else { throw LifeStoreError.notFound }
        guard working[event.calendarId] != nil else { throw LifeStoreError.notFound }
        let old = working[at.calendar]!.events[at.index]
        var e = try normalize(event)
        e.createdAt = old.createdAt
        if let oldRule = old.recurrence {
            let same = e.recurrence.map { $0.samePattern(as: oldRule) } ?? false
            if !same || e.startDay(calendar) != old.startDay(calendar) {
                e.exceptions = []
                Self.removeEvents(in: &working, changed: &changed) { $0.seriesId == old.id }
            }
        }
        if e.recurrence == nil { e.exceptions = [] }
        Self.put(e, in: &working, changed: &changed)
        return e
    }

    /// The series ending just before `day`: its count becomes what was used up, or it ends the day before.
    private func truncated(_ series: CalendarEvent, before day: EventDay, usedCount: Int) -> CalendarEvent {
        var s = series
        guard var rule = s.recurrence else { return s }
        if rule.count != nil {
            rule.count = max(1, usedCount)
        } else {
            let last = day.adding(days: -1)
            rule.until = min(rule.until ?? last, last)
        }
        s.recurrence = rule
        s.exceptions = s.exceptions.filter { $0 < day }
        return s
    }

    /// Tidies an event before it is saved.
    private func normalize(_ event: CalendarEvent) throws -> CalendarEvent {
        var e = event
        let title = e.title.trimmingCharacters(in: .whitespacesAndNewlines)
        e.title = title.isEmpty ? "New Event" : title
        e.location = e.location.trimmingCharacters(in: .whitespacesAndNewlines)
        e.notes = e.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        switch e.time {
        case .allDay(let first, let last):
            guard last >= first else { throw LifeStoreError.invalid("The event ends before it starts.") }
        case .timed(let start, let end, let zone):
            guard end >= start else { throw LifeStoreError.invalid("The event ends before it starts.") }
            if TimeZone(identifier: zone) == nil { e.time = .timed(start: start, end: end, timeZone: calendar.timeZone.identifier) }
        }
        if var r = e.recurrence {
            r.interval = min(max(r.interval, 1), Recurrence.maxInterval)
            r.weekdays = r.unit == .week ? Array(Set(r.weekdays.filter { (1...7).contains($0) })).sorted() : []
            if let c = r.count { r.count = max(c, 1) }
            e.recurrence = r
        }
        e.exceptions = Array(Set(e.exceptions)).sorted()
        var seen = Set<Int>()
        e.alerts = e.alerts.filter { seen.insert($0.minutesBefore).inserted }.sorted { $0.minutesBefore > $1.minutesBefore }
        return e
    }

    private static func locate(_ id: UUID, in entries: [UUID: Entry]) -> (calendar: UUID, index: Int)? {
        for (cid, entry) in entries {
            if let i = entry.events.firstIndex(where: { $0.id == id }) { return (cid, i) }
        }
        return nil
    }

    /// Replaces the event with the same id (moving it if its calendar changed) or appends it to its calendar.
    private static func put(_ event: CalendarEvent, in working: inout [UUID: Entry], changed: inout Set<UUID>) {
        if let at = locate(event.id, in: working) {
            if at.calendar == event.calendarId {
                working[at.calendar]!.events[at.index] = event
                changed.insert(at.calendar)
                return
            }
            working[at.calendar]!.events.remove(at: at.index)
            changed.insert(at.calendar)
        }
        working[event.calendarId]?.events.append(event)
        changed.insert(event.calendarId)
    }

    private static func removeEvents(in working: inout [UUID: Entry], changed: inout Set<UUID>,
                                     where match: (CalendarEvent) -> Bool) {
        for (cid, entry) in working where entry.events.contains(where: match) {
            working[cid]!.events.removeAll(where: match)
            changed.insert(cid)
        }
    }

    /// Writes the changed calendars' files, then makes the working copy current.
    private func commit(_ working: [UUID: Entry], changed: Set<UUID>) throws {
        for id in changed.sorted(by: { $0.uuidString < $1.uuidString }) {
            if let entry = working[id] { try write(entry) }
        }
        entries = working
        publish()
    }

    private func log(_ kind: ActivityKind, _ event: CalendarEvent) {
        try? activity.append(ActivityEvent(section: .calendar, kind: kind, itemId: event.id.uuidString, title: event.title,
                                           at: now(), value: nil))
    }

    private func write(_ entry: Entry) throws {
        try SectionFiles.write(CalendarFile(calendar: entry.calendar, events: entry.events), to: entry.url)
    }

    private func writeIndex() throws {
        try SectionFiles.write(CalendarsIndex(order: calendarOrder), to: directory.appendingPathComponent("\(Self.indexName).json"))
    }

    private func publish() {
        listeners.send(makeSnapshot())
    }

    static func clean(_ text: String, _ message: String) throws -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw LifeStoreError.invalid(message) }
        return t
    }
}
