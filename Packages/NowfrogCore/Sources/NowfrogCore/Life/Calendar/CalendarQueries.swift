import Foundation

/// Something shown on a calendar day: an event occurrence or a nowfrog reminder with a due date.
public enum CalendarEntry: Hashable, Sendable, Identifiable {
    case event(EventOccurrence)
    case reminder(Reminder)

    public var id: String {
        switch self {
        case .event(let o): return "event:\(o.id)"
        case .reminder(let r): return "reminder:\(r.id.uuidString)"
        }
    }

    public var title: String {
        switch self {
        case .event(let o): return o.event.title
        case .reminder(let r): return r.title
        }
    }

    public var start: Date {
        switch self {
        case .event(let o): return o.start
        case .reminder(let r): return r.due?.date ?? .distantFuture
        }
    }

    public var end: Date {
        switch self {
        case .event(let o): return o.end
        case .reminder: return start
        }
    }

    /// All-day events and reminders without a time.
    public var isAllDay: Bool {
        switch self {
        case .event(let o): return o.isAllDay
        case .reminder(let r): return !(r.due?.hasTime ?? false)
        }
    }
}

public struct CalendarDayItems: Equatable, Sendable {
    /// Start of the day.
    public let day: Date
    /// All-day events, then reminders without a time.
    public let allDay: [CalendarEntry]
    /// Timed events and reminders, by start.
    public let timed: [CalendarEntry]

    public var all: [CalendarEntry] { allDay + timed }
    public var isEmpty: Bool { allDay.isEmpty && timed.isEmpty }
}

/// Where an item sits in a day's timeline: wall-clock minutes from midnight, and its column among overlapping items.
public struct TimelineSlot: Equatable, Sendable, Identifiable {
    public let id: String
    public let startMinute: Int
    public let endMinute: Int
    public let column: Int
    public let columns: Int
}

public struct EventSearchResult: Equatable, Sendable, Identifiable {
    public let event: CalendarEvent
    /// The next occurrence (or the one in progress); for an event that is over, its last one.
    public let occurrence: EventOccurrence
    public let isUpcoming: Bool
    public var id: String { event.id.uuidString }
}

/// What the calendar views show: occurrences over a range, days with reminders merged in, the agenda, the
/// timeline layout, search and the notification plan. Pure.
public enum CalendarQueries {
    // MARK: Occurrences and reminders

    /// Occurrences overlapping [from, to) of the events in visible calendars, by start (all-day first, longer first).
    public static func visibleOccurrences(_ events: [CalendarEvent], calendars: [EventCalendar], from: Date, to: Date,
                                          calendar: Calendar) -> [EventOccurrence] {
        let hidden = Set(calendars.filter(\.isHidden).map(\.id))
        return sorted(events.filter { !hidden.contains($0.calendarId) }
            .flatMap { EventExpansion.occurrences(of: $0, from: from, to: to, calendar: calendar) })
    }

