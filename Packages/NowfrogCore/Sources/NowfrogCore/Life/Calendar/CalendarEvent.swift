import Foundation

/// A calendar day ("2026-12-14"), independent of time and zone. Gregorian; day arithmetic is plain integer math,
/// so it never meets a daylight-saving change.
public struct EventDay: Codable, Comparable, Hashable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(_ year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day `date` falls on in `calendar`'s time zone.
    public init(_ date: Date, in calendar: Calendar) {
        let c = Self.gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        self.init(c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// Days since 1 January 1970 (negative before).
    public init(dayNumber: Int) {
        // Howard Hinnant's civil_from_days.
        let z = dayNumber + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        self.init(yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    /// "YYYY-MM-DD"; nil for anything else, including days that do not exist.
    public init?(string: String) {
        let parts = string.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        let day = EventDay(y, m, d)
        guard EventDay(dayNumber: day.dayNumber) == day else { return nil }
        self = day
    }

    /// Days since 1 January 1970 (negative before).
    public var dayNumber: Int {
        // Howard Hinnant's days_from_civil.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    public func adding(days: Int) -> EventDay { EventDay(dayNumber: dayNumber + days) }

    public func days(to other: EventDay) -> Int { other.dayNumber - dayNumber }

    /// 1 = Sunday … 7 = Saturday, as `Calendar`'s weekday.
    public var weekday: Int { Self.weekday(ofDayNumber: dayNumber) }

    static func weekday(ofDayNumber n: Int) -> Int {
        // 1 January 1970 was a Thursday (5).
        ((n + 4) % 7 + 7) % 7 + 1
    }

    /// The first instant of the day in `calendar`'s time zone.
    public func start(in calendar: Calendar) -> Date {
        let cal = Self.gregorian(calendar)
        let noon = cal.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
            ?? Date(timeIntervalSince1970: Double(dayNumber) * 86400)
        return cal.startOfDay(for: noon)
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public static func < (a: EventDay, b: EventDay) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let day = EventDay(string: text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a day (YYYY-MM-DD): \(text)")
        }
        self = day
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }

    /// The calendar's zone, locale and first weekday on a Gregorian calendar: event days are always Gregorian.
    static func gregorian(_ calendar: Calendar) -> Calendar {
        if calendar.identifier == .gregorian { return calendar }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = calendar.timeZone
        c.locale = calendar.locale
        c.firstWeekday = calendar.firstWeekday
        c.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
        return c
    }
}

/// A calendar the events belong to ("Personal", "Work"…).
public struct EventCalendar: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// "#RRGGBB"
    public var colorHex: String
    /// Hidden calendars stay in the files and keep their alerts; the views leave their events out.
    public var isHidden: Bool
    public var order: Int

    public static let defaultColor = "#FF453A"

    public init(id: UUID = UUID(), name: String, colorHex: String = EventCalendar.defaultColor, isHidden: Bool = false,
                order: Int = 0) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isHidden = isHidden
        self.order = order
    }

    private enum CodingKeys: String, CodingKey { case id, name, colorHex, isHidden = "hidden", order }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? Self.defaultColor
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
    }
}

/// How an event repeats: every `interval` days, weeks (on `weekdays`), months (same day, clamped to short months)
/// or years, until a day (inclusive) and/or for `count` occurrences. The event's own start is always the first.
public struct EventRecurrence: Codable, Equatable, Hashable, Sendable {
    public var unit: RepeatUnit
    public var interval: Int
    /// Weekly only. 1 = Sunday … 7 = Saturday; empty: the start's weekday.
    public var weekdays: [Int]
    /// Last day an occurrence may start on (inclusive).
    public var until: EventDay?
    /// Number of occurrences, deleted ones included.
    public var count: Int?

    public init(unit: RepeatUnit, interval: Int = 1, weekdays: [Int] = [], until: EventDay? = nil, count: Int? = nil) {
        self.unit = unit
        self.interval = interval
        self.weekdays = weekdays
        self.until = until
        self.count = count
    }

    /// Same occurrence days for the same start: unit, interval and weekdays (the end is not part of it).
    func samePattern(as other: EventRecurrence) -> Bool {
        unit == other.unit && max(interval, 1) == max(other.interval, 1)
            && Set(weekdays) == Set(other.weekdays)
    }

    private enum CodingKeys: String, CodingKey { case unit, interval, weekdays, until, count }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unit = try c.decode(RepeatUnit.self, forKey: .unit)
        interval = try c.decodeIfPresent(Int.self, forKey: .interval) ?? 1
        weekdays = try c.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
        until = try c.decodeIfPresent(EventDay.self, forKey: .until)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(unit, forKey: .unit)
        try c.encode(interval, forKey: .interval)
        if !weekdays.isEmpty { try c.encode(weekdays, forKey: .weekdays) }
        try c.encodeIfPresent(until, forKey: .until)
        try c.encodeIfPresent(count, forKey: .count)
    }
}

/// A local notification before (or after) an occurrence's start. For all-day events the start is midnight of the
/// first day, so -540 is 09:00 that day and 900 is 09:00 the day before.
public struct EventAlert: Codable, Equatable, Hashable, Sendable {
    public var minutesBefore: Int

    public init(minutesBefore: Int) {
        self.minutesBefore = minutesBefore
    }
}

public enum EventTime: Equatable, Hashable, Sendable {
    /// From the first to the last day, both included, whatever the time zone.
    case allDay(first: EventDay, last: EventDay)
    /// Instants; `timeZone` (an identifier) is the zone whose wall clock repeats keep.
    case timed(start: Date, end: Date, timeZone: String)
}

public struct CalendarEvent: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var calendarId: UUID
    public var title: String
    public var location: String
    public var notes: String
    public var time: EventTime
    /// Stored as `repeat` in the file.
    public var recurrence: EventRecurrence?
    /// Occurrence days taken out of the series (deleted, or edited on their own).
    public var exceptions: [EventDay]
    public var alerts: [EventAlert]
    /// Set on an occurrence edited on its own ("this event"): the series it came from and the day it replaces.
    public var seriesId: UUID?
    public var originalDay: EventDay?
    public var createdAt: Date

    public init(id: UUID = UUID(), calendarId: UUID, title: String, location: String = "", notes: String = "",
                time: EventTime, recurrence: EventRecurrence? = nil, exceptions: [EventDay] = [],
                alerts: [EventAlert] = [], seriesId: UUID? = nil, originalDay: EventDay? = nil,
                createdAt: Date = Date(timeIntervalSince1970: 0)) {
        self.id = id
        self.calendarId = calendarId
        self.title = title
        self.location = location
        self.notes = notes
        self.time = time
        self.recurrence = recurrence
        self.exceptions = exceptions
        self.alerts = alerts
        self.seriesId = seriesId
        self.originalDay = originalDay
        self.createdAt = createdAt
    }

    public var isAllDay: Bool {
        if case .allDay = time { return true }
        return false
    }

    /// The calendar whose wall clock the event keeps: its own zone for timed events, `calendar`'s otherwise.
    public func zoneCalendar(_ calendar: Calendar) -> Calendar {
        var c = EventDay.gregorian(calendar)
        if case .timed(_, _, let zone) = time, let tz = TimeZone(identifier: zone) { c.timeZone = tz }
        return c
    }

    /// The series' first day: the first day of an all-day event, the start's day (in the event's zone) otherwise.
    public func startDay(_ calendar: Calendar) -> EventDay {
        switch time {
        case .allDay(let first, _): return first
        case .timed(let start, _, _): return EventDay(start, in: zoneCalendar(calendar))
        }
    }

    /// How many days after its start day the event ends (0 for a same-day event).
    func spanDays(_ calendar: Calendar) -> Int {
        switch time {
        case .allDay(let first, let last): return max(0, first.days(to: last))
        case .timed(let start, let end, _):
            let zc = zoneCalendar(calendar)
            return max(0, EventDay(start, in: zc).days(to: EventDay(end, in: zc)))
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, calendarId, title, location, notes, allDay, start, end, timeZone, startDay, endDay
        case recurrence = "repeat", exceptions, alerts, seriesId, originalDay, createdAt
    }

    /// Files may be written by hand: `id`, `title` and a start (`start`, or `startDay` with `allDay`) are enough.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        calendarId = try c.decodeIfPresent(UUID.self, forKey: .calendarId) ?? UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        let allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay) ?? c.contains(.startDay)
        if allDay {
            let first = try c.decode(EventDay.self, forKey: .startDay)
            let last = try c.decodeIfPresent(EventDay.self, forKey: .endDay) ?? first
            time = .allDay(first: first, last: last)
        } else {
            let start = try c.decode(Date.self, forKey: .start)
            let end = try c.decodeIfPresent(Date.self, forKey: .end) ?? start.addingTimeInterval(3600)
            let zone = try c.decodeIfPresent(String.self, forKey: .timeZone) ?? TimeZone.current.identifier
            time = .timed(start: start, end: end, timeZone: zone)
        }
        recurrence = try c.decodeIfPresent(EventRecurrence.self, forKey: .recurrence)
        exceptions = try c.decodeIfPresent([EventDay].self, forKey: .exceptions) ?? []
        alerts = try c.decodeIfPresent([EventAlert].self, forKey: .alerts) ?? []
        seriesId = try c.decodeIfPresent(UUID.self, forKey: .seriesId)
        originalDay = try c.decodeIfPresent(EventDay.self, forKey: .originalDay)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(calendarId, forKey: .calendarId)
        try c.encode(title, forKey: .title)
        try c.encode(location, forKey: .location)
        try c.encode(notes, forKey: .notes)
        switch time {
        case .allDay(let first, let last):
            try c.encode(true, forKey: .allDay)
            try c.encode(first, forKey: .startDay)
            try c.encode(last, forKey: .endDay)
        case .timed(let start, let end, let zone):
            try c.encode(false, forKey: .allDay)
            try c.encode(start, forKey: .start)
            try c.encode(end, forKey: .end)
            try c.encode(zone, forKey: .timeZone)
        }
        try c.encodeIfPresent(recurrence, forKey: .recurrence)
        try c.encode(exceptions, forKey: .exceptions)
        try c.encode(alerts, forKey: .alerts)
        try c.encodeIfPresent(seriesId, forKey: .seriesId)
        try c.encodeIfPresent(originalDay, forKey: .originalDay)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// `Calendar/<calendarId>.json`: a calendar and its events.
public struct CalendarFile: Codable, Equatable, Sendable {
    public var calendar: EventCalendar
    public var events: [CalendarEvent]

    public init(calendar: EventCalendar, events: [CalendarEvent]) {
        self.calendar = calendar
        self.events = events
    }

    private enum CodingKeys: String, CodingKey { case calendar, events }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        calendar = try c.decode(EventCalendar.self, forKey: .calendar)
        events = try c.decodeIfPresent([CalendarEvent].self, forKey: .events) ?? []
    }
}

/// `Calendar/calendars.json`: the order of the calendars.
public struct CalendarsIndex: Codable, Equatable, Sendable {
    public var order: [UUID]
    public init(order: [UUID]) { self.order = order }
}
