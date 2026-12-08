import Foundation

/// Period keys of the generated playlists (SF periods.ts), always in local time (the calendar's time zone).
public enum DiscoveryPeriods {
    /// One day in milliseconds (listening windows of the discovery).
    public static let dayMs: Int64 = 24 * 60 * 60 * 1000

    private static func localDate(_ d: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Local day `YYYY-MM-DD`: the Daily Mixes change at midnight.
    public static func daily(_ d: Date, calendar: Calendar) -> String { localDate(d, calendar) }

    /// Local Monday of `d`'s week as `YYYY-MM-DD`: the Weekly Discoveries change on Monday at 00:00. Computed on the
    /// calendar (year/month/day), so daylight saving time does not move it.
    public static func weekly(_ d: Date, calendar: Calendar) -> String {
        let weekday = calendar.component(.weekday, from: d) // 1 = Sunday
        let sinceMonday = (weekday - 1 + 6) % 7
        var c = calendar.dateComponents([.year, .month, .day], from: d)
        c.hour = 12 // noon: never inside a DST gap
        let noon = calendar.date(from: c) ?? d
        let monday = calendar.date(byAdding: .day, value: -sinceMonday, to: noon) ?? noon
        return localDate(monday, calendar)
    }

    /// Date from a millisecond timestamp (SF `new Date(ms)`).
    public static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
}
