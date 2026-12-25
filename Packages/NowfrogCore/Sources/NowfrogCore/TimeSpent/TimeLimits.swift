import Foundation

/// What a limit watches: the dedicated total or one category.
public enum TimeLimitTarget: Hashable, Sendable {
    case total
    case category(TimeSpentCategory)

    public static let all: [TimeLimitTarget] = [.total] + TimeSpentCategory.allCases.map { .category($0) }

    public var key: String {
        switch self {
        case .total: return "total"
        case .category(let c): return c.rawValue
        }
    }

    public init?(key: String) {
        if key == "total" { self = .total } else if let c = TimeSpentCategory(rawValue: key) { self = .category(c) } else { return nil }
    }

    public var filter: TimeSpentFilter {
        switch self {
        case .total: return .all
        case .category(let c): return .category(c)
        }
    }

    public var title: String {
        switch self {
        case .total: return "Total"
        case .category(let c): return c.title
        }
    }
}

/// A daily or weekly limit. Off until the owner turns it on.
public struct TimeLimit: Equatable, Sendable, Identifiable {
    public enum Period: String, Codable, CaseIterable, Sendable {
        case day, week

        public var adjective: String { self == .day ? "daily" : "weekly" }
    }

    public var target: TimeLimitTarget
    public var period: Period
    public var minutes: Int
    public var isOn: Bool

    public init(target: TimeLimitTarget, period: Period, minutes: Int, isOn: Bool) {
        self.target = target
        self.period = period
        self.minutes = minutes
        self.isOn = isOn
    }

    public var id: String { "\(target.key).\(period.rawValue)" }

    /// What a limit starts at when it is first turned on.
    public static func defaultMinutes(_ target: TimeLimitTarget, _ period: Period) -> Int {
        let day: Int
        switch target {
        case .total: day = 240
        case .category(.music): day = 240
        case .category(.movies): day = 180
        case .category(.videos), .category(.rss): day = 60
        case .category: day = 120
        }
        return period == .day ? day : day * 5
    }
}

extension TimeLimit: Codable {
    private enum CodingKeys: String, CodingKey { case target, period, minutes, isOn = "on" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let target = TimeLimitTarget(key: try c.decode(String.self, forKey: .target)) else {
            throw DecodingError.dataCorruptedError(forKey: .target, in: c, debugDescription: "unknown target")
        }
        self.target = target
        period = try c.decode(Period.self, forKey: .period)
        minutes = try c.decode(Int.self, forKey: .minutes)
        isOn = (try? c.decodeIfPresent(Bool.self, forKey: .isOn)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(target.key, forKey: .target)
        try c.encode(period, forKey: .period)
        try c.encode(minutes, forKey: .minutes)
        try c.encode(isOn, forKey: .isOn)
    }
}

/// Every limit (total and each category, per day and per week), all off by default.
/// `Documents/Profile/time-limits.json` keeps only the ones the owner touched.
public struct TimeLimits: Equatable, Sendable {
    private var stored: [String: TimeLimit] = [:]

    public init() {}

    public func limit(_ target: TimeLimitTarget, _ period: TimeLimit.Period) -> TimeLimit {
        let id = "\(target.key).\(period.rawValue)"
        return stored[id] ?? TimeLimit(target: target, period: period, minutes: TimeLimit.defaultMinutes(target, period), isOn: false)
    }

    public mutating func set(_ limit: TimeLimit) { stored[limit.id] = limit }

    /// Total first, then each category; daily before weekly.
    public var all: [TimeLimit] { TimeLimitTarget.all.flatMap { t in TimeLimit.Period.allCases.map { limit(t, $0) } } }

    public var active: [TimeLimit] { all.filter { $0.isOn && $0.minutes > 0 } }
}

extension TimeLimits: Codable {
    private enum CodingKeys: String, CodingKey { case version, limits }

