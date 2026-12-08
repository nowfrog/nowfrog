import Foundation

// Stats periods in local time (week from Monday 00:00, month, year, All Time) and spans of constant UTC offset, to
// count local days and hours in SQL across daylight saving changes (SF `core/stats/time.ts`). Boundaries are built on
// the calendar (local midnight), so a day can last 23 or 25 hours. Local time = the injected calendar's time zone.

public enum StatsPeriodKind: String, Sendable, CaseIterable {
    case week, month, year, all
}

/// Interval in ms, `[start, end)`.
public struct StatsTimeRange: Equatable, Hashable, Sendable {
    public var start: Int64
    public var end: Int64
    public init(start: Int64, end: Int64) { self.start = start; self.end = end }
}

/// Keys: `week:2026-11-16` (Monday), `month:2026-11`, `year:2026`, `all`.
public struct StatsPeriod: Equatable, Hashable, Sendable {
    public var kind: StatsPeriodKind
    public var key: String
    public var start: Int64
    public var end: Int64
    public init(kind: StatsPeriodKind, key: String, start: Int64, end: Int64) {
        self.kind = kind; self.key = key; self.start = start; self.end = end
    }
    public var range: StatsTimeRange { StatsTimeRange(start: start, end: end) }
}

/// Span with the same UTC offset (`offsetMs`, positive east of UTC).
public struct OffsetSegment: Equatable, Hashable, Sendable {
    public var start: Int64
    public var end: Int64
    public var offsetMs: Int64
    public init(start: Int64, end: Int64, offsetMs: Int64) { self.start = start; self.end = end; self.offsetMs = offsetMs }
}

/// SF RangeErrors of time.ts.
public enum StatsTimeError: Error, Equatable {
    /// "All Time" has no arrows (SF `shiftPeriod` on 'all').
    case allTimeDoesNotShift
    /// More than `StatsTime.maxSegments` spans.
    case tooManySegments
}

public enum StatsTime {
    /// Beyond this many spans `offsetSegments` throws: no real time zone has that many in an interval.
    public static let maxSegments = 300
    public static let hourMs: Int64 = 3_600_000
    public static let dayMs: Int64 = 86_400_000

    // MARK: calendar helpers

    static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    /// Local (year, month0, day) of `d`.
    static func ymd(_ d: Date, _ cal: Calendar) -> (y: Int, m: Int, d: Int) {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return (c.year ?? 1970, (c.month ?? 1) - 1, c.day ?? 1)
    }

    /// SF `new Date(y, m0, d)`: local midnight, with month and day overflowing like JS.
    static func local(_ y: Int, _ m0: Int, _ d: Int, _ cal: Calendar) -> Date {
        let year = y + Int((Double(m0) / 12).rounded(.down))
        let month0 = ((m0 % 12) + 12) % 12
        let first = cal.date(from: DateComponents(year: year, month: month0 + 1, day: 1)) ?? Date(timeIntervalSince1970: 0)
        if d == 1 { return first }
        return cal.date(byAdding: .day, value: d - 1, to: first) ?? first
    }

    static func localMs(_ y: Int, _ m0: Int, _ d: Int, _ cal: Calendar) -> Int64 { ms(local(y, m0, d, cal)) }

    static func midnight(_ d: Date, _ cal: Calendar) -> Date {
        let p = ymd(d, cal)
        return local(p.y, p.m, p.d, cal)
    }

