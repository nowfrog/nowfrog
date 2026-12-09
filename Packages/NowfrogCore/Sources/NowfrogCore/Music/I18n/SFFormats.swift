import Foundation

/// Number, date and time formats of a locale (SF `core/i18n/format.ts` `createFormats`), in the given time zone.
/// Formatters are created once per (locale, time zone) and reused.
public struct SFFormats: Sendable {
    public let locale: String
    public let timeZone: TimeZone
    private let store: SFFormatStore

    public init(locale: String, timeZone: TimeZone = .current) {
        self.locale = locale
        self.timeZone = timeZone
        store = SFFormatStore.shared(locale: locale, timeZone: timeZone)
    }

    /// Grouped decimal number; at most `maxFractionDigits` decimals (default 3, like `Intl.NumberFormat`).
    public func number(_ n: Double, maxFractionDigits: Int? = nil) -> String {
        store.number(n, maxFractionDigits: maxFractionDigits ?? 3, grouping: true)
    }

    /// Year without thousands separator: "2026" (not "2,026"), truncated.
    public func year(_ n: Int) -> String {
        store.number(Double(n), maxFractionDigits: 0, grouping: false)
    }

    /// "lunedì 16 novembre" / "Monday, November 16".
    public func longDate(_ d: Date) -> String { store.date(d, template: "EEEEdMMMM") }

    /// "16 nov" / "Nov 16", with the year when asked ("3 ago 2025" / "Aug 3, 2025").
    public func shortDate(_ d: Date, withYear: Bool) -> String {
        store.date(d, template: withYear ? "dMMMy" : "dMMM")
    }

    /// Short time like iOS: "14:32", "00:05" / "2:32 PM", "12:05 AM".
    public func time(_ d: Date) -> String { store.date(d, template: SFFormatStore.shortTime) }

    /// "15 novembre" / "November 15", with the year when asked.
    public func dayMonth(_ d: Date, withYear: Bool) -> String {
        store.date(d, template: withYear ? "dMMMMy" : "dMMMM")
    }

    /// "novembre" / "November", with the year when asked ("novembre 2025").
    public func month(_ d: Date, withYear: Bool) -> String {
        store.date(d, template: withYear ? "MMMMy" : "LLLL")
    }

    /// Weekday initial: "L" / "M" for Monday.
    public func weekdayNarrow(_ d: Date) -> String { store.date(d, template: "EEEEE") }

    /// Weekday name: "lunedì" / "Monday".
    public func weekday(_ d: Date) -> String { store.date(d, template: "EEEE") }

    /// Whole hour: "18" / "6 PM".
    public func hour(_ d: Date) -> String { store.date(d, template: "j") }
}

extension SFTranslator {
    /// Formats of this translator's locale (SF `fmt()`).
    public func formats(timeZone: TimeZone = .current) -> SFFormats { SFFormats(locale: locale, timeZone: timeZone) }
}

/// Cached formatters of one (locale, time zone). Formatting runs under a lock: the formatters are shared.
final class SFFormatStore: @unchecked Sendable {
    static let shortTime = "<time:short>"

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: SFFormatStore] = [:]

    static func shared(locale: String, timeZone: TimeZone) -> SFFormatStore {
        let key = locale + "|" + timeZone.identifier
        registryLock.lock()
        defer { registryLock.unlock() }
        if let s = registry[key] { return s }
        let s = SFFormatStore(locale: Locale(identifier: locale), timeZone: timeZone)
        registry[key] = s
        return s
    }

    private let locale: Locale
    private let timeZone: TimeZone
    private let lock = NSLock()
    private var dates: [String: DateFormatter] = [:]
    private var numbers: [String: NumberFormatter] = [:]

    private init(locale: Locale, timeZone: TimeZone) {
        self.locale = locale
        self.timeZone = timeZone
    }

    func date(_ d: Date, template: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let f: DateFormatter
        if let cached = dates[template] {
            f = cached
        } else {
            f = DateFormatter()
            f.locale = locale
            f.timeZone = timeZone
            f.calendar = Self.calendar(locale, timeZone)
            if template == Self.shortTime {
                f.dateStyle = .none
                f.timeStyle = .short
            } else {
                f.setLocalizedDateFormatFromTemplate(template)
            }
            dates[template] = f
        }
        return f.string(from: d)
    }

    func number(_ n: Double, maxFractionDigits: Int, grouping: Bool) -> String {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(maxFractionDigits)|\(grouping)"
        let f: NumberFormatter
        if let cached = numbers[key] {
            f = cached
        } else {
            f = NumberFormatter()
            f.locale = locale
            f.numberStyle = .decimal
            f.usesGroupingSeparator = grouping
            f.minimumFractionDigits = 0
            f.maximumFractionDigits = max(0, maxFractionDigits)
            // Intl rounds half away from zero
            f.roundingMode = grouping ? .halfUp : .down
            numbers[key] = f
        }
        let value = grouping ? n : n.rounded(.towardZero)
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static func calendar(_ locale: Locale, _ timeZone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = locale
        c.timeZone = timeZone
        return c
    }
}
