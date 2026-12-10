import Foundation

public enum JournalFilter: Hashable, Sendable {
    case all, bookmarked, photos, audio, places
    case tag(String)
}

public struct JournalMonth: Equatable, Sendable, Identifiable {
    /// The first instant of the month.
    public let month: Date
    public let entries: [JournalEntry]
    public var id: Date { month }
}

/// Searching, filtering and arranging entries. Runs only inside the unlocked Journal, on entries already in memory.
public enum JournalQuery {
    /// Newest first; ties broken by creation time, then id, so the order never jumps.
    public static func sorted(_ entries: [JournalEntry]) -> [JournalEntry] {
        entries.sorted {
            ($0.date, $0.createdAt, $0.id.uuidString) > ($1.date, $1.createdAt, $1.id.uuidString)
        }
    }

    /// Every word of the query must appear (case- and accent-insensitive) in the title, text, tags, feelings,
    /// place or prompt. An empty query keeps everything.
    public static func search(_ entries: [JournalEntry], _ query: String) -> [JournalEntry] {
        let terms = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return entries }
        return entries.filter { e in
            let hay = fold([e.title, e.text, e.tags.joined(separator: " "), e.feelings.joined(separator: " "),
                            e.location?.name ?? "", e.prompt ?? ""].joined(separator: "\n"))
            return terms.allSatisfy { hay.contains($0) }
        }
    }

    public static func filter(_ entries: [JournalEntry], _ filter: JournalFilter) -> [JournalEntry] {
        switch filter {
        case .all: return entries
        case .bookmarked: return entries.filter(\.bookmarked)
        case .photos: return entries.filter { e in e.attachments.contains { $0.kind == .photo || $0.kind == .video } }
        case .audio: return entries.filter { e in e.attachments.contains { $0.kind == .audio } }
        case .places: return entries.filter { $0.location != nil }
        case .tag(let tag):
            let t = fold(tag)
            return entries.filter { e in e.allTags.contains { fold($0) == t } }
        }
    }

    /// Every tag in use (hashtags in the text included), alphabetically, each once (the first spelling met wins).
    public static func allTags(_ entries: [JournalEntry]) -> [String] {
        var seen: [String: String] = [:]
        for e in entries { for t in e.allTags where seen[fold(t)] == nil { seen[fold(t)] = t } }
        return seen.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Months newest first, entries newest first inside each.
    public static func byMonth(_ entries: [JournalEntry], calendar: Calendar) -> [JournalMonth] {
        let groups = Dictionary(grouping: entries) { monthStart($0.date, calendar) }
        return groups.keys.sorted(by: >).map { JournalMonth(month: $0, entries: sorted(groups[$0]!)) }
    }

    /// Day of the month → number of entries, for the month containing `date`.
    public static func days(_ entries: [JournalEntry], inMonthOf date: Date, calendar: Calendar) -> [Int: Int] {
        let month = monthStart(date, calendar)
        var out: [Int: Int] = [:]
        for e in entries where monthStart(e.date, calendar) == month {
            out[calendar.component(.day, from: e.date), default: 0] += 1
        }
        return out
    }

    public static func entries(_ entries: [JournalEntry], on day: Date, calendar: Calendar) -> [JournalEntry] {
        let start = calendar.startOfDay(for: day)
        return sorted(entries.filter { calendar.startOfDay(for: $0.date) == start })
    }

    static func monthStart(_ date: Date, _ calendar: Calendar) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}

/// The numbers on the Insights page.
public struct JournalInsights: Equatable, Sendable {
    /// Consecutive days with an entry, ending today (or yesterday, while today is still open).
    public var currentStreak = 0
    public var longestStreak = 0
    public var entriesThisYear = 0
    public var daysThisYear = 0
    public var wordsThisYear = 0
    public var totalEntries = 0
    /// Mean mood score (1…7) of the entries that have one; nil when none has.
    public var averageMood: Double?

    public init() {}

    public static func make(_ entries: [JournalEntry], now: Date, calendar: Calendar) -> JournalInsights {
        var i = JournalInsights()
        guard !entries.isEmpty else { return i }
        i.totalEntries = entries.count
        let year = calendar.component(.year, from: now)
        let thisYear = entries.filter { calendar.component(.year, from: $0.date) == year }
        i.entriesThisYear = thisYear.count
        i.wordsThisYear = thisYear.reduce(0) { $0 + $1.wordCount }
        i.daysThisYear = Set(thisYear.map { calendar.startOfDay(for: $0.date) }).count

        let days = Set(entries.map { calendar.startOfDay(for: $0.date) })
        var longest = 0
        for day in days where !days.contains(CalendarDays.previous(day, calendar)) {
            var length = 1
            var d = CalendarDays.next(day, calendar)
            while days.contains(d) { length += 1; d = CalendarDays.next(d, calendar) }
            longest = max(longest, length)
        }
        i.longestStreak = longest
        let today = calendar.startOfDay(for: now)
        var d = days.contains(today) ? today : CalendarDays.previous(today, calendar)
        while days.contains(d) { i.currentStreak += 1; d = CalendarDays.previous(d, calendar) }

        let moods = entries.compactMap(\.mood?.score)
        if !moods.isEmpty { i.averageMood = Double(moods.reduce(0, +)) / Double(moods.count) }
        return i
    }
}

