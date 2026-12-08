import Foundation

/// Repeating reminders: where the next occurrence falls.
public enum Recurrence {
    /// Intervals beyond this many units have no next occurrence (nothing sensible, and no overflow).
    static let maxInterval = 10_000

    /// A calendar day, independent of time and zone.
    struct Day: Comparable, Hashable {
        var y: Int, m: Int, d: Int
        static func < (a: Day, b: Day) -> Bool { (a.y, a.m, a.d) < (b.y, b.m, b.d) }
    }

    /// The first occurrence strictly after `due`, or nil when the rule has ended.
    public static func nextOccurrence(after due: DueDate, rule: RepeatRule, calendar: Calendar) -> DueDate? {
        let anchorDate = rule.anchor ?? due.date
        let dueDay = day(of: due.date, calendar)
        let anchorDay = day(of: anchorDate, calendar)
        guard let next = nextDay(after: dueDay, frequency: rule.frequency, anchor: anchorDay, calendar: calendar) else { return nil }
        if let end = rule.end, day(of: end, calendar) < next { return nil }

        let date: Date?
        if due.hasTime {
            let t = calendar.dateComponents([.hour, .minute, .second], from: anchorDate)
            date = calendar.date(from: DateComponents(year: next.y, month: next.m, day: next.d,
                                                      hour: t.hour, minute: t.minute, second: t.second))
        } else {
            date = noon(next, calendar).map { calendar.startOfDay(for: $0) }
        }
        return date.map { DueDate(date: $0, hasTime: due.hasTime) }
    }

    static func nextDay(after due: Day, frequency: RepeatFrequency, anchor: Day, calendar: Calendar) -> Day? {
        switch frequency {
        case .daily:
            return add(days: 1, to: due, calendar)
        case .weekly(let weekdays):
            var set = Set(weekdays.filter { (1...7).contains($0) })
            if set.isEmpty, let w = weekday(anchor, calendar) { set = [w] }
            for k in 1...7 {
                guard let candidate = add(days: k, to: due, calendar) else { return nil }
                if let w = weekday(candidate, calendar), set.contains(w) { return candidate }
            }
            return nil
        case .monthly(let dayOfMonth):
            let target = min(max(dayOfMonth, 1), 31)
            for offset in 0...1 {
                let (y, m) = monthAdding(offset, toYear: due.y, month: due.m)
                guard let last = daysIn(y, m, calendar) else { return nil }
                let candidate = Day(y: y, m: m, d: min(target, last))
                if candidate > due { return candidate }
            }
            return nil
        case .yearly:
            return stepMonths(12, anchor: anchor, after: due, calendar)
        case .everyN(let unit, let rawN):
            let n = max(rawN, 1)
            guard n <= maxInterval else { return nil }
            switch unit {
            case .day: return add(days: n, to: due, calendar)
            case .week: return add(days: 7 * n, to: due, calendar)
            case .month: return stepMonths(n, anchor: anchor, after: due, calendar)
            case .year: return stepMonths(12 * n, anchor: anchor, after: due, calendar)
            }
        }
    }

    /// The first day of the series `anchor + k·months` (k may be negative), with the anchor's day clamped to
    /// each month's length, that falls after `due`.
    static func stepMonths(_ months: Int, anchor: Day, after due: Day, _ calendar: Calendar) -> Day? {
        let a = anchor.y * 12 + (anchor.m - 1)
        let d = due.y * 12 + (due.m - 1)
        // Floor division, then one step back to be sure not to skip a candidate.
        var k = Int((Double(d - a) / Double(months)).rounded(.down)) - 1
        for _ in 0..<5 {
            let index = a + k * months
            let y = Int((Double(index) / 12).rounded(.down))
            let m = index - y * 12 + 1
            guard let last = daysIn(y, m, calendar) else { return nil }
            let candidate = Day(y: y, m: m, d: min(anchor.d, last))
            if candidate > due { return candidate }
            k += 1
        }
        return nil
    }

    /// Calendar events: the first day of the series after `day`. Steps are counted from `anchor` (the series'
    /// first day), so `day` may be any day, not only an occurrence. Days and weeks are plain day arithmetic; weeks
    /// run Monday to Sunday and the anchor's week is week 0; months and years keep the anchor's day, clamped to
    /// short months (the 31st, 29 February). Before the anchor the answer is the anchor. Nil for unusable intervals.
    static func nextSeriesDay(after day: EventDay, unit: RepeatUnit, interval: Int, weekdays: [Int],
                              anchor: EventDay, calendar: Calendar) -> EventDay? {
        let n = max(interval, 1)
        guard n <= maxInterval else { return nil }
        if day < anchor { return anchor }
        let a = anchor.dayNumber, d = day.dayNumber
        switch unit {
        case .day:
            return EventDay(dayNumber: a + ((d - a) / n + 1) * n)
        case .week:
            var set = Set(weekdays.filter { (1...7).contains($0) })
            if set.isEmpty { set = [anchor.weekday] }
            let week0 = a - (anchor.weekday + 5) % 7
            var c = d + 1
            // At most: the rest of this week, one jump, one full week.
            for _ in 0..<4 {
                let w = (c - week0) / 7
                if w % n != 0 {
                    c = week0 + (w / n + 1) * n * 7
                    continue
                }
                let weekEnd = week0 + w * 7 + 6
                while c <= weekEnd {
                    if set.contains(EventDay.weekday(ofDayNumber: c)) { return EventDay(dayNumber: c) }
                    c += 1
                }
            }
            return nil
        case .month, .year:
            let months = unit == .month ? n : 12 * n
            let next = stepMonths(months, anchor: Day(y: anchor.year, m: anchor.month, d: anchor.day),
                                  after: Day(y: day.year, m: day.month, d: day.day), EventDay.gregorian(calendar))
            return next.map { EventDay($0.y, $0.m, $0.d) }
        }
    }

    // MARK: Calendar helpers (noon avoids every daylight-saving edge)

    static func day(of date: Date, _ calendar: Calendar) -> Day {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return Day(y: c.year ?? 1970, m: c.month ?? 1, d: c.day ?? 1)
    }

    static func noon(_ day: Day, _ calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: day.y, month: day.m, day: day.d, hour: 12))
    }

    static func add(days: Int, to day: Day, _ calendar: Calendar) -> Day? {
        guard let base = noon(day, calendar), let moved = calendar.date(byAdding: .day, value: days, to: base) else { return nil }
        return self.day(of: moved, calendar)
    }

    static func weekday(_ day: Day, _ calendar: Calendar) -> Int? {
        noon(day, calendar).map { calendar.component(.weekday, from: $0) }
    }

    static func daysIn(_ y: Int, _ m: Int, _ calendar: Calendar) -> Int? {
        guard let first = noon(Day(y: y, m: m, d: 1), calendar) else { return nil }
        return calendar.range(of: .day, in: .month, for: first)?.count
    }

    static func monthAdding(_ offset: Int, toYear y: Int, month m: Int) -> (Int, Int) {
        let index = y * 12 + (m - 1) + offset
        return (index / 12, index % 12 + 1)
    }
}
