import Foundation

/// How often a subscription renews. Stored as a readable string: "monthly", "every-3-months"…
public enum BillingCycle: Codable, Equatable, Hashable, Sendable {
    case weekly, monthly, quarterly, yearly
    case everyNMonths(Int)

    public var label: String {
        switch self {
        case .weekly: return "weekly"
        case .monthly: return "monthly"
        case .quarterly: return "quarterly"
        case .yearly: return "yearly"
        case .everyNMonths(let n): return n == 1 ? "monthly" : "every \(n) months"
        }
    }

    var token: String {
        switch self {
        case .weekly: return "weekly"
        case .monthly: return "monthly"
        case .quarterly: return "quarterly"
        case .yearly: return "yearly"
        case .everyNMonths(let n): return "every-\(n)-months"
        }
    }

    /// Months per renewal (nil for weekly).
    var months: Int? {
        switch self {
        case .weekly: return nil
        case .monthly: return 1
        case .quarterly: return 3
        case .yearly: return 12
        case .everyNMonths(let n): return min(max(n, 1), 1200)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self).lowercased()
        switch text {
        case "weekly": self = .weekly
        case "monthly": self = .monthly
        case "quarterly": self = .quarterly
        case "yearly", "annual", "annually": self = .yearly
        default:
            let parts = text.split(separator: "-")
            if parts.count == 3, parts[0] == "every", parts[2] == "months" || parts[2] == "month", let n = Int(parts[1]), n > 0 {
                self = .everyNMonths(n)
            } else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown cycle \"\(text)\"")
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(token)
    }
}

public struct SubscriptionItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var amount: Decimal
    /// ISO 4217 code, upper case.
    public var currency: String
    public var cycle: BillingCycle
    public var startDate: Date
    public var nextRenewal: Date
    /// Days before a renewal to remind (0 = on the day, negative = no reminder).
    public var remindDaysBefore: Int
    public var category: String
    public var notes: String
    public var active: Bool
    /// The Finance account it is paid from, by name.
    public var paymentAccount: String?

    public init(id: UUID = UUID(), name: String, amount: Decimal, currency: String = "EUR", cycle: BillingCycle = .monthly,
                startDate: Date, nextRenewal: Date, remindDaysBefore: Int = 1, category: String = "", notes: String = "",
                active: Bool = true, paymentAccount: String? = nil) {
        self.id = id
        self.name = name
        self.amount = amount
        self.currency = currency
        self.cycle = cycle
        self.startDate = startDate
        self.nextRenewal = nextRenewal
        self.remindDaysBefore = remindDaysBefore
        self.category = category
        self.notes = notes
        self.active = active
        self.paymentAccount = paymentAccount
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, amount, currency, cycle, startDate, nextRenewal, remindDaysBefore, category, notes, active, paymentAccount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        amount = try c.decode(Decimal.self, forKey: .amount)
        currency = try c.decodeIfPresent(String.self, forKey: .currency)?.uppercased() ?? "EUR"
        cycle = try c.decodeIfPresent(BillingCycle.self, forKey: .cycle) ?? .monthly
        startDate = try c.decode(Date.self, forKey: .startDate)
        nextRenewal = try c.decodeIfPresent(Date.self, forKey: .nextRenewal) ?? startDate
        remindDaysBefore = try c.decodeIfPresent(Int.self, forKey: .remindDaysBefore) ?? 1
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? true
        paymentAccount = try c.decodeIfPresent(String.self, forKey: .paymentAccount)
    }
}

/// `Subscriptions/subscriptions.json`
public struct SubscriptionsFile: Codable, Equatable, Sendable {
    public var subscriptions: [SubscriptionItem]
    public init(subscriptions: [SubscriptionItem]) { self.subscriptions = subscriptions }
}

public struct CostTotals: Equatable, Sendable {
    public var monthlyEUR: Decimal
    public var yearlyEUR: Decimal
    /// Currencies with no rate: their subscriptions are left out of the totals.
    public var missingRates: [String]
    public var excluded: [UUID]
}

public struct UpcomingRenewal: Equatable, Sendable {
    public let subscription: SubscriptionItem
    public let date: Date
    public let daysAway: Int
}

/// Renewal dates, costs and reminders. Pure; dates follow the injected calendar.
public enum SubscriptionMath {
    // MARK: Dates

    /// The renewal after the one on `date` (a day). Monthly cycles keep the start date's day of the month
    /// (31 January → 28 February → 31 March) unless the renewal was moved to another day, which then sticks.
    public static func renewal(after date: Date, start: Date, cycle: BillingCycle, calendar: Calendar) -> Date? {
        typealias Day = Recurrence.Day
        let current = Recurrence.day(of: date, calendar)
        let next: Day?
        if let months = cycle.months {
            let startDay = Recurrence.day(of: start, calendar).d
            guard let lastNow = Recurrence.daysIn(current.y, current.m, calendar) else { return nil }
            let anchorDay = current.d == min(startDay, lastNow) ? startDay : current.d
            let (y, m) = Recurrence.monthAdding(months, toYear: current.y, month: current.m)
            guard let last = Recurrence.daysIn(y, m, calendar) else { return nil }
            next = Day(y: y, m: m, d: min(anchorDay, last))
        } else {
            next = Recurrence.add(days: 7, to: current, calendar)
        }
        return next.flatMap { Recurrence.noon($0, calendar) }.map { calendar.startOfDay(for: $0) }
    }

