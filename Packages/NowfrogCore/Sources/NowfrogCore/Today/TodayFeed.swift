import Foundation

// The pure parts of the Today feed: each card's content worked out from the data its section already has on the
// phone (models, mirrors, activity logs). No I/O here; the app calls these with what it holds.

// MARK: Calendar

/// Today's events still to come or in progress, and the next thing coming (today or later).
public struct TodayAgenda: Equatable, Sendable {
    /// All-day events and the timed ones not over yet, in calendar order.
    public var today: [EventOccurrence]
    /// Today's timed events already over.
    public var finished: Int
    /// The first timed event starting now or later today; failing that, the first occurrence after today.
    public var next: EventOccurrence?
    public var nextIsToday: Bool

    public var isEmpty: Bool { today.isEmpty && next == nil && finished == 0 }

    /// The window to expand occurrences for: today and the next two weeks.
    public static func range(now: Date, calendar: Calendar, days: Int = 14) -> (from: Date, to: Date) {
        let start = calendar.startOfDay(for: now)
        return (start, calendar.date(byAdding: .day, value: days + 1, to: start) ?? start.addingTimeInterval(Double(days + 1) * 86400))
    }

    /// `occurrences` sorted as `CalendarQueries.visibleOccurrences` returns them.
    public static func make(_ occurrences: [EventOccurrence], now: Date, calendar: Calendar) -> TodayAgenda {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        let todays = occurrences.filter { $0.start < end && ($0.end > start || ($0.start == $0.end && $0.start >= start)) }
        let open = todays.filter { $0.isAllDay || $0.end > now || ($0.start == $0.end && $0.start >= now) }
        let finished = todays.count - open.count
        let timedToday = open.first { !$0.isAllDay && $0.start >= now }
        let later = occurrences.first { $0.start >= end }
        let next = timedToday ?? later
        return TodayAgenda(today: open, finished: finished, next: next, nextIsToday: timedToday != nil)
    }
}

// MARK: Reminders

public struct TodayReminders: Equatable, Sendable {
    /// Due today or overdue, not completed, soonest first (at most `limit`).
    public var items: [Reminder]
    public var overdue: Int
    public var total: Int
    /// Not completed and without a date, shown after the dated ones: flagged first, then the most recently created
    /// (at most `undatedLimit`).
    public var undated: [Reminder] = []
    public var undatedTotal: Int = 0

    /// Nothing to show: no card.
    public var isEmpty: Bool { total == 0 && undatedTotal == 0 }
    /// What the card leaves out ("+N more").
    public var more: Int { (total - items.count) + (undatedTotal - undated.count) }

    public static func make(_ reminders: [Reminder], now: Date, calendar: Calendar, limit: Int, undatedLimit: Int = 5) -> TodayReminders {
        let all = ReminderQueries.today(reminders, now: now, calendar: calendar)
        let overdue = all.filter { ReminderQueries.isOverdue($0, now: now, calendar: calendar) }.count
        let undated = ReminderQueries.undated(reminders)
        return TodayReminders(items: Array(all.prefix(max(0, limit))), overdue: overdue, total: all.count,
                              undated: Array(undated.prefix(max(0, undatedLimit))), undatedTotal: undated.count)
    }
}

// MARK: Counters

public struct TodayCounterRow: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let symbol: String
    public let colorHex: String
    public let today: Int
    public let goal: Int?
}

public enum TodayCounters {
    /// The counters in use (not archived), in the user's order, with today's total.
    public static func rows(_ counters: [Counter], now: Date, calendar: Calendar, limit: Int) -> [TodayCounterRow] {
        counters.filter { !$0.archived }.prefix(max(0, limit)).map { c in
            TodayCounterRow(id: c.id, name: c.name, symbol: c.symbol, colorHex: c.colorHex,
                            today: CounterStats.today(c.events, now: now, calendar: calendar), goal: c.dailyGoal)
        }
    }
}

// MARK: Daily pick

/// One item of a list chosen for the day: the same all day, a different one most days.
public enum TodayPick {
    public static func index(count: Int, day: String, salt: String) -> Int? {
        guard count > 0 else { return nil }
        // FNV-1a, then a final mix: stable across launches and platforms (unlike `Hasher`).
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in (salt + "|" + day).utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        h ^= h >> 33
        h = h &* 0xff51_afd7_ed55_8ccd
        h ^= h >> 33
        return Int(h % UInt64(count))
    }
}

// MARK: Books and games