    static func sorted(_ items: [EventOccurrence]) -> [EventOccurrence] {
        items.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            if a.end != b.end { return a.end > b.end }
            let ta = a.event.title.lowercased(), tb = b.event.title.lowercased()
            if ta != tb { return ta < tb }
            return a.id < b.id
        }
    }

    /// Reminders due in [from, to), completed ones included, by due date then list order.
    public static func remindersDue(_ reminders: [Reminder], from: Date, to: Date) -> [Reminder] {
        ReminderQueries.stable(reminders.filter { r in
            guard let d = r.due?.date else { return false }
            return d >= from && d < to
        }, by: ReminderQueries.byDue)
    }

    /// One day: all-day events and reminders without a time on top, the rest by start.
    public static func dayItems(on date: Date, occurrences: [EventOccurrence], reminders: [Reminder],
                                calendar: Calendar) -> CalendarDayItems {
        let cal = EventDay.gregorian(calendar)
        let key = EventDay(date, in: cal)
        let start = key.start(in: cal), end = key.adding(days: 1).start(in: cal)
        var allDay: [CalendarEntry] = []
        var timed: [CalendarEntry] = []
        for o in sorted(occurrences) {
            if o.isAllDay {
                if o.covers(key) { allDay.append(.event(o)) }
            } else if EventExpansion.overlaps(o, start, end) {
                timed.append(.event(o))
            }
        }
        for r in remindersDue(reminders, from: start, to: end) {
            if r.due?.hasTime == true { timed.append(.reminder(r)) } else { allDay.append(.reminder(r)) }
        }
        timed = timed.enumerated().sorted { a, b in
            a.element.start != b.element.start ? a.element.start < b.element.start : a.offset < b.offset
        }.map(\.element)
        return CalendarDayItems(day: start, allDay: allDay, timed: timed)
    }

    /// The days from `from` (for `days` days) that have something, each with its items.
    public static func agenda(occurrences: [EventOccurrence], reminders: [Reminder], from: Date, days: Int,
                              calendar: Calendar) -> [CalendarDayItems] {
        let cal = EventDay.gregorian(calendar)
        var day = EventDay(from, in: cal)
        let ordered = sorted(occurrences)
        var out: [CalendarDayItems] = []
        for _ in 0..<max(days, 0) {
            let items = dayItems(on: day.start(in: cal), occurrences: ordered, reminders: reminders, calendar: cal)
            if !items.isEmpty { out.append(items) }
            day = day.adding(days: 1)
        }
        return out
    }

    // MARK: Grids

    /// The 6 weeks shown for the month of `date`, from the calendar's first weekday: 42 starts of day.
    public static func monthGrid(for date: Date, calendar: Calendar) -> [Date] {
        let cal = EventDay.gregorian(calendar)
        let d = EventDay(date, in: cal)
        let first = EventDay(d.year, d.month, 1)
        let start = first.adding(days: -((first.weekday - cal.firstWeekday + 7) % 7))
        return (0..<42).map { start.adding(days: $0).start(in: cal) }
    }

    /// The 7 days of the week containing `date`, from the calendar's first weekday.
    public static func week(containing date: Date, calendar: Calendar) -> [Date] {
        let cal = EventDay.gregorian(calendar)
        let d = EventDay(date, in: cal)
        let start = d.adding(days: -((d.weekday - cal.firstWeekday + 7) % 7))
        return (0..<7).map { start.adding(days: $0).start(in: cal) }
    }

    // MARK: Timeline

    /// Positions the timed items of a day: clipped to the day, at least `minimumMinutes` tall (reminders
    /// `reminderMinutes`), overlapping ones side by side in the fewest columns.
    public static func layout(_ entries: [CalendarEntry], day: Date, calendar: Calendar, minimumMinutes: Int = 20,
                              reminderMinutes: Int = 30) -> [TimelineSlot] {
        let cal = EventDay.gregorian(calendar)
        let key = EventDay(day, in: cal)
        let dayStart = key.start(in: cal), dayEnd = key.adding(days: 1).start(in: cal)
        func minute(_ d: Date) -> Int {
            if d <= dayStart { return 0 }
            if d >= dayEnd { return 1440 }
            let c = cal.dateComponents([.hour, .minute], from: d)
            return (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
        struct Item { let id: String; let s: Int; let e: Int }
        var items: [Item] = []
        for entry in entries where !entry.isAllDay {
            let s = entry.start
            var e = entry.end
            if case .reminder = entry { e = s.addingTimeInterval(Double(reminderMinutes) * 60) }
            let inDay = e > s ? (e > dayStart && s < dayEnd) : (s >= dayStart && s < dayEnd)
            guard inDay else { continue }
            var sm = minute(s)
            let em = min(max(minute(e), sm + minimumMinutes), 1440)
            if em - sm < minimumMinutes { sm = max(0, em - minimumMinutes) }
            items.append(Item(id: entry.id, s: sm, e: em))
        }
        items.sort { ($0.s, -$0.e, $0.id) < ($1.s, -$1.e, $1.id) }

        var result: [TimelineSlot] = []
        var cluster: [(Item, Int)] = []
        var columnEnds: [Int] = []
        var clusterEnd = Int.min
        func flush() {
            for (item, column) in cluster {
                result.append(TimelineSlot(id: item.id, startMinute: item.s, endMinute: item.e, column: column,
                                           columns: columnEnds.count))
            }
            cluster = []
            columnEnds = []
            clusterEnd = Int.min
        }
        for item in items {
            if !cluster.isEmpty && item.s >= clusterEnd { flush() }
            if let column = columnEnds.firstIndex(where: { $0 <= item.s }) {
                columnEnds[column] = item.e
                cluster.append((item, column))
            } else {
                columnEnds.append(item.e)
                cluster.append((item, columnEnds.count - 1))
            }
            clusterEnd = max(clusterEnd, item.e)
        }
        flush()
        return result
    }

    // MARK: Search

    /// Events whose title, location or notes contain every word of the query (case and accents ignored): upcoming
    /// ones first, soonest first, then past ones, most recent first. A series appears once.
    public static func search(_ query: String, events: [CalendarEvent], now: Date, calendar: Calendar) -> [EventSearchResult] {
        let words = SearchIndex.fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        var upcoming: [EventSearchResult] = []
        var past: [EventSearchResult] = []
        let horizon = now.addingTimeInterval(20 * 366 * 86400)
        for e in events {
            let haystack = SearchIndex.fold([e.title, e.location, e.notes].joined(separator: "\n"))
            guard words.allSatisfy({ haystack.contains($0) }) else { continue }
            if let next = EventExpansion.occurrences(of: e, from: now, to: horizon, calendar: calendar, limit: 1).first {
                upcoming.append(EventSearchResult(event: e, occurrence: next, isUpcoming: true))
            } else if let last = lastOccurrence(of: e, before: now, calendar: calendar) {
                past.append(EventSearchResult(event: e, occurrence: last, isUpcoming: false))
            }
        }
        upcoming.sort { ($0.occurrence.start, $0.event.title, $0.id) < ($1.occurrence.start, $1.event.title, $1.id) }
        past.sort { ($0.occurrence.start, $0.event.title, $0.id) > ($1.occurrence.start, $1.event.title, $1.id) }
        return upcoming + past
    }

    /// The occurrence an event opens on when no day was picked (a search hit): the next one, else the last one.
    public static func representativeOccurrence(of event: CalendarEvent, now: Date, calendar: Calendar) -> EventOccurrence? {
        let horizon = now.addingTimeInterval(20 * 366 * 86400)
        return EventExpansion.occurrences(of: event, from: now, to: horizon, calendar: calendar, limit: 1).first
            ?? lastOccurrence(of: event, before: now, calendar: calendar)
    }

    static func lastOccurrence(of event: CalendarEvent, before now: Date, calendar: Calendar) -> EventOccurrence? {
        let excluded = Set(event.exceptions)
        var last: EventOccurrence?
        let through = EventDay(now, in: event.zoneCalendar(calendar)).adding(days: 1)
        EventExpansion.forEachSeriesDay(event, from: event.startDay(calendar), through: through, calendar: calendar) { day in
            guard !excluded.contains(day), let o = EventExpansion.occurrence(of: event, on: day, calendar: calendar) else { return true }
            guard o.start < now else { return false }
            last = o
            return true
        }
        return last
    }

    // MARK: Notifications

    /// When an alert fires for an occurrence. For all-day events it keeps the wall clock ("09:00 the day before")
    /// whatever the daylight-saving changes in between.
    public static func alertDate(_ alert: EventAlert, for occurrence: EventOccurrence, calendar: Calendar) -> Date {
        guard occurrence.isAllDay else { return occurrence.start.addingTimeInterval(-Double(alert.minutesBefore) * 60) }
        let cal = EventDay.gregorian(calendar)
        let m = -alert.minutesBefore
        let dayOffset = Int((Double(m) / 1440).rounded(.down))
        let minuteOfDay = m - dayOffset * 1440
        let d = occurrence.firstDay.adding(days: dayOffset)
        return cal.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: minuteOfDay / 60,
                                             minute: minuteOfDay % 60))
            ?? occurrence.start.addingTimeInterval(-Double(alert.minutesBefore) * 60)
    }

    /// The next `limit` alerts within `horizonDays`, soonest first, as local notifications. Hidden calendars alert too.
    public static func notificationPlan(_ events: [CalendarEvent], now: Date, calendar: Calendar, horizonDays: Int = 120,
                                        limit: Int = 60) -> [ScheduledNotification] {
        guard limit > 0 else { return [] }
        let horizonEnd = now.addingTimeInterval(Double(max(horizonDays, 0)) * 86400)
        var items: [ScheduledNotification] = []
        for e in events where !e.alerts.isEmpty {
            let leads = e.alerts.map(\.minutesBefore)
            let before = Double(max(0, leads.max() ?? 0)) * 60
            let after = Double(max(0, -(leads.min() ?? 0))) * 60
            let occurrences = EventExpansion.occurrences(of: e, from: now.addingTimeInterval(-after - 86400),
                                                         to: horizonEnd.addingTimeInterval(before), calendar: calendar)
            for o in occurrences {
                for alert in e.alerts {
                    let at = alertDate(alert, for: o, calendar: calendar)
                    guard at > now, at <= horizonEnd else { continue }
                    items.append(ScheduledNotification(id: "calendar.\(e.id.uuidString).\(o.day).\(alert.minutesBefore)", at: at,
                                                       title: e.title, body: notificationBody(o, alertAt: at, calendar: calendar)))
                }
            }
        }
        return Array(items.sorted { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }.prefix(limit))
    }

    /// "09:00 – 10:00 · Via Roma 1"; the date is added when the alert fires on another day.
    static func notificationBody(_ o: EventOccurrence, alertAt: Date, calendar: Calendar) -> String {
        let cal = EventDay.gregorian(calendar)
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = cal.locale ?? Locale.current
        var parts: [String] = []
        let sameDay = EventDay(alertAt, in: cal) == o.firstDay
        if o.isAllDay {
            f.dateStyle = .medium
            f.timeStyle = .none
            var text = sameDay ? "All day" : f.string(from: o.start)
            if o.lastDay != o.firstDay { text += " – " + f.string(from: o.lastDay.start(in: cal)) }
            parts.append(text)
        } else {
            f.dateStyle = sameDay ? .none : .medium
            f.timeStyle = .short
            let endFormatter = DateFormatter()
            endFormatter.calendar = cal
            endFormatter.timeZone = cal.timeZone
            endFormatter.locale = f.locale
            endFormatter.dateStyle = .none
            endFormatter.timeStyle = .short
            parts.append(o.end > o.start ? "\(f.string(from: o.start)) – \(endFormatter.string(from: o.end))" : f.string(from: o.start))
        }
        if !o.event.location.isEmpty { parts.append(o.event.location) }
        return parts.joined(separator: " · ")
    }
}
