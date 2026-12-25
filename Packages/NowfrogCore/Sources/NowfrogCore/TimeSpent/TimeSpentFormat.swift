import Foundation

/// The Life Clock's time-spent wording (English, locale-independent digits).
public enum TimeSpentFormat {
    static let minutesPerDay = 1440.0
    static let minutesPerYear = 365.2425 * minutesPerDay
    static let minutesPerMonth = minutesPerYear / 12

    /// Compact span: "42 min", "2 h 5 min", "5d 3h", "2m 9d", "1y 2m".
    public static func span(_ minutes: Double) -> String {
        let m = max(0, minutes)
        if m < 60 { return "\(Int(m.rounded())) min" }
        if m < minutesPerDay {
            let total = Int(m.rounded())
            let h = total / 60, rest = total % 60
            return rest == 0 ? "\(h) h" : "\(h) h \(rest) min"
        }
        if m < minutesPerMonth {
            let d = whole(m / minutesPerDay)
            let h = whole((m - Double(d) * minutesPerDay) / 60)
            return h == 0 ? "\(d)d" : "\(d)d \(h)h"
        }
        if m < minutesPerYear {
            let mo = whole(m / minutesPerMonth)
            let d = whole((m - Double(mo) * minutesPerMonth) / minutesPerDay)
            return d == 0 ? "\(mo)m" : "\(mo)m \(d)d"
        }
        let y = whole(m / minutesPerYear)
        let mo = whole((m - Double(y) * minutesPerYear) / minutesPerMonth)
        return mo == 0 ? "\(y)y" : "\(y)y \(mo)m"
    }

    /// "40 min", "1.5 h", "14 h", "1,234 h".
    public static func hours(_ minutes: Double) -> String {
        let m = max(0, minutes)
        if m == 0 { return "0 h" }
        if m < 60 { return "\(max(1, Int(m.rounded()))) min" }
        let h = m / 60
        if h < 10 { return trimmed(h) + " h" }
        return grouped(Int(h.rounded())) + " h"
    }

    /// "1 day", "41.3 days", "120 days".
    public static func days(_ minutes: Double) -> String {
        let d = max(0, minutes) / minutesPerDay
        let text = d < 100 ? trimmed(d) : grouped(Int(d.rounded()))
        return text + (text == "1" ? " day" : " days")
    }

    /// A category's amount: hours under a day, "3 days · 72 h" above; "~" in front of an estimate.
    public static func amount(_ minutes: Double, _ category: TimeSpentCategory? = nil) -> String {
        let text = minutes >= minutesPerDay ? "\(days(minutes)) · \(hours(minutes))" : hours(minutes)
        return (category?.isEstimate == true ? "~" : "") + text
    }

    /// A row of the Time Spent box: "194 days", "~8 days", "2.5 days" (one decimal under 10), hours under a day;
    /// "~" in front of an estimate.
    public static func rowAmount(_ minutes: Double, _ category: TimeSpentCategory) -> String {
        let text: String
        if minutes >= minutesPerDay {
            let d = minutes / minutesPerDay
            let n = d < 10 ? trimmed(d) : grouped(Int(d.rounded()))
            text = n + (n == "1" ? " day" : " days")
        } else {
            text = hours(minutes)
        }
        return (category.isEstimate ? "~" : "") + text
    }

    /// One decimal, without a trailing ".0" ("7.5", "8").
    public static func trimmedNumber(_ v: Double) -> String { trimmed(v) }

    /// "3.1%", "0.04%".
    public static func percent(_ share: Double) -> String {
        let p = max(0, share) * 100
        if p == 0 { return "0%" }
        return String(format: p >= 1 ? "%.1f%%" : "%.2f%%", p)
    }

    /// "+30%", "−12%", "±0%"; "new" when there is time this week and none before; nil for nothing at all.
    public static func change(_ week: TimeSpentWeek) -> String? {
        guard let c = week.change else { return week.minutes > 0 ? "new" : nil }
        let pct = Int((c * 100).rounded())
        if pct > 0 { return "+\(pct)%" }
        if pct < 0 { return "−\(-pct)%" }
        return "±0%"
    }

    private static func whole(_ v: Double) -> Int { Int((v + 1e-9).rounded(.down)) }

    /// One decimal, without a trailing ".0".
    private static func trimmed(_ v: Double) -> String {
        let s = String(format: "%.1f", v)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }

    static func grouped(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (n < 0 ? "-" : "") + out
    }
}