    /// Tolerant: limits it cannot read are dropped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([JSONValue].self, forKey: .limits)) ?? nil
        for value in raw ?? [] {
            guard let data = try? JSONEncoder().encode(value), let l = try? JSONDecoder().decode(TimeLimit.self, from: data) else { continue }
            stored[l.id] = l
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encode(all.filter { stored[$0.id] != nil }, forKey: .limits)
    }
}

/// Which limits already notified, and for which period and value: one notification per period per limit (changing a
/// limit arms it again). Internal state, `Library/Application Support/nowfrog/time-limits-sent.json`.
public struct TimeLimitMemory: Codable, Equatable, Sendable {
    /// Limit id → "period start|minutes".
    public var sent: [String: String] = [:]

    public init() {}
}

/// A limit just crossed: the local notification to show.
public struct TimeLimitAlert: Equatable, Sendable {
    public let limit: TimeLimit
    public let used: Double
    /// `YYYY-MM-DD` of the day, or of the Monday of the week.
    public let periodKey: String

    public var identifier: String { "timespent.limit.\(limit.id).\(periodKey)" }

    public var title: String {
        let what = "\(limit.period.adjective) limit reached"
        switch limit.target {
        case .total: return what.prefix(1).uppercased() + what.dropFirst()
        case .category(let c): return "\(c.title): \(what)"
        }
    }

    public var body: String {
        let when = limit.period == .day ? "today" : "this week"
        let used = TimeSpentFormat.span(self.used), max = TimeSpentFormat.span(Double(limit.minutes))
        switch limit.target {
        case .total: return "\(used) \(when), over your \(max) limit."
        case .category(let c): return "\(used) of \(c.title) \(when), over your \(max) limit."
        }
    }
}

public enum TimeLimitCheck {
    /// The day or the week (from Monday) containing `now`, with its key.
    public static func period(_ p: TimeLimit.Period, now: Date, calendar: Calendar) -> (from: Date, to: Date, key: String) {
        switch p {
        case .day:
            let start = calendar.startOfDay(for: now)
            return (start, CalendarDays.next(start, calendar), TVDates.day(start, calendar))
        case .week:
            let start = CalendarDays.startOfWeek(now, calendar)
            let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
            return (start, end, TVDates.day(start, calendar))
        }
    }

    /// The limits crossed in their current period that have not notified yet; `memory` remembers them.
    public static func crossings(_ limits: TimeLimits, ledger: TimeSpentLedger, now: Date,
                                 memory: inout TimeLimitMemory) -> [TimeLimitAlert] {
        var out: [TimeLimitAlert] = []
        for limit in limits.active {
            let p = period(limit.period, now: now, calendar: ledger.calendar)
            let used = ledger.minutes(limit.target.filter, from: p.from, to: p.to)
            guard used >= Double(limit.minutes) else { continue }
            let stamp = "\(p.key)|\(limit.minutes)"
            guard memory.sent[limit.id] != stamp else { continue }
            memory.sent[limit.id] = stamp
            out.append(TimeLimitAlert(limit: limit, used: used, periodKey: p.key))
        }
        return out
    }
}

/// Reads and writes the limits (`Documents/Profile/time-limits.json`, backed up) and what was notified (internal).
public struct TimeLimitsStore: Sendable {
    public static let fileName = "time-limits"
    public static let memoryName = "time-limits-sent"

    private let documents: JSONFileStore
    private let state: JSONFileStore

    public init(folders: LocalFolders) {
        documents = JSONFileStore(directory: folders.url(.profile))
        state = JSONFileStore(directory: folders.stateDirectory)
    }

    public func load() throws -> TimeLimits { try documents.read(TimeLimits.self, name: Self.fileName) ?? TimeLimits() }
    public func save(_ limits: TimeLimits) throws { try documents.write(limits, name: Self.fileName) }
    public func loadMemory() -> TimeLimitMemory { ((try? state.read(TimeLimitMemory.self, name: Self.memoryName)) ?? nil) ?? TimeLimitMemory() }
    public func saveMemory(_ m: TimeLimitMemory) throws { try state.write(m, name: Self.memoryName) }
}
