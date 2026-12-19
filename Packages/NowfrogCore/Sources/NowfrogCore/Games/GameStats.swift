import Foundation

/// The Games statistics page. HalfFrog only had the four status counts and "unrated completed"; the rest is
/// computed on the device from the game records (milestone dates) and the activity log (played minutes).
public enum GameStats {
    public struct Count: Equatable, Sendable, Identifiable {
        public let name: String
        public let count: Int
        public var id: String { name }
    }

    public struct YearCount: Equatable, Sendable, Identifiable {
        public let year: Int
        public let count: Int
        public var id: Int { year }
    }

    public struct Library: Equatable, Sendable {
        public var counts: GameCounts
        public var averageRating: Double?
        public var ratedCount: Int
        /// Index 1…10: games whose rating rounds up to it (index 0 unused).
        public var ratingBuckets: [Int]
        public var platforms: [Count]
        public var genres: [Count]
        public var completedPerYear: [YearCount]
        public var addedPerYear: [YearCount]
        /// Expected story hours of the backlog (time to beat).
        public var backlogHours: Int
        public var completionRate: Double
        public var favorites: Int
        public var withSaves: Int
        /// What the platform, genre and year figures leave out.
        public var noPlatform: Int
        public var noGenre: Int
        public var completedUndated: Int
    }

    static func year(_ day: String) -> Int? {
        guard day.count >= 4, let y = Int(day.prefix(4)), y > 1900 else { return nil }
        return y
    }

