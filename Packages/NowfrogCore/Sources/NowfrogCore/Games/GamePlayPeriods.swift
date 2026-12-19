import Foundation

/// The Play Time screen: the logged sessions cut by week, month, year or all time.
extension GameStats {
    public enum PeriodKind: String, Codable, Sendable {
        /// `days` is any run of days (a streak).
        case day, week, month, year, all, days

        /// The ones the screen switches between.
        public static let switchable: [PeriodKind] = [.week, .month, .year, .all]
    }

    /// A span of whole local days. The end is not included.
    public struct PlayPeriod: Hashable, Codable, Sendable {
        public let kind: PeriodKind
        public let start: Date
        public let end: Date

        public static let all = PlayPeriod(kind: .all, start: .distantPast, end: .distantFuture)

        /// The day, week (from Monday), month or year `date` falls in.
        public static func containing(_ date: Date, _ kind: PeriodKind, calendar: Calendar) -> PlayPeriod {
            let day = calendar.startOfDay(for: date)
            switch kind {
            case .all:
                return .all
            case .day, .days:
                return PlayPeriod(kind: kind, start: day, end: CalendarDays.next(day, calendar))
            case .week:
                let start = CalendarDays.startOfWeek(date, calendar)
                return PlayPeriod(kind: .week, start: start, end: (0..<7).reduce(start) { d, _ in CalendarDays.next(d, calendar) })
            case .month, .year:
                let span = calendar.dateInterval(of: kind == .month ? .month : .year, for: date)
                return PlayPeriod(kind: kind, start: span?.start ?? day, end: span?.end ?? CalendarDays.next(day, calendar))
            }
        }

        /// From `first` to `last`, both included.
        public static func days(from first: Date, through last: Date, calendar: Calendar) -> PlayPeriod {
            PlayPeriod(kind: .days, start: calendar.startOfDay(for: first), end: CalendarDays.next(calendar.startOfDay(for: last), calendar))
        }

        public func contains(_ date: Date) -> Bool { kind == .all || (date >= start && date < end) }

        /// The start of the period's last day.
        public func lastDay(_ calendar: Calendar) -> Date { CalendarDays.previous(end, calendar) }
    }

    /// One bar of a period's chart: a day of a week or month, a month of a year, a year of all time.
    public struct PlayBar: Equatable, Sendable, Identifiable {
        public let period: PlayPeriod
        public let minutes: Int
        public var id: Date { period.start }
    }

    public struct PlaySummary: Equatable, Sendable {
        public let period: PlayPeriod
        public let minutes: Int
        public let sessions: Int
        public let playedDays: Int
        public let bars: [PlayBar]
        /// Every game played, most played first.
        public let games: [GameMinutes]

        public var averagePerPlayedDay: Int { playedDays == 0 ? 0 : Int((Double(minutes) / Double(playedDays)).rounded()) }
    }

    /// Every logged session, sorted and dated once, so that any period is read without going through the log again.
    ///
    /// As in `play` and the Claude connector, the current period runs up to now: a session dated in the future (a wrong
    /// clock) only counts in all time.
    public struct PlayLog: Equatable, Sendable {
        /// Newest first.
        public let sessions: [ActivityEvent]
        /// The start of each session's day, in the same order.
        private let days: [Date]
        /// Each game's latest name in the log.
        private let titles: [String: String]
        private let calendar: Calendar

        public init(_ events: [ActivityEvent], calendar: Calendar) {
            let played = events.filter { $0.section == .games && $0.kind == .played }
            var titles: [String: String] = [:]
            for e in played { titles[e.itemId] = e.title }
            let sorted = GameStats.newestFirst(played)
            var days: [Date] = []
            days.reserveCapacity(sorted.count)
            for e in sorted {
                // Going back in time: still the same day until its first instant is passed.
                if let d = days.last, e.at >= d { days.append(d) } else { days.append(calendar.startOfDay(for: e.at)) }
            }
            self.sessions = sorted
            self.days = days
            self.titles = titles
            self.calendar = calendar
        }

        // MARK: Moving between periods