    private static func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : String(n) }

    private static func weekOf(_ y: Int, _ m: Int, _ d: Int, _ cal: Calendar) -> StatsPeriod {
        let monday = ymd(local(y, m, d, cal), cal)
        let key = "week:\(monday.y)-\(pad(monday.m + 1))-\(pad(monday.d))"
        return StatsPeriod(kind: .week, key: key, start: localMs(monday.y, monday.m, monday.d, cal),
                           end: localMs(monday.y, monday.m, monday.d + 7, cal))
    }

    private static func monthOf(_ y: Int, _ m: Int, _ cal: Calendar) -> StatsPeriod {
        let start = local(y, m, 1, cal)
        let p = ymd(start, cal)
        return StatsPeriod(kind: .month, key: "month:\(p.y)-\(pad(p.m + 1))", start: ms(start), end: localMs(p.y, p.m + 1, 1, cal))
    }

    private static func yearOf(_ y: Int, _ cal: Calendar) -> StatsPeriod {
        StatsPeriod(kind: .year, key: "year:\(y)", start: localMs(y, 0, 1, cal), end: localMs(y + 1, 0, 1, cal))
    }

    // MARK: periods

    /// Local week, month or year containing `d`. `.all` gives All Time with no plays (SF accepts only the other three).
    public static func periodAt(_ kind: StatsPeriodKind, _ d: Date, calendar: Calendar = .current) -> StatsPeriod {
        let p = ymd(d, calendar)
        switch kind {
        case .week:
            let weekday = calendar.component(.weekday, from: d) // 1 = Sunday
            let sinceMonday = (weekday - 1 + 6) % 7
            return weekOf(p.y, p.m, p.d - sinceMonday, calendar)
        case .month:
            return monthOf(p.y, p.m, calendar)
        case .year:
            return yearOf(p.y, calendar)
        case .all:
            return allTime(nil, now: d, calendar: calendar)
        }
    }

    /// Local day of `d`.
    public static func dayRange(_ d: Date, calendar: Calendar = .current) -> StatsTimeRange {
        let p = ymd(d, calendar)
        return StatsTimeRange(start: localMs(p.y, p.m, p.d, calendar), end: localMs(p.y, p.m, p.d + 1, calendar))
    }

    /// All Time: from the local midnight of the first play (or of today without plays) to tomorrow's midnight. A first
    /// play in the future (clock moved) counts as today, so start <= end.
    public static func allTime(_ firstPlayMs: Int64?, now: Date, calendar: Calendar = .current) -> StatsPeriod {
        let from = firstPlayMs.map { date(min($0, ms(now))) } ?? now
        return StatsPeriod(kind: .all, key: "all", start: ms(midnight(from, calendar)), end: dayRange(now, calendar: calendar).end)
    }

    /// Previous (-1) or next (+1) period. All Time has no arrows: throws `.allTimeDoesNotShift`.
    public static func shiftPeriod(_ p: StatsPeriod, _ delta: Int, calendar: Calendar = .current) throws -> StatsPeriod {
        let s = ymd(date(p.start), calendar)
        switch p.kind {
        case .week: return weekOf(s.y, s.m, s.d + 7 * delta, calendar)
        case .month: return monthOf(s.y, s.m + delta, calendar)
        case .year: return yearOf(s.y + delta, calendar)
        case .all: throw StatsTimeError.allTimeDoesNotShift
        }
    }

    public static func isCurrent(_ p: StatsPeriod, now: Date) -> Bool {
        let n = ms(now)
        return n >= p.start && n < p.end
    }

    /// Going back is possible only with plays before the period.
    public static func canGoBack(_ p: StatsPeriod, firstPlayMs: Int64?) -> Bool {
        guard let firstPlayMs else { return false }
        return firstPlayMs < p.start
    }

    /// Where a period arrow leads, starting from the **requested** period (picker and arrows already tapped), not the
    /// shown one: two quick taps make two steps. nil when there is no arrow: All Time, back without plays before the
    /// period, forward from the current period.
    public static func arrowTarget(_ requested: StatsPeriod, delta: Int, firstPlayMs: Int64?, now: Date,
                                   calendar: Calendar = .current) -> StatsPeriod? {
        if requested.kind == .all { return nil }
        let blocked = delta < 0 ? !canGoBack(requested, firstPlayMs: firstPlayMs) : requested.end > ms(now)
        if blocked { return nil }
        return try? shiftPeriod(requested, delta, calendar: calendar)
    }

    /// Comparison interval ("▲ 12% on last month"): nil for All Time. For the current period, the same elapsed stretch
    /// of the previous one (stopped at its end); for a past period, the whole previous period.
    public static func comparisonRange(_ p: StatsPeriod, now: Date, calendar: Calendar = .current) -> StatsTimeRange? {
        guard p.kind != .all, let prev = try? shiftPeriod(p, -1, calendar: calendar) else { return nil }
        if !isCurrent(p, now: now) { return prev.range }
        return StatsTimeRange(start: prev.start, end: min(prev.end, prev.start + (ms(now) - p.start)))
    }

    /// Rounded percent change; nil if the previous period is empty (no Infinity or NaN). Never -0.
    public static func deltaPercent(_ current: Double, _ previous: Double) -> Int? {
        guard previous > 0 else { return nil }
        let raw = (current - previous) / previous * 100
        // JS Math.round: halves towards +infinity
        let pct = Int((raw + 0.5).rounded(.down))
        return pct == 0 ? 0 : pct
    }

    // MARK: UTC offsets

    /// UTC offset of the time zone at instant `ms` (positive east).
    public static func localOffsetMs(_ ms: Int64, timeZone: TimeZone = .current) -> Int64 {
        Int64(timeZone.secondsFromGMT(for: date(ms))) * 1000
    }

    /// Contiguous spans of constant offset covering `r` in `timeZone`.
    public static func offsetSegments(_ r: StatsTimeRange, timeZone: TimeZone = .current) throws -> [OffsetSegment] {
        try offsetSegments(r) { localOffsetMs($0, timeZone: timeZone) }
    }

    /// Contiguous spans of constant offset covering `r`: scanned one day at a time; where the offset changes, the
    /// millisecond of the change is found by binary search. Throws `.tooManySegments` beyond `maxSegments`.
    public static func offsetSegments(_ r: StatsTimeRange, offsetAt: (Int64) -> Int64) throws -> [OffsetSegment] {
        var segments: [OffsetSegment] = []
        if r.end <= r.start { return segments }
        let last = r.end - 1
        var segStart = r.start
        var offset = offsetAt(segStart)
        var cur = segStart
        while cur < last {
            let probe = min(cur + dayMs, last)
            if offsetAt(probe) == offset {
                cur = probe
                continue
            }
            // offsetAt(lo) == offset, offsetAt(hi) != offset: hi becomes the first millisecond of the new span
            var lo = cur
            var hi = probe
            while hi - lo > 1 {
                let mid = lo + (hi - lo) / 2
                if offsetAt(mid) == offset { lo = mid } else { hi = mid }
            }
            segments.append(OffsetSegment(start: segStart, end: hi, offsetMs: offset))
            if segments.count >= maxSegments { throw StatsTimeError.tooManySegments }
            segStart = hi
            offset = offsetAt(hi)
            cur = hi
        }
        segments.append(OffsetSegment(start: segStart, end: r.end, offsetMs: offset))
        return segments
    }

    /// Local day number of `ms` with offset `offsetMs` (days since 1/1/1970), floored.
    public static func localDay(_ ms: Int64, offsetMs: Int64) -> Int64 {
        floorDiv(ms + offsetMs, dayMs)
    }

    static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// Runs of consecutive days with at least one counted play (`localDay` numbers). The current one counts today if
    /// present, otherwise starts from yesterday (today is not lost yet); `best` is the longest ever.
    public static func streak(_ days: [Int64], today: Int64) -> (current: Int, best: Int) {
        let set = Set(days)
        var current = 0
        var d = set.contains(today) ? today : today - 1
        while set.contains(d) {
            current += 1
            d -= 1
        }
        let sorted = set.sorted()
        var best = 0
        var run = 0
        for (i, day) in sorted.enumerated() {
            run = i > 0 && day == sorted[i - 1] + 1 ? run + 1 : 1
            best = max(best, run)
        }
        return (current, best)
    }

    /// Local midnight of `localDay` number `day`.
    public static func dayToDate(_ day: Int64, calendar: Calendar = .current) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let u = ymd(date(day * dayMs), utc)
        return local(u.y, u.m, u.d, calendar)
    }

    /// Any day (local midnight) falling on weekday `i`, Monday (0) to Sunday (6), for labels and day names.
    public static func weekdayDate(_ i: Int, calendar: Calendar = .current) -> Date {
        // 16/11/2026 is a Monday
        local(2026, 10, 16 + i, calendar)
    }

    /// Day of the first play for "since 15 November": if it falls inside the period (not at its start), always for
    /// All Time; otherwise nil.
    public static func sinceDate(_ p: StatsPeriod, firstPlayMs: Int64?, calendar: Calendar = .current) -> Date? {
        guard let firstPlayMs else { return nil }
        if p.kind != .all && !(firstPlayMs > p.start && firstPlayMs < p.end) { return nil }
        return midnight(date(firstPlayMs), calendar)
    }

    /// Period title: "Questa settimana", "9 nov – 15 nov", "ottobre 2025", "2026", "Sempre".
    public static func periodLabel(_ p: StatsPeriod, now: Date, translator: SFTranslator, calendar: Calendar = .current) -> String {
        let start = date(p.start)
        let s = ymd(start, calendar)
        let year = ymd(now, calendar).y
        let fmt = translator.formats(timeZone: calendar.timeZone)
        switch p.kind {
        case .week:
            if isCurrent(p, now: now) { return translator.t("stats.period.thisWeek") }
            let sunday = local(s.y, s.m, s.d + 6, calendar)
            let withYear = s.y != year || ymd(sunday, calendar).y != year
            let from = fmt.shortDate(start, withYear: withYear)
            let to = fmt.shortDate(sunday, withYear: withYear)
            return translator.t("stats.period.range", ["from": .string(from), "to": .string(to)])
        case .month:
            return fmt.month(start, withYear: s.y != year)
        case .year:
            return String(s.y)
        case .all:
            return translator.t("stats.period.all")
        }
    }
}