public enum TodayBooks {
    /// Books being read, the most recently touched first (then started, then title).
    public static func reading(_ books: [Book]) -> [Book] {
        books.enumerated()
            .filter { $0.element.status == .reading }
            .sorted { a, b in
                let ta = a.element.updatedAt ?? a.element.startedAt ?? .distantPast
                let tb = b.element.updatedAt ?? b.element.startedAt ?? .distantPast
                return ta != tb ? ta > tb : a.offset < b.offset
            }
            .map(\.element)
    }
}

public enum TodayGames {
    /// Games marked Playing and not hidden, the most recently changed first.
    public static func playing(_ games: [GameRecord]) -> [GameRecord] {
        games.enumerated()
            .filter { $0.element.status == .playing && !$0.element.hidden }
            .sorted { a, b in
                let ta = a.element.ts ?? 0, tb = b.element.ts ?? 0
                return ta != tb ? ta > tb : a.offset < b.offset
            }
            .map(\.element)
    }
}

// MARK: TV Shows

public struct TodayTV: Equatable, Sendable {
    public struct Airing: Equatable, Sendable, Identifiable {
        public let show: ShowSnapshot
        public let episode: Episode
        public let date: Date
        /// Already out (it is in Next Up) or still to come today.
        public let aired: Bool
        public var id: String { show.id.key }
    }

    /// Episodes out today or airing later today, by time.
    public var airingToday: [Airing]
    /// The rest of Next Up (shows not already above).
    public var nextUp: [TVSchedule.NextUpItem]

    public var isEmpty: Bool { airingToday.isEmpty && nextUp.isEmpty }

    public static func make(nextUp: [TVSchedule.NextUpItem], upcoming: [TVSchedule.UpcomingItem], now: Date,
                            calendar: Calendar, limit: Int) -> TodayTV {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        var airing: [Airing] = []
        for item in nextUp {
            if let d = TVSchedule.airDate(item.episode, calendar: calendar), d >= start, d < end {
                airing.append(Airing(show: item.show, episode: item.episode, date: d, aired: true))
            }
        }
        for item in upcoming where item.date >= start && item.date < end {
            airing.append(Airing(show: item.show, episode: item.episode, date: item.date, aired: false))
        }
        airing.sort { $0.date != $1.date ? $0.date < $1.date : $0.show.name < $1.show.name }
        let shown = Set(airing.map(\.show.id.key))
        let rest = nextUp.filter { !shown.contains($0.show.id.key) }
        return TodayTV(airingToday: Array(airing.prefix(max(0, limit))), nextUp: Array(rest.prefix(max(0, limit))))
    }
}

// MARK: Social

public struct TodaySocial: Equatable, Sendable {
    /// Posts with a time later today that are still waiting (in the pool or in Buffer), by time.
    public var scheduledToday: [SocialDraft]
    /// Unsent posts whose time passed (need a new date, a retry or a delete), oldest first.
    public var overdue: [SocialDraft]

    public var isEmpty: Bool { scheduledToday.isEmpty && overdue.isEmpty }

    public static func make(_ drafts: [SocialDraft], now: Date, calendar: Calendar) -> TodaySocial {
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        let today = drafts.filter { d in
            guard d.status != .published, let at = d.scheduledAt else { return false }
            return at > now && at < end
        }
        let overdue = drafts.filter { SocialQueries.list(of: $0, now: now) == .overdue }
        let byTime: (SocialDraft, SocialDraft) -> Bool = { ($0.scheduledAt ?? .distantPast) < ($1.scheduledAt ?? .distantPast) }
        return TodaySocial(scheduledToday: today.sorted(by: byTime), overdue: overdue.sorted(by: byTime))
    }
}

// MARK: Shop

public struct TodayShop: Equatable, Sendable {
    public var listed: Int
    public var sold: Int
    public var soldAmount: Decimal
    /// Items listed or sold in the period, newest first.
    public var recent: [ActivityEvent]

    public var isEmpty: Bool { listed == 0 && sold == 0 }

    /// From the Shop's activity log: `created` (a new item) and `sold` events of the last `days` days.
    public static func make(_ events: [ActivityEvent], now: Date, calendar: Calendar, days: Int) -> TodayShop {
        let from = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        let recent = events
            .filter { $0.section == .shop && ($0.kind == .created || $0.kind == .sold) && $0.at >= from && $0.at <= now }
            .sorted { $0.at > $1.at }
        let sold = recent.filter { $0.kind == .sold }
        return TodayShop(listed: recent.count - sold.count, sold: sold.count,
                         soldAmount: sold.reduce(Decimal(0)) { $0 + ($1.value ?? 0) }, recent: recent)
    }
}

// MARK: Presence

