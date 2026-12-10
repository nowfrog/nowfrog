import Foundation

/// Spoken-answer formatting, fixed to English (the interface language) so Siri reads the same thing on every phone.
public enum AssistantFormat {
    /// 1,234,567 · 12.5 · -1,200 (at most two decimals, trailing zeros dropped).
    public static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        let negative = rounded < 0
        let magnitude = abs(rounded)
        let whole = magnitude.rounded(.down)
        var out = group(String(Int64(whole)))
        let cents = Int(((magnitude - whole) * 100).rounded())
        if cents > 0 {
            var frac = cents < 10 ? "0\(cents)" : "\(cents)"
            while frac.hasSuffix("0") { frac.removeLast() }
            out += "." + frac
        }
        return negative ? "-" + out : out
    }

    /// €1,234.50 · -$12.00 · 7.26 CHF
    public static func money(_ amount: Decimal, currency: String) -> String {
        var value = amount
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        let negative = rounded < 0
        let magnitude = negative ? -rounded : rounded
        let cents = NSDecimalNumber(decimal: magnitude * 100).int64Value
        let text = group(String(cents / 100)) + "." + (cents % 100 < 10 ? "0" : "") + String(cents % 100)
        let sign = negative ? "-" : ""
        switch currency.uppercased() {
        case "EUR": return sign + "€" + text
        case "USD": return sign + "$" + text
        case "GBP": return sign + "£" + text
        default: return sign + text + " " + currency.uppercased()
        }
    }

    /// "9:05", "18:30" in the calendar's zone.
    public static func time(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minute = c.minute ?? 0
        return "\(c.hour ?? 0):" + (minute < 10 ? "0" : "") + "\(minute)"
    }

    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                                 "October", "November", "December"]

    /// "today", "tomorrow", "yesterday" or "Friday 18 December".
    public static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        let start = calendar.startOfDay(for: now)
        let target = calendar.startOfDay(for: date)
        let diff = calendar.dateComponents([.day], from: start, to: target).day ?? 0
        switch diff {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        default:
            let c = calendar.dateComponents([.weekday, .day, .month], from: date)
            return "\(weekdays[((c.weekday ?? 1) - 1) % 7]) \(c.day ?? 1) \(months[((c.month ?? 1) - 1) % 12])"
        }
    }

    /// `day`, with "on" before a named day: "tomorrow", "on Friday 18 December".
    public static func onDay(_ date: Date, now: Date, calendar: Calendar) -> String {
        let d = day(date, now: now, calendar: calendar)
        return d.first?.isUppercase == true ? "on " + d : d
    }

    /// "a", "a and b", "a, b and c".
    public static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        default: return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }

    /// "1 book", "2 books".
    public static func count(_ n: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(n) " + (n == 1 ? singular : plural ?? singular + "s")
    }

    private static func group(_ digits: String) -> String {
        var out = ""
        for (i, ch) in digits.reversed().enumerated() {
            if i > 0, i % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return String(out.reversed())
    }
}