        /// The period before, nil once there is nothing older.
        public func previous(_ period: PlayPeriod) -> PlayPeriod? {
            guard period.kind != .all, let first = sessions.last?.at, first < period.start else { return nil }
            return .containing(period.start.addingTimeInterval(-1), period.kind, calendar: calendar)
        }

        /// The period after, nil once it would be in the future.
        public func next(_ period: PlayPeriod, now: Date) -> PlayPeriod? {
            guard period.kind != .all, period.end <= now else { return nil }
            return .containing(period.end, period.kind, calendar: calendar)
        }

        /// Week / Month / Year / All stay on the same time: today if it is in view, else the last time played there.
        public func switched(_ period: PlayPeriod, to kind: PeriodKind, now: Date) -> PlayPeriod {
            let anchor = period.contains(now) ? now : sessions(in: period, now: now).first?.at ?? period.start
            return .containing(anchor, kind, calendar: calendar)
        }

        // MARK: Reading

        /// Where the sessions from `date` back begin.
        private func firstIndex(_ isOlder: (Date) -> Bool) -> Int {
            var low = 0, high = sessions.count
            while low < high {
                let mid = (low + high) / 2
                if isOlder(sessions[mid].at) { high = mid } else { low = mid + 1 }
            }
            return low
        }

        private func range(_ period: PlayPeriod, now: Date) -> Range<Int> {
            guard period.kind != .all else { return 0..<sessions.count }
            let from = firstIndex { $0 < period.end && (!period.contains(now) || $0 <= now) }
            return from..<max(from, firstIndex { $0 < period.start })
        }

        public func sessions(in period: PlayPeriod, now: Date) -> ArraySlice<ActivityEvent> { sessions[range(period, now: now)] }

        public func months(in period: PlayPeriod, now: Date) -> [SessionMonth] {
            GameStats.sessionMonths(Array(sessions(in: period, now: now)), calendar: calendar)
        }

        public func summary(_ period: PlayPeriod, now: Date) -> PlaySummary {
            let range = range(period, now: now)
            var total = 0
            var byDay: [Date: Int] = [:]
            var perGame: [String: (minutes: Int, sessions: Int)] = [:]
            for i in range {
                let m = GameStats.minutes(sessions[i])
                total += m
                byDay[days[i], default: 0] += m
                perGame[sessions[i].itemId, default: (0, 0)].minutes += m
                perGame[sessions[i].itemId, default: (0, 0)].sessions += 1
            }
            let games = perGame.map { GameMinutes(itemId: $0.key, title: titles[$0.key] ?? "", minutes: $0.value.minutes, sessions: $0.value.sessions) }
            return PlaySummary(period: period, minutes: total, sessions: range.count, playedDays: byDay.values.filter { $0 > 0 }.count,
                               bars: bars(period, byDay: byDay, now: now), games: GameStats.ranked(games))
        }

        private func bars(_ period: PlayPeriod, byDay: [Date: Int], now: Date) -> [PlayBar] {
            let unit: PeriodKind
            var span = (start: period.start, end: period.end)
            switch period.kind {
            case .day: return []
            case .week, .month, .days: unit = .day
            case .year: unit = .month
            case .all:
                unit = .year
                guard let first = sessions.last?.at, let last = sessions.first?.at else { return [] }
                span = (first, max(last, now).addingTimeInterval(1))
            }
            var out: [PlayBar] = []
            var p = PlayPeriod.containing(span.start, unit, calendar: calendar)
            while p.start < span.end {
                let minutes = unit == .day ? byDay[p.start] ?? 0 : byDay.reduce(0) { p.contains($1.key) ? $0 + $1.value : $0 }
                out.append(PlayBar(period: p, minutes: minutes))
                p = .containing(p.end, unit, calendar: calendar)
            }
            return out
        }
    }

    /// Most played first.
    static func ranked(_ games: [GameMinutes]) -> [GameMinutes] {
        games.sorted {
            if $0.minutes != $1.minutes { return $0.minutes > $1.minutes }
            return $0.title != $1.title ? $0.title < $1.title : $0.itemId < $1.itemId
        }
    }
}