    static func tally(_ values: [String]) -> [Count] {
        var c: [String: Int] = [:]
        for v in values where !v.isEmpty { c[v, default: 0] += 1 }
        return c.map { Count(name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedLowercase < $1.name.localizedLowercase }
    }

    static func perYear(_ years: [Int]) -> [YearCount] {
        var c: [Int: Int] = [:]
        for y in years { c[y, default: 0] += 1 }
        return c.map { YearCount(year: $0.key, count: $0.value) }.sorted { $0.year < $1.year }
    }

    public static func library(_ games: [GameRecord], tags: [GameTag], calendar: Calendar) -> Library {
        let visible = GameQuery.visible(games, tags: tags)
        let rated = visible.filter { $0.rating > 0 }
        var buckets = Array(repeating: 0, count: 11)
        for b in rated.compactMap(ratingBucket) { buckets[b] += 1 }
        let counts = GameQuery.counts(games, tags: tags)
        return Library(
            counts: counts,
            averageRating: rated.isEmpty ? nil : rated.map(\.rating).reduce(0, +) / Double(rated.count),
            ratedCount: rated.count,
            ratingBuckets: buckets,
            platforms: tally(visible.map(\.platform)),
            genres: tally(visible.flatMap { Array(named($0.genres)) }),
            completedPerYear: perYear(visible.compactMap(completedYear)),
            addedPerYear: perYear(visible.compactMap { year($0.addedDate) }),
            backlogHours: visible.map(backlogHours).reduce(0, +),
            completionRate: counts.total == 0 ? 0 : Double(counts.completed) / Double(counts.total),
            favorites: visible.filter(\.favorite).count,
            withSaves: visible.filter { !$0.saveFile.isEmpty }.count,
            noPlatform: visible.filter { matches($0, .noPlatform) }.count,
            noGenre: visible.filter { matches($0, .noGenre) }.count,
            completedUndated: visible.filter { matches($0, .completedUndated) }.count)
    }

    /// Games completed in each month of `year` (index 0 = January). Estimated dates count: they are month-level.
    public static func completedPerMonth(_ games: [GameRecord], tags: [GameTag], year: Int) -> [Int] {
        var months = Array(repeating: 0, count: 12)
        for done in GameQuery.visible(games, tags: tags).compactMap(completedMonth) where done.year == year {
            months[done.month - 1] += 1
        }
        return months
    }

    // MARK: Play time (from "played" events)

    public struct GameMinutes: Equatable, Sendable, Identifiable {
        public let itemId: String
        public let title: String
        public let minutes: Int
        public let sessions: Int
        public var id: String { itemId }
    }

    public struct DayMinutes: Equatable, Sendable, Identifiable {
        public let day: Date
        public let minutes: Int
        public var id: Date { day }
    }

    public struct Play: Equatable, Sendable {
        public var totalMinutes = 0
        public var sessions = 0
        public var todayMinutes = 0
        public var weekMinutes = 0
        public var monthMinutes = 0
        public var yearMinutes = 0
        public var currentStreak = 0
        public var longestStreak = 0
        /// The days of the streaks, nil without one.
        public var currentStreakPeriod: PlayPeriod?
        public var longestStreakPeriod: PlayPeriod?
        public var perGame: [GameMinutes] = []
        /// Minutes per local day (start of day).
        public var byDay: [Date: Int] = [:]

        public func lastDays(_ n: Int, now: Date, calendar: Calendar) -> [DayMinutes] {
            var out: [DayMinutes] = []
            var d = calendar.startOfDay(for: now)
            for _ in 0..<max(0, n) {
                out.append(DayMinutes(day: d, minutes: byDay[d] ?? 0))
                d = CalendarDays.previous(d, calendar)
            }
            return out.reversed()
        }
    }

    /// The length of a logged session.
    public static func minutes(_ e: ActivityEvent) -> Int {
        guard let v = e.value else { return 0 }
        return max(0, Int(NSDecimalNumber(decimal: v).doubleValue.rounded()))
    }

    /// Events in log order → newest first by date (at the same instant, the one logged later first).
    public static func newestFirst(_ log: [ActivityEvent]) -> [ActivityEvent] {
        log.enumerated()
            .sorted { $0.element.at != $1.element.at ? $0.element.at > $1.element.at : $0.offset > $1.offset }
            .map(\.element)
    }

    /// The sessions played in one month.
    public struct SessionMonth: Equatable, Sendable, Identifiable {
        /// The month's first instant.
        public let month: Date
        public let minutes: Int
        public let sessions: [ActivityEvent]
        public var id: Date { month }
    }

    /// Every logged session among `events` (newest first, as `GamesStore.activity(for:)` gives them), by month.
    public static func sessionMonths(_ events: [ActivityEvent], calendar: Calendar) -> [SessionMonth] {
        var groups: [(month: Date, sessions: [ActivityEvent])] = []
        for e in events where e.section == .games && e.kind == .played {
            let month = calendar.dateInterval(of: .month, for: e.at)?.start ?? calendar.startOfDay(for: e.at)
            if groups.last?.month == month { groups[groups.count - 1].sessions.append(e) } else { groups.append((month, [e])) }
        }
        return groups.map { SessionMonth(month: $0.month, minutes: $0.sessions.map(minutes).reduce(0, +), sessions: $0.sessions) }
    }

    public static func play(_ events: [ActivityEvent], now: Date, calendar: Calendar) -> Play {
        var p = Play()
        let sessions = events.filter { $0.section == .games && $0.kind == .played }
        let today = calendar.startOfDay(for: now)
        let week = CalendarDays.startOfWeek(now, calendar)
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
        let year = calendar.dateInterval(of: .year, for: now)?.start ?? today
        var perGame: [String: (title: String, minutes: Int, sessions: Int)] = [:]
        for e in sessions {
            let m = minutes(e)
            p.totalMinutes += m
            p.sessions += 1
            let d = calendar.startOfDay(for: e.at)
            p.byDay[d, default: 0] += m
            if e.at <= now {
                if d == today { p.todayMinutes += m }
                if e.at >= week { p.weekMinutes += m }
                if e.at >= month { p.monthMinutes += m }
                if e.at >= year { p.yearMinutes += m }
            }
            let prev = perGame[e.itemId]
            perGame[e.itemId] = (e.title, (prev?.minutes ?? 0) + m, (prev?.sessions ?? 0) + 1)
        }
        p.perGame = ranked(perGame.map { GameMinutes(itemId: $0.key, title: $0.value.title, minutes: $0.value.minutes, sessions: $0.value.sessions) })

        // Streaks over days with at least one session.
        let days = p.byDay.filter { $0.value > 0 }.keys.sorted()
        var longest = 0, run = 0
        var previous: Date?, runStart = today
        for d in days {
            if let previous, CalendarDays.next(previous, calendar) == d { run += 1 } else { run = 1; runStart = d }
            if run >= longest {
                longest = run
                p.longestStreakPeriod = .days(from: runStart, through: d, calendar: calendar)
            }
            previous = d
        }
        p.longestStreak = longest
        var current = 0
        var cursor = today
        if p.byDay[cursor] == nil { cursor = CalendarDays.previous(today, calendar) } // today not played yet still counts
        let lastPlayed = cursor
        while (p.byDay[cursor] ?? 0) > 0 {
            current += 1
            p.currentStreakPeriod = .days(from: cursor, through: lastPlayed, calendar: calendar)
            cursor = CalendarDays.previous(cursor, calendar)
        }
        p.currentStreak = current
        return p
    }

    public static func durationText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}
