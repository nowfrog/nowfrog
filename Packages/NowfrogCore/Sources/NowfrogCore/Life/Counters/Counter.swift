import Foundation

public struct CounterEvent: Codable, Equatable, Hashable, Sendable {
    public var at: Date
    public var delta: Int

    public init(at: Date, delta: Int) {
        self.at = at
        self.delta = delta
    }
}

/// A user-defined tally, stored as `Counters/<id>.json`.
public struct Counter: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// SF Symbol name.
    public var symbol: String
    /// "#RRGGBB"
    public var colorHex: String
    public var createdAt: Date
    public var archived: Bool
    /// When set, a day counts for streaks only when its total reaches it.
    public var dailyGoal: Int?
    public var events: [CounterEvent]

    public static let defaultSymbol = "plus.circle"
    public static let defaultColor = "#5E5CE6"

    public init(id: UUID = UUID(), name: String, symbol: String = Counter.defaultSymbol, colorHex: String = Counter.defaultColor,
                createdAt: Date = Date(timeIntervalSince1970: 0), archived: Bool = false, dailyGoal: Int? = nil,
                events: [CounterEvent] = []) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.archived = archived
        self.dailyGoal = dailyGoal
        self.events = events
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, symbol, colorHex, createdAt, archived, dailyGoal, events
    }

    /// Files may be written by hand: only `id` and `name` are required.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? Self.defaultSymbol
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? Self.defaultColor
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        dailyGoal = try c.decodeIfPresent(Int.self, forKey: .dailyGoal)
        events = try c.decodeIfPresent([CounterEvent].self, forKey: .events) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
            ?? events.map(\.at).min() ?? Date(timeIntervalSince1970: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(symbol, forKey: .symbol)
        try c.encode(colorHex, forKey: .colorHex)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(archived, forKey: .archived)
        try c.encodeIfPresent(dailyGoal, forKey: .dailyGoal)
        try c.encode(events, forKey: .events)
    }
}

public struct DayTotal: Equatable, Hashable, Sendable {
    /// Start of the day in the calendar used.
    public let day: Date
    public let total: Int

    public init(day: Date, total: Int) {
        self.day = day
        self.total = total
    }
}

public struct CounterSummary: Equatable, Sendable {
    public var today: Int
    public var week: Int
    public var month: Int
    public var allTime: Int
    public var currentStreak: Int
    public var bestStreak: Int
    public var record: DayTotal?
}

/// Statistics for a counter. Weeks start on Monday; days are those of the injected calendar.
public enum CounterStats {
    public static func dailyTotals(_ events: [CounterEvent], calendar: Calendar) -> [Date: Int] {
        var totals: [Date: Int] = [:]
        for e in events {
            let day = calendar.startOfDay(for: e.at)
            totals[day] = (totals[day] ?? 0).saturatingAdd(e.delta)
        }
        return totals
    }

    static func sum(_ events: [CounterEvent], from start: Date, to end: Date) -> Int {
        events.reduce(0) { $1.at >= start && $1.at < end ? $0.saturatingAdd($1.delta) : $0 }
    }

    public static func today(_ events: [CounterEvent], now: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: now)
        return sum(events, from: start, to: CalendarDays.next(start, calendar))
    }

    public static func thisWeek(_ events: [CounterEvent], now: Date, calendar: Calendar) -> Int {
        let start = CalendarDays.startOfWeek(now, calendar)
        var end = start
        for _ in 0..<7 { end = CalendarDays.next(end, calendar) }
        return sum(events, from: start, to: end)
    }

    public static func thisMonth(_ events: [CounterEvent], now: Date, calendar: Calendar) -> Int {
        guard let interval = calendar.dateInterval(of: .month, for: now) else { return 0 }
        return sum(events, from: interval.start, to: interval.end)
    }

    public static func allTime(_ events: [CounterEvent]) -> Int {
        events.reduce(0) { $0.saturatingAdd($1.delta) }
    }

    private static func threshold(_ goal: Int?) -> Int {
        guard let goal, goal > 0 else { return 1 }
        return goal
    }

    /// Consecutive qualifying days ending today; today not reached yet does not break it (it ends yesterday then).
    public static func currentStreak(_ events: [CounterEvent], goal: Int?, now: Date, calendar: Calendar) -> Int {
        let totals = dailyTotals(events, calendar: calendar)
        let need = threshold(goal)
        var day = calendar.startOfDay(for: now)
        if (totals[day] ?? 0) < need { day = CalendarDays.previous(day, calendar) }
        var streak = 0
        while (totals[day] ?? 0) >= need {
            streak += 1
            day = CalendarDays.previous(day, calendar)
        }
        return streak
    }

    public static func bestStreak(_ events: [CounterEvent], goal: Int?, calendar: Calendar) -> Int {
        let need = threshold(goal)
        let days = dailyTotals(events, calendar: calendar).filter { $0.value >= need }.keys.sorted()
        var best = 0
        var run = 0
        var previous: Date?
        for day in days {
            if let p = previous, CalendarDays.next(p, calendar) == day { run += 1 } else { run = 1 }
            best = max(best, run)
            previous = day
        }
        return best
    }

    /// The last `days` days (today included), oldest first, with zero for days without events.
    public static func series(_ events: [CounterEvent], days: Int, now: Date, calendar: Calendar) -> [DayTotal] {
        guard days > 0 else { return [] }
        let totals = dailyTotals(events, calendar: calendar)
        var day = calendar.startOfDay(for: now)
        var out: [DayTotal] = []
        for _ in 0..<min(days, 100_000) {
            out.append(DayTotal(day: day, total: totals[day] ?? 0))
            day = CalendarDays.previous(day, calendar)
        }
        return out.reversed()
    }

    /// The day with the highest positive total (the earliest one on a tie).
    public static func recordDay(_ events: [CounterEvent], calendar: Calendar) -> DayTotal? {
        var best: DayTotal?
        for (day, total) in dailyTotals(events, calendar: calendar) where total > 0 {
            if let b = best, b.total > total || (b.total == total && b.day < day) { continue }
            best = DayTotal(day: day, total: total)
        }
        return best
    }

    public static func summary(_ counter: Counter, now: Date, calendar: Calendar) -> CounterSummary {
        let e = counter.events
        return CounterSummary(
            today: today(e, now: now, calendar: calendar),
            week: thisWeek(e, now: now, calendar: calendar),
            month: thisMonth(e, now: now, calendar: calendar),
            allTime: allTime(e),
            currentStreak: currentStreak(e, goal: counter.dailyGoal, now: now, calendar: calendar),
            bestStreak: bestStreak(e, goal: counter.dailyGoal, calendar: calendar),
            record: recordDay(e, calendar: calendar))
    }
}