    /// The first renewal on or after `today`, counting from the start date (which counts itself).
    public static func firstRenewal(start: Date, cycle: BillingCycle, onOrAfter today: Date, calendar: Calendar) -> Date? {
        let day = calendar.startOfDay(for: today)
        var d = calendar.startOfDay(for: start)
        for _ in 0..<100_000 {
            if d >= day { return d }
            guard let next = renewal(after: d, start: start, cycle: cycle, calendar: calendar) else { return nil }
            d = next
        }
        return nil
    }

    /// Moves `nextRenewal` past today; returns every renewal that was passed (each one is a payment).
    public static func advance(_ s: SubscriptionItem, today: Date, calendar: Calendar) -> (SubscriptionItem, passed: [Date]) {
        guard s.active else { return (s, []) }
        var s = s
        var passed: [Date] = []
        let day = calendar.startOfDay(for: today)
        while calendar.startOfDay(for: s.nextRenewal) <= day, passed.count < 10_000 {
            passed.append(s.nextRenewal)
            guard let next = renewal(after: s.nextRenewal, start: s.startDate, cycle: s.cycle, calendar: calendar) else { break }
            s.nextRenewal = next
        }
        return (s, passed)
    }

    static func daysBetween(_ a: Date, _ b: Date, _ calendar: Calendar) -> Int {
        let from = calendar.startOfDay(for: a), to = calendar.startOfDay(for: b)
        // Whole calendar days, counted on the wall clock (23 and 25 hour days count as one).
        return calendar.dateComponents([.day], from: from, to: to).day ?? 0
    }

    // MARK: Money

    public static func monthlyCost(_ s: SubscriptionItem) -> Decimal {
        guard let m = s.cycle.months else { return s.amount * 52 / 12 }
        return s.amount / Decimal(m)
    }

    public static func yearlyCost(_ s: SubscriptionItem) -> Decimal {
        guard let m = s.cycle.months else { return s.amount * 52 }
        return s.amount * 12 / Decimal(m)
    }

    /// Active subscriptions converted with `eurPerUnit` (EUR is 1 unless the table says otherwise).
    public static func totals(_ subs: [SubscriptionItem], eurPerUnit: [String: Decimal]) -> CostTotals {
        var monthly: Decimal = 0, yearly: Decimal = 0
        var missing = Set<String>()
        var excluded: [UUID] = []
        for s in subs where s.active {
            let code = s.currency.uppercased()
            guard let rate = eurPerUnit[code] ?? (code == "EUR" ? 1 : nil) else {
                missing.insert(code)
                excluded.append(s.id)
                continue
            }
            monthly += monthlyCost(s) * rate
            yearly += yearlyCost(s) * rate
        }
        return CostTotals(monthlyEUR: monthly, yearlyEUR: yearly, missingRates: missing.sorted(), excluded: excluded)
    }

    public static func rounded(_ value: Decimal, scale: Int = 2) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, scale, .plain)
        return result
    }

    /// "12.99", "10.00": two decimals, dot separator (for notifications and files; the UI formats by locale).
    public static func format(_ value: Decimal) -> String {
        let text = "\(rounded(value))"
        guard let dot = text.firstIndex(of: ".") else { return text + ".00" }
        let decimals = text.distance(from: text.index(after: dot), to: text.endIndex)
        return decimals >= 2 ? text : text + String(repeating: "0", count: 2 - decimals)
    }

    // MARK: Lists and reminders

    /// Active renewals from today to `days` days ahead, soonest first.
    public static func upcoming(_ subs: [SubscriptionItem], days: Int, today: Date, calendar: Calendar) -> [UpcomingRenewal] {
        subs.enumerated()
            .compactMap { i, s -> (Int, UpcomingRenewal)? in
                guard s.active else { return nil }
                let away = daysBetween(today, s.nextRenewal, calendar)
                guard away >= 0, away <= days else { return nil }
                return (i, UpcomingRenewal(subscription: s, date: s.nextRenewal, daysAway: away))
            }
            .sorted { a, b in a.1.date != b.1.date ? a.1.date < b.1.date : a.0 < b.0 }
            .map(\.1)
    }

    /// One reminder per active subscription, `remindDaysBefore` days before its next renewal at `hour`:00.
    public static func notificationPlan(_ subs: [SubscriptionItem], now: Date, calendar: Calendar, hour: Int = 9,
                                        limit: Int = 60) -> [ScheduledNotification] {
        guard limit > 0 else { return [] }
        let items = subs.enumerated().compactMap { i, s -> (Int, ScheduledNotification)? in
            guard s.active, s.remindDaysBefore >= 0, s.remindDaysBefore <= 366 else { return nil }
            guard let day = calendar.date(byAdding: .day, value: -s.remindDaysBefore, to: calendar.startOfDay(for: s.nextRenewal)),
                  let at = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day), at > now else { return nil }
            let when: String
            switch s.remindDaysBefore {
            case 0: when = "today"
            case 1: when = "tomorrow"
            default: when = "in \(s.remindDaysBefore) days"
            }
            return (i, ScheduledNotification(id: "subscription.\(s.id.uuidString)", at: at, title: "\(s.name) renews \(when)",
                                             body: "\(format(s.amount)) \(s.currency) · \(s.cycle.label)"))
        }
        return items.sorted { a, b in a.1.at != b.1.at ? a.1.at < b.1.at : a.0 < b.0 }.prefix(limit).map(\.1)
    }
}