public struct TodayPresenceRow: Equatable, Sendable, Identifiable {
    public let platform: PresencePlatform
    public let metric: PresencePlatform.Metric
    public let value: Double
    /// Change since the day before; nil without a snapshot to compare with.
    public let delta: Double?
    public var id: String { platform.rawValue }
}

public enum TodayPresence {
    /// Each platform's headline metric from its last good reading, with the day-over-day change.
    public static func rows(_ snapshots: [PresenceSnapshot]) -> [TodayPresenceRow] {
        PresencePlatform.allCases.compactMap { p in
            guard let latest = PresenceTrends.latestGood(snapshots, p), let head = latest.reading.headline else { return nil }
            let series = PresenceTrends.series(snapshots, p, head.metric.key)
            return TodayPresenceRow(platform: p, metric: head.metric, value: head.value,
                                    delta: PresenceTrends.delta(series, .day))
        }
    }

    public static func latestDay(_ snapshots: [PresenceSnapshot]) -> String? { snapshots.map(\.date).max() }
}

// MARK: Activity

public struct TodayActivityRow: Equatable, Sendable, Identifiable {
    public let section: AppSection
    public let today: Int
    public let yesterday: Int
    public var id: String { section.rawValue }
}

public struct TodayActivitySummary: Equatable, Sendable {
    public var rows: [TodayActivityRow]
    public var today: Int
    public var yesterday: Int
    public var isEmpty: Bool { rows.isEmpty }
}

public enum TodayActivity {
    /// Events of the last `days` days (and today) that count as actions (no imports, first syncs or bursts, see
    /// `ActivityCounting`), never the Diary's: what Today keeps in memory.
    public static func recent(_ events: [ActivityEvent], now: Date, calendar: Calendar, days: Int) -> [ActivityEvent] {
        let from = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        return ActivityCounting.countable(events).filter { $0.at >= from && TodayPrivacy.isAllowed($0.section) }
    }

    /// How many things were recorded today and yesterday, per section (Diary excluded), busiest first.
    public static func summary(_ events: [ActivityEvent], now: Date, calendar: Calendar) -> TodayActivitySummary {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86400)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today.addingTimeInterval(-86400)
        var t: [AppSection: Int] = [:], y: [AppSection: Int] = [:]
        for e in events where TodayPrivacy.isAllowed(e.section) {
            if e.at >= today && e.at < tomorrow { t[e.section, default: 0] += 1 }
            else if e.at >= yesterday && e.at < today { y[e.section, default: 0] += 1 }
        }
        let order = Dictionary(uniqueKeysWithValues: AppSection.allCases.enumerated().map { ($1, $0) })
        let rows = Set(t.keys).union(y.keys)
            .map { TodayActivityRow(section: $0, today: t[$0] ?? 0, yesterday: y[$0] ?? 0) }
            .sorted { a, b in
                if a.today != b.today { return a.today > b.today }
                if a.yesterday != b.yesterday { return a.yesterday > b.yesterday }
                return order[a.section, default: 0] < order[b.section, default: 0]
            }
        return TodayActivitySummary(rows: rows, today: t.values.reduce(0, +), yesterday: y.values.reduce(0, +))
    }
}

// MARK: Music

/// What the Music card shows, kept in a small file so Today can show it at launch without opening the music engine.
public struct TodayMusicSnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var artist: String
        public var artworkUrl: String?

        public init(_ t: Track) {
            id = t.id
            title = t.title
            artist = t.artists.joined(separator: ", ")
            artworkUrl = t.artworkUrl
        }
    }

    public struct Weekly: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var subtitle: String
        public var count: Int
        public var periodKey: String
        public var artworks: [String]

        public init(id: String, title: String, subtitle: String, count: Int, periodKey: String, artworks: [String]) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.count = count
            self.periodKey = periodKey
            self.artworks = artworks
        }

        public init(_ p: GeneratedPlaylist) {
            self.init(id: p.id, title: p.title, subtitle: p.subtitle, count: p.tracks.count, periodKey: p.periodKey,
                      artworks: Array(p.tracks.compactMap(\.artworkUrl).prefix(4)))
        }

        /// Made for this week (Weekly Discoveries change on Monday).
        public func isFresh(now: Date, calendar: Calendar) -> Bool {
            periodKey == DiscoveryPeriods.weekly(now, calendar: calendar)
        }
    }

    /// Recently played, newest first.
    public var recent: [Item]
    public var weekly: Weekly?
    public var updatedAt: Date

    public init(recent: [Item], weekly: Weekly?, updatedAt: Date) {
        self.recent = recent
        self.weekly = weekly
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool { recent.isEmpty && weekly == nil }
}