/// The daily "time to write" notification. Its text is fixed: nothing from the Journal ever reaches a notification.
public enum JournalReminder {
    public static let prefix = "journal."
    public static let title = "Journal"
    public static let body = "Take a moment to write about your day."

    /// The next `days` reminders (today's only if its time is still ahead).
    public static func plan(_ settings: JournalSettings, now: Date, calendar: Calendar, days: Int = 7) -> [ScheduledNotification] {
        guard settings.reminderEnabled, days > 0 else { return [] }
        var out: [ScheduledNotification] = []
        var day = calendar.startOfDay(for: now)
        while out.count < days {
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = min(max(settings.reminderHour, 0), 23)
            parts.minute = min(max(settings.reminderMinute, 0), 59)
            if let at = calendar.date(from: parts), at > now {
                let p = calendar.dateComponents([.year, .month, .day], from: at)
                let id = String(format: "\(prefix)reminder.%04d%02d%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
                out.append(ScheduledNotification(id: id, at: at, title: title, body: body))
            }
            day = CalendarDays.next(day, calendar)
        }
        return out
    }
}

public struct JournalSuggestion: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let section: AppSection
    public let text: String
}

/// "From your day": what the other sections recorded today, offered as a starting point for an entry.
/// Data flows into the Journal only; the Diary's own sections are never read.
public enum JournalSuggestions {
    public static func make(_ events: [ActivityEvent], day: Date, calendar: Calendar, limit: Int = 12) -> [JournalSuggestion] {
        let start = calendar.startOfDay(for: day)
        // Imports and first syncs are not part of the day.
        let todays = ActivityCounting.countable(events)
            .filter { calendar.startOfDay(for: $0.at) == start && TodayPrivacy.isAllowed($0.section) && !$0.title.isEmpty }
            .sorted { $0.at < $1.at }
        var order: [String] = []
        var first: [String: ActivityEvent] = [:]
        var totals: [String: Decimal] = [:]
        for e in todays {
            guard verb(e.kind) != nil || e.kind == .counted else { continue }
            let key = "\(e.section.rawValue)|\(e.kind.rawValue)|\(e.title)"
            if first[key] == nil { order.append(key); first[key] = e }
            totals[key, default: 0] += e.value ?? 1
        }
        return order.prefix(limit).compactMap { key in
            guard let e = first[key] else { return nil }
            let text: String
            if e.kind == .counted {
                text = "\(e.title) ×\(NSDecimalNumber(decimal: totals[key] ?? 1).stringValue)"
            } else {
                text = "\(verb(e.kind)!) \(e.title)"
            }
            return JournalSuggestion(id: key, section: e.section, text: text)
        }
    }

    private static func verb(_ kind: ActivityKind) -> String? {
        switch kind {
        case .watched: return "Watched"
        case .read: return "Read"
        case .played: return "Played"
        case .listened: return "Listened to"
        case .wore: return "Wore"
        case .completed: return "Done:"
        default: return nil
        }
    }
}

/// When the Journal may show its entries. It opens only after Face ID / passcode given for this opening:
/// every time the section appears, and again after the app has been in the background.
public struct JournalLock: Equatable, Sendable {
    /// An unlock this long before the Journal appears still counts (the Diary tab's prompt just before it).
    public static let grace: TimeInterval = 10

    public private(set) var openedAt: Date?
    public private(set) var authenticatedAt: Date?

    public init() {}

    public var isUnlocked: Bool {
        guard let opened = openedAt, let auth = authenticatedAt else { return false }
        return auth >= opened.addingTimeInterval(-Self.grace)
    }

    /// The Journal appeared on screen.
    public mutating func opened(at date: Date) {
        openedAt = date
    }

    /// Face ID or the passcode succeeded.
    public mutating func authenticated(at date: Date) {
        authenticatedAt = date
    }

    /// The Journal left the screen: the next opening asks again.
    public mutating func closed() {
        openedAt = nil
        authenticatedAt = nil
    }

    /// The app went to the background: locked, even if the Journal is still the screen showing.
    public mutating func backgrounded() {
        authenticatedAt = nil
    }
}
