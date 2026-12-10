import Foundation

// Expected income (salary, 13th/14th month, rent received, any recurring inflow), kept in `Finance/income.json`
// (complete file protection, like every Finance file):
//   incomes   what is expected: amount, account, cadence, tolerance window, payer text to match
//   records   what happened to one occurrence ("2026-12" of the salary): received (with its transaction), skipped,
//             or "not yet" (ask again on a later day)
// An occurrence is identified by its period ("2026-12" monthly, "2026" yearly), so editing the day keeps its state.

/// A calendar day (Gregorian, in the phone's time zone), free of clock times and daylight-saving changes.
public struct IncomeDay: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(_ year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// "2026-12-27"; nil when it isn't a real day.
    public init?(key: String) {
        let parts = key.split(separator: "-").map { Int($0) }
        guard parts.count == 3, let y = parts[0], let m = parts[1], let d = parts[2],
              (1...12).contains(m), d >= 1, d <= Self.daysIn(y, m) else { return nil }
        self.init(y, m, d)
    }

    public var key: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public var description: String { key }

    public static func < (a: IncomeDay, b: IncomeDay) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    /// The day `date` falls on in the calendar's time zone.
    public static func of(_ date: Date, _ calendar: Calendar) -> IncomeDay {
        let c = gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        return IncomeDay(c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// The wall-clock time on this day (09:00 stays 09:00 across clock changes).
    public func date(hour: Int = 12, minute: Int = 0, _ calendar: Calendar) -> Date {
        let g = Self.gregorian(calendar)
        return g.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
            ?? Date(timeIntervalSince1970: 0)
    }

    public func adding(days: Int, _ calendar: Calendar) -> IncomeDay {
        let g = Self.gregorian(calendar)
        guard let moved = g.date(byAdding: .day, value: days, to: date(hour: 12, calendar)) else { return self }
        return Self.of(moved, calendar)
    }

    /// Whole days from this day to `other` (negative when `other` is earlier).
    public func days(to other: IncomeDay, _ calendar: Calendar) -> Int {
        let g = Self.gregorian(calendar)
        return g.dateComponents([.day], from: date(hour: 12, calendar), to: other.date(hour: 12, calendar)).day ?? 0
    }

    /// 1 = Sunday … 7 = Saturday.
    func weekday(_ calendar: Calendar) -> Int { Self.gregorian(calendar).component(.weekday, from: date(hour: 12, calendar)) }
    func isWeekend(_ calendar: Calendar) -> Bool { [1, 7].contains(weekday(calendar)) }

    static func daysIn(_ year: Int, _ month: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Day arithmetic is always Gregorian, in the given calendar's time zone (the phone may use another calendar).
    static func gregorian(_ calendar: Calendar) -> Calendar {
        if calendar.identifier == .gregorian { return calendar }
        var g = Calendar(identifier: .gregorian)
        g.timeZone = calendar.timeZone
        return g
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let d = IncomeDay(key: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a day: \(text)"))
        }
        self = d
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(key)
    }
}

public enum IncomeFrequency: String, Codable, CaseIterable, Sendable {
    case monthly, yearly

    public init(from decoder: Decoder) throws {
        self = IncomeFrequency(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .monthly
    }
}

public enum IncomeDayRule: String, Codable, CaseIterable, Sendable {
    /// On day N (clamped to the month's last day).
    case dayOfMonth
    /// On the month's last Monday–Friday.
    case lastBusinessDay

    public init(from decoder: Decoder) throws {
        self = IncomeDayRule(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .dayOfMonth
    }
}

/// What happens when day N is a Saturday or Sunday (public holidays are not known: weekends only).
public enum IncomeWeekendShift: String, Codable, CaseIterable, Sendable {
    case none, before, after

    public init(from decoder: Decoder) throws {
        self = IncomeWeekendShift(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .none
    }

    public var label: String {
        switch self {
        case .none: return "Same day"
        case .before: return "Friday before"
        case .after: return "Monday after"
        }
    }
}

/// One expected day and the period it belongs to.
public struct IncomeSlot: Equatable, Hashable, Sendable {
    public let period: String
    public let day: IncomeDay
}

/// When the money is expected: monthly or once a year (13th/14th month) on a month, on day N or the last business day.
public struct IncomeSchedule: Codable, Equatable, Hashable, Sendable {
    public var frequency: IncomeFrequency
    /// 1…12, yearly only.
    public var month: Int
    public var rule: IncomeDayRule
    /// 1…31, for `.dayOfMonth`.
    public var day: Int
    public var shift: IncomeWeekendShift

    public init(frequency: IncomeFrequency, month: Int = 12, rule: IncomeDayRule = .dayOfMonth, day: Int = 27,
                shift: IncomeWeekendShift = .none) {
        self.frequency = frequency
        self.month = month
        self.rule = rule
        self.day = day
        self.shift = shift
    }

    public static func monthly(day: Int, shift: IncomeWeekendShift = .none) -> IncomeSchedule {
        IncomeSchedule(frequency: .monthly, rule: .dayOfMonth, day: day, shift: shift)
    }

    public static func monthlyLastBusinessDay() -> IncomeSchedule {
        IncomeSchedule(frequency: .monthly, rule: .lastBusinessDay, day: 31)
    }

    public static func yearly(month: Int, day: Int, shift: IncomeWeekendShift = .none) -> IncomeSchedule {
        IncomeSchedule(frequency: .yearly, month: month, rule: .dayOfMonth, day: day, shift: shift)
    }

    public static func yearlyLastBusinessDay(month: Int) -> IncomeSchedule {
        IncomeSchedule(frequency: .yearly, month: month, rule: .lastBusinessDay, day: 31)
    }

    private enum CodingKeys: String, CodingKey { case frequency, month, rule, day, shift }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frequency = try c.decodeIfPresent(IncomeFrequency.self, forKey: .frequency) ?? .monthly
        month = try c.decodeIfPresent(Int.self, forKey: .month) ?? 12
        rule = try c.decodeIfPresent(IncomeDayRule.self, forKey: .rule) ?? .dayOfMonth
        day = try c.decodeIfPresent(Int.self, forKey: .day) ?? 27
        shift = try c.decodeIfPresent(IncomeWeekendShift.self, forKey: .shift) ?? .none
    }

    /// The period a day's month belongs to, ignoring weekend shifts: "2026-12" or "2026".
    public func period(of d: IncomeDay) -> String {
        frequency == .monthly ? String(format: "%04d-%02d", d.year, d.month) : String(format: "%04d", d.year)
    }

    /// The day the money is expected for a period (after the weekend shift, which may move it into the next or
    /// previous month); nil for a key of the other frequency.
    public func expectedDay(period: String, _ calendar: Calendar) -> IncomeDay? {
        let parts = period.split(separator: "-").compactMap { Int($0) }
        let year: Int, m: Int
        switch frequency {
        case .monthly:
            guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
            year = parts[0]
            m = parts[1]
        case .yearly:
            guard parts.count == 1, (1...12).contains(month) else { return nil }
            year = parts[0]
            m = month
        }
        let last = IncomeDay.daysIn(year, m)
        if rule == .lastBusinessDay {
            var d = IncomeDay(year, m, last)
            while d.isWeekend(calendar) { d = d.adding(days: -1, calendar) }
            return d
        }
        var d = IncomeDay(year, m, min(max(day, 1), last))
        guard d.isWeekend(calendar), shift != .none else { return d }
        let step = shift == .before ? -1 : 1
        while d.isWeekend(calendar) { d = d.adding(days: step, calendar) }
        return d
    }

    /// Every expected day from `from` through `through`, oldest first.
    public func occurrences(from: IncomeDay, through: IncomeDay, _ calendar: Calendar) -> [IncomeSlot] {
        guard from <= through else { return [] }
        var periods: [String] = []
        switch frequency {
        case .monthly:
            // One month either side: a weekend shift can move a period's day across the month boundary.
            var y = from.year, m = from.month - 1
            if m == 0 { y -= 1; m = 12 }
            let endIndex = through.year * 12 + through.month + 1
            while y * 12 + m <= endIndex {
                periods.append(String(format: "%04d-%02d", y, m))
                m += 1
                if m == 13 { y += 1; m = 1 }
            }
        case .yearly:
            for y in (from.year - 1)...(through.year + 1) { periods.append(String(format: "%04d", y)) }
        }
        return periods.compactMap { p in
            guard let d = expectedDay(period: p, calendar), d >= from, d <= through else { return nil }
            return IncomeSlot(period: p, day: d)
        }
    }
}

/// Money that is expected to arrive on an account again and again.
public struct ExpectedIncome: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// Positive, in `currency`.
    public var amount: Decimal
    public var currency: String
    public var accountId: UUID
    public var schedule: IncomeSchedule
    /// Days after the expected day it is still asked about (and days either side a bank line may match).
    public var windowDays: Int
    /// How far a bank line's amount may be from `amount`, in percent.
    public var tolerancePercent: Decimal
    /// Text the bank line's payee or memo contains ("ACME"); empty matches any payer.
    public var payer: String
    /// The category of the transaction recorded on "Yes".
    public var category: String
    /// Occurrences whose window ended before this day are never asked about (set when it is created).
    public var startDay: IncomeDay?
    public var active: Bool

    public init(id: UUID = UUID(), name: String, amount: Decimal, currency: String = "EUR", accountId: UUID,
                schedule: IncomeSchedule, windowDays: Int = 3, tolerancePercent: Decimal = 5, payer: String = "",
                category: String = "Salary", startDay: IncomeDay? = nil, active: Bool = true) {
        self.id = id
        self.name = name
        self.amount = amount
        self.currency = currency
        self.accountId = accountId
        self.schedule = schedule
        self.windowDays = windowDays
        self.tolerancePercent = tolerancePercent
        self.payer = payer
        self.category = category
        self.startDay = startDay
        self.active = active
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, amount, currency, accountId, schedule, windowDays, tolerancePercent, payer, category, startDay, active
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        amount = try c.decodeIfPresent(Decimal.self, forKey: .amount) ?? 0
        currency = try c.decodeIfPresent(String.self, forKey: .currency)?.uppercased() ?? "EUR"
        accountId = try c.decode(UUID.self, forKey: .accountId)
        schedule = try c.decodeIfPresent(IncomeSchedule.self, forKey: .schedule) ?? .monthly(day: 27)
        windowDays = try c.decodeIfPresent(Int.self, forKey: .windowDays) ?? 3
        tolerancePercent = try c.decodeIfPresent(Decimal.self, forKey: .tolerancePercent) ?? 5
        payer = try c.decodeIfPresent(String.self, forKey: .payer) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? "Salary"
        startDay = try? c.decodeIfPresent(IncomeDay.self, forKey: .startDay)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? true
    }

    public func windowEnd(of expected: IncomeDay, _ calendar: Calendar) -> IncomeDay { expected.adding(days: windowDays, calendar) }

    /// "Monthly on the 27th (Monday after a weekend)", "Every December, last business day".
    public var scheduleText: String {
        let s = schedule
        let when = s.rule == .lastBusinessDay ? "last business day" : "day \(s.day)" + (s.shift == .none ? "" : ", \(s.shift.label.lowercased()) a weekend")
        switch s.frequency {
        case .monthly: return "Monthly, \(when)"
        case .yearly:
            let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                         "November", "December"]
            return "Every \(names[min(max(s.month, 1), 12) - 1]), \(when)"
        }
    }
}

public enum IncomeRecordStatus: String, Codable, Sendable {
    case received, skipped, snoozed

    public init(from decoder: Decoder) throws {
        self = IncomeRecordStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .snoozed
    }
}

/// What happened to one occurrence.
public struct IncomeRecord: Codable, Equatable, Hashable, Sendable {
    public var incomeId: UUID
    public var period: String
    public var status: IncomeRecordStatus
    /// The transaction that is this occurrence's money (received only).
    public var transactionId: UUID?
    /// The transaction was written by the "Yes" answer: a bank import of the real line replaces it.
    public var recordedByPrompt: Bool
    /// "Not yet": asked again from this day.
    public var askAgainOn: IncomeDay?

    public init(incomeId: UUID, period: String, status: IncomeRecordStatus, transactionId: UUID? = nil,
                recordedByPrompt: Bool = false, askAgainOn: IncomeDay? = nil) {
        self.incomeId = incomeId
        self.period = period
        self.status = status
        self.transactionId = transactionId
        self.recordedByPrompt = recordedByPrompt
        self.askAgainOn = askAgainOn
    }

    private enum CodingKeys: String, CodingKey { case incomeId, period, status, transactionId, recordedByPrompt, askAgainOn }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        incomeId = try c.decode(UUID.self, forKey: .incomeId)
        period = try c.decode(String.self, forKey: .period)
        status = try c.decodeIfPresent(IncomeRecordStatus.self, forKey: .status) ?? .snoozed
        transactionId = try c.decodeIfPresent(UUID.self, forKey: .transactionId)
        recordedByPrompt = try c.decodeIfPresent(Bool.self, forKey: .recordedByPrompt) ?? false
        askAgainOn = try? c.decodeIfPresent(IncomeDay.self, forKey: .askAgainOn)
    }
}

/// `Finance/income.json`
public struct FinanceIncomeFile: Codable, Equatable, Sendable {
    public var incomes: [ExpectedIncome]
    public var records: [IncomeRecord]

    public init(incomes: [ExpectedIncome] = [], records: [IncomeRecord] = []) {
        self.incomes = incomes
        self.records = records
    }

    private enum CodingKeys: String, CodingKey { case incomes, records }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        incomes = try c.decodeIfPresent([ExpectedIncome].self, forKey: .incomes) ?? []
        records = try c.decodeIfPresent([IncomeRecord].self, forKey: .records) ?? []
    }

    public func record(_ incomeId: UUID, _ period: String) -> IncomeRecord? {
        records.first { $0.incomeId == incomeId && $0.period == period }
    }

    public func income(_ id: UUID) -> ExpectedIncome? { incomes.first { $0.id == id } }

    mutating func set(_ record: IncomeRecord) {
        records.removeAll { $0.incomeId == record.incomeId && $0.period == record.period }
        records.append(record)
    }

    mutating func clear(_ incomeId: UUID, _ period: String) {
        records.removeAll { $0.incomeId == incomeId && $0.period == period }
    }
}

public enum IncomeState: String, Sendable {
    /// Before the expected day.
    case upcoming
    /// From the expected day to the end of the window, not answered yet.
    case due
    /// The window ended without the money.
    case overdue
    case received
    /// "Didn't come this time".
    case skipped
}

/// One occurrence of an expected income as the screens show it.
public struct IncomeOccurrence: Equatable, Sendable, Identifiable {
    public let income: ExpectedIncome
    public let period: String
    public let expected: IncomeDay
    public let windowEnd: IncomeDay
    public let state: IncomeState
    /// Due and not put off with "Not yet" today.
    public let askToday: Bool
    public let record: IncomeRecord?
    public var id: String { "\(income.id.uuidString):\(period)" }

    /// Whether the money still counts as coming (not received, not skipped).
    public var isOpen: Bool { state == .upcoming || state == .due || state == .overdue }
}

public struct IncomeNotification: Equatable, Sendable, Identifiable {
    public let id: String
    public let at: Date
    public let title: String
    public let body: String
    public let incomeId: UUID
    public let period: String
}

/// Money still expected in a month, in euros.
public struct IncomeProjection: Equatable, Sendable {
    public var eur: Decimal
    public var names: [String]
    public var missingRates: [String]
}

/// Occurrence states, prompts and notifications.
public enum IncomePlanner {
    /// Overdue occurrences stop being shown this many days after their window ended.
    public static let lookbackDays = 45
    public static let notificationPrefix = "income."
    /// The app shares iOS's 64 pending notifications with the other sections.
    public static let maxNotifications = 12
    public static let notificationHour = 9

    /// Recent and current occurrences of every active income, plus the next `upcomingPerIncome` ones; ordered by
    /// expected day, then by the order of the incomes.
    public static func occurrences(_ file: FinanceIncomeFile, today: IncomeDay, calendar: Calendar,
                                   upcomingPerIncome: Int = 1) -> [IncomeOccurrence] {
        var out: [(Int, IncomeOccurrence)] = []
        for (index, income) in file.incomes.enumerated() where income.active {
            let window = max(income.windowDays, 0)
            let from = today.adding(days: -(lookbackDays + window), calendar)
            let through = today.adding(days: income.schedule.frequency == .yearly ? 800 : 100, calendar)
            var upcoming = 0
            for slot in income.schedule.occurrences(from: from, through: through, calendar) {
                let end = slot.day.adding(days: window, calendar)
                if let start = income.startDay, end < start { continue }
                if end.days(to: today, calendar) > lookbackDays { continue }
                if slot.day > today {
                    guard upcoming < upcomingPerIncome else { break }
                    upcoming += 1
                }
                let record = file.record(income.id, slot.period)
                let state: IncomeState
                switch record?.status {
                case .received: state = .received
                case .skipped: state = .skipped
                default: state = today < slot.day ? .upcoming : today <= end ? .due : .overdue
                }
                let snoozed = record?.status == .snoozed && (record?.askAgainOn.map { $0 > today } ?? false)
                out.append((index, IncomeOccurrence(income: income, period: slot.period, expected: slot.day, windowEnd: end,
                                                    state: state, askToday: state == .due && !snoozed, record: record)))
            }
        }
        return out.sorted { a, b in
            a.1.expected != b.1.expected ? a.1.expected < b.1.expected : a.0 < b.0
        }.map(\.1)
    }

    /// One reminder at 09:00 on each day from the expected day (or the "Not yet" day) to the end of the window, for
    /// occurrences not answered yet. Amounts only when the owner chose so.
    public static func notifications(_ file: FinanceIncomeFile, accounts: [FinanceAccount], now: Date, calendar: Calendar,
                                     showAmounts: Bool) -> [IncomeNotification] {
        let today = IncomeDay.of(now, calendar)
        let names = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var out: [IncomeNotification] = []
        for o in occurrences(file, today: today, calendar: calendar, upcomingPerIncome: 2)
        where o.state == .due || o.state == .upcoming {
            var first = o.expected
            if o.record?.status == .snoozed, let again = o.record?.askAgainOn, again > first { first = again }
            var d = first
            while d <= o.windowEnd {
                let at = d.date(hour: notificationHour, calendar)
                if at > now {
                    out.append(IncomeNotification(id: "\(notificationPrefix)\(o.income.id.uuidString).\(o.period).\(d.key)", at: at,
                                                  title: title(o.income.name),
                                                  body: body(o, on: d, account: names[o.income.accountId], showAmounts: showAmounts,
                                                             calendar: calendar),
                                                  incomeId: o.income.id, period: o.period))
                }
                d = d.adding(days: 1, calendar)
            }
        }
        return Array(out.sorted { ($0.at, $0.id) < ($1.at, $1.id) }.prefix(maxNotifications))
    }

    /// "Did your salary arrive?" (a capitalised common word is lowered; "ACME bonus" stays as it is).
    public static func title(_ name: String) -> String {
        var n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { n = "income" }
        let chars = Array(n)
        if chars[0].isUppercase, chars.count == 1 || !chars[1].isUppercase {
            n = chars[0].lowercased() + String(chars.dropFirst())
        }
        return "Did your \(n) arrive?"
    }

    static func body(_ o: IncomeOccurrence, on day: IncomeDay, account: String?, showAmounts: Bool, calendar: Calendar) -> String {
        let when: String
        if day == o.expected {
            when = "today"
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB")
            f.calendar = IncomeDay.gregorian(calendar)
            f.timeZone = calendar.timeZone
            f.dateFormat = "EEE d MMM"
            when = "since \(f.string(from: o.expected.date(hour: 12, calendar)))"
        }
        let start = showAmounts ? "\(SubscriptionMath.format(o.income.amount)) \(o.income.currency) expected" : "Expected"
        let place = account.map { " in \($0)" } ?? ""
        return "\(start) \(when)\(place)."
    }

    /// Income still coming in a month (upcoming, due or overdue occurrences expected in it), in euros.
    public static func stillExpected(_ file: FinanceIncomeFile, in month: DateInterval, today: IncomeDay, calendar: Calendar,
                                     rates: FinanceRates?) -> IncomeProjection {
        var result = IncomeProjection(eur: 0, names: [], missingRates: [])
        var missing = Set<String>()
        for o in occurrences(file, today: today, calendar: calendar, upcomingPerIncome: 3) where o.isOpen {
            let noon = o.expected.date(hour: 12, calendar)
            guard noon >= month.start, noon < month.end else { continue }
            let value: Decimal?
            if o.income.currency.uppercased() == "EUR" {
                value = o.income.amount
            } else {
                value = rates?.toEUR(o.income.amount, o.income.currency)
            }
            guard let value else {
                missing.insert(o.income.currency.uppercased())
                continue
            }
            result.eur += value
            if !result.names.contains(o.income.name) { result.names.append(o.income.name) }
        }
        result.eur = FinanceMath.round(result.eur)
        result.missingRates = missing.sorted()
        return result
    }
}

/// Is a transaction this occurrence's money?
public enum IncomeMatcher {
    /// Money in on the income's account (not a transfer or correction), within the tolerance of `amount` (in the
    /// account's currency), within `windowDays` of the expected day either side, and naming the payer when one is set.
    public static func matches(_ t: FinanceTransaction, _ income: ExpectedIncome, expected: IncomeDay, amount: Decimal,
                               calendar: Calendar) -> Bool {
        guard t.accountId == income.accountId, t.amount > 0, !t.source.isMovement, amount > 0 else { return false }
        let gap = abs(expected.days(to: IncomeDay.of(t.date, calendar), calendar))
        guard gap <= max(income.windowDays, 0) else { return false }
        let tolerance = abs(amount) * max(income.tolerancePercent, 0) / 100
        guard abs(t.amount - amount) <= tolerance else { return false }
        let key = normalize(income.payer)
        guard !key.isEmpty else { return true }
        return normalize(t.payee + " " + t.notes).contains(key)
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Transactions written by a "Yes" answer carry this external id prefix.
    static let promptPrefix = "income:"

    static func isPromptTransaction(_ t: FinanceTransaction) -> Bool { t.externalId?.hasPrefix(promptPrefix) ?? false }
}

public struct IncomeReconcileResult: Equatable, Sendable {
    public var file: FinanceIncomeFile
    /// "Yes" payments replaced by the bank's own line: to delete.
    public var removeTransactions: [UUID]
    /// The bank lines that replaced them (already counted once: not logged again).
    public var replacements: [UUID]
}

/// Links transactions to occurrences. A transaction settles at most one occurrence and an occurrence has at most
/// one transaction, so nothing is ever counted twice.
public enum IncomeReconciler {
    public static func run(_ file: FinanceIncomeFile, transactions: [FinanceTransaction], accounts: [FinanceAccount],
                           rates: FinanceRates?, today: IncomeDay, calendar: Calendar) -> IncomeReconcileResult {
        var out = file
        let ids = Set(transactions.map(\.id))
        let incomes = Set(file.incomes.map(\.id))
        out.records.removeAll { r in
            !incomes.contains(r.incomeId) || (r.status == .received && !(r.transactionId.map(ids.contains) ?? false))
        }
        var linked = Set(out.records.compactMap(\.transactionId))
        var remove: [UUID] = []
        var replacements: [UUID] = []
        let currencies = Dictionary(accounts.map { ($0.id, $0.currency) }, uniquingKeysWith: { a, _ in a })
        for o in IncomePlanner.occurrences(out, today: today, calendar: calendar) {
            let window = max(o.income.windowDays, 0)
            guard o.expected.adding(days: -window, calendar) <= today else { continue }
            let record = out.record(o.income.id, o.period)
            let replacing = record?.status == .received
            if replacing && record?.recordedByPrompt != true { continue }
            guard let currency = currencies[o.income.accountId] else { continue }
            let amount: Decimal?
            if currency == o.income.currency.uppercased() {
                amount = o.income.amount
            } else {
                amount = rates?.convert(o.income.amount, from: o.income.currency, to: currency)
            }
            guard let amount else { continue }
            let candidates = transactions.filter { t in
                !linked.contains(t.id) && !IncomeMatcher.isPromptTransaction(t) && t.source != .frogshop
                    && (!replacing || t.source == .csv || t.source == .ofx)
                    && IncomeMatcher.matches(t, o.income, expected: o.expected, amount: amount, calendar: calendar)
            }
            func score(_ t: FinanceTransaction) -> (Int, Decimal, Date) {
                (abs(o.expected.days(to: IncomeDay.of(t.date, calendar), calendar)), abs(t.amount - amount), t.date)
            }
            guard let best = candidates.min(by: { score($0) < score($1) }) else { continue }
            if replacing, let old = record?.transactionId {
                remove.append(old)
                linked.remove(old)
                replacements.append(best.id)
            }
            out.set(IncomeRecord(incomeId: o.income.id, period: o.period, status: .received, transactionId: best.id))
            linked.insert(best.id)
        }
        return IncomeReconcileResult(file: out, removeTransactions: remove, replacements: replacements)
    }
}
