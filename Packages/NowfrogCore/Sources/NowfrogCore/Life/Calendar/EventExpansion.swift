import Foundation

/// One appearance of an event: the event itself, or one day of its series.
public struct EventOccurrence: Hashable, Sendable, Identifiable {
    public let event: CalendarEvent
    /// The series day it belongs to (its start day in the event's zone): the key of "this event" edits.
    public let day: EventDay
    public let start: Date
    /// Exclusive; equal to `start` for a zero-length event.
    public let end: Date
    /// The days it covers in the calendar it was expanded for.
    public let firstDay: EventDay
    public let lastDay: EventDay

    public init(event: CalendarEvent, day: EventDay, start: Date, end: Date, firstDay: EventDay, lastDay: EventDay) {
        self.event = event
        self.day = day
        self.start = start
        self.end = end
        self.firstDay = firstDay
        self.lastDay = lastDay
    }

    public var id: String { "\(event.id.uuidString)@\(day)" }
    public var isAllDay: Bool { event.isAllDay }
    public var isRecurring: Bool { event.recurrence != nil }

    public func covers(_ day: EventDay) -> Bool { firstDay <= day && day <= lastDay }
}

/// Turns events and their repeats into occurrences over a range.
public enum EventExpansion {
    /// Safety net against runaway series.
    static let maxSteps = 20_000

    /// Visits the series' days in [from, through] in order (exceptions included); `visit` returns false to stop.
    /// A count is counted from the first occurrence, so deleted occurrences use it up too.
    static func forEachSeriesDay(_ event: CalendarEvent, from: EventDay, through: EventDay, calendar: Calendar,
                                 _ visit: (EventDay) -> Bool) {
        let anchor = event.startDay(calendar)
        guard let rule = event.recurrence else {
            if from <= anchor && anchor <= through { _ = visit(anchor) }
            return
        }
        func next(_ day: EventDay) -> EventDay? {
            Recurrence.nextSeriesDay(after: day, unit: rule.unit, interval: rule.interval, weekdays: rule.weekdays,
                                     anchor: anchor, calendar: calendar)
        }
        var current = anchor
        var index = 1
        // Without a count, steps are counted from the anchor, so jump straight to the range.
        if rule.count == nil, from > anchor {
            guard let first = next(from.adding(days: -1)) else { return }
            current = first
        }
        var steps = 0
        while current <= through, steps < maxSteps {
            if current != anchor, let until = rule.until, current > until { return }
            if let count = rule.count, index > max(count, 1) { return }
            if current >= from, !visit(current) { return }
            guard let n = next(current) else { return }
            current = n
            index += 1
            steps += 1
        }
    }

    /// The occurrences overlapping [from, to), in order. A zero-length one counts when it starts in the range.
    public static func occurrences(of event: CalendarEvent, from: Date, to: Date, calendar: Calendar,
                                   limit: Int = .max) -> [EventOccurrence] {
        guard to >= from, limit > 0 else { return [] }
        let keyCalendar = event.zoneCalendar(calendar)
        let span = event.spanDays(calendar)
        // A day of margin each side covers any zone offset; the span finds occurrences that started earlier.
        let first = EventDay(from, in: keyCalendar).adding(days: -(span + 1))
        let last = EventDay(to, in: keyCalendar).adding(days: 1)
        let excluded = Set(event.exceptions)
        var out: [EventOccurrence] = []
        forEachSeriesDay(event, from: first, through: last, calendar: calendar) { day in
            guard !excluded.contains(day), let o = occurrence(of: event, on: day, calendar: calendar) else { return true }
            if overlaps(o, from, to) { out.append(o) }
            return out.count < limit
        }
        return out
    }

    /// The occurrence on a series day (not checked against the rule or the exceptions). Timed occurrences keep the
    /// wall-clock start and end of the event's zone, so a 09:00–10:00 stays so across daylight-saving changes.
    public static func occurrence(of event: CalendarEvent, on day: EventDay, calendar: Calendar) -> EventOccurrence? {
        let display = EventDay.gregorian(calendar)
        switch event.time {
        case .allDay(let first, let last):
            let lastDay = day.adding(days: max(0, first.days(to: last)))
            return EventOccurrence(event: event, day: day, start: day.start(in: display),
                                   end: lastDay.adding(days: 1).start(in: display), firstDay: day, lastDay: lastDay)
        case .timed(let start, let end, _):
            let zc = event.zoneCalendar(calendar)
            let startDay = EventDay(start, in: zc)
            let length = max(0, end.timeIntervalSince(start))
            var s = start
            var e = end
            if day != startDay {
                let t = zc.dateComponents([.hour, .minute, .second], from: start)
                guard let os = zc.date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                                            hour: t.hour, minute: t.minute, second: t.second)) else { return nil }
                let endDay = day.adding(days: startDay.days(to: EventDay(end, in: zc)))
                let et = zc.dateComponents([.hour, .minute, .second], from: end)
                var oe = zc.date(from: DateComponents(year: endDay.year, month: endDay.month, day: endDay.day,
                                                      hour: et.hour, minute: et.minute, second: et.second))
                    ?? os.addingTimeInterval(length)
                if oe < os { oe = os.addingTimeInterval(length) }
                s = os
                e = oe
            }
            if e < s { e = s }
            let lastInstant = e > s ? e.addingTimeInterval(-1) : s
            return EventOccurrence(event: event, day: day, start: s, end: e,
                                   firstDay: EventDay(s, in: display), lastDay: EventDay(lastInstant, in: display))
        }
    }

    static func overlaps(_ o: EventOccurrence, _ from: Date, _ to: Date) -> Bool {
        if o.end > o.start { return o.end > from && o.start < to }
        return o.start >= from && o.start < to
    }

    /// The series' days before `day` (exceptions included): how much of a count has been used up.
    static func seriesDaysBefore(_ day: EventDay, of event: CalendarEvent, calendar: Calendar) -> [EventDay] {
        var out: [EventDay] = []
        let anchor = event.startDay(calendar)
        guard day > anchor else { return [] }
        forEachSeriesDay(event, from: anchor, through: day.adding(days: -1), calendar: calendar) { d in
            out.append(d)
            return true
        }
        return out
    }
}
