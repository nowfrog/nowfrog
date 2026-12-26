import Foundation

/// When a widget's content changes by itself, with no new snapshot: midnight, an event starting or ending, an
/// episode coming out, a timed reminder becoming overdue.
public enum WidgetTimeline {
    /// The start of the day after the one containing `date`.
    public static func nextMidnight(after date: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
    }

    /// The entry dates from `now`, sorted and unique: `now` first, then every midnight up to the end of the days the
    /// snapshot covers and every known change before it. At most `limit` (WidgetKit keeps timelines short): the
    /// midnights are always kept, the changes the limit leaves out are `Plan.reloadAt`.
    public static func entryDates(_ s: WidgetSnapshot, now: Date, calendar: Calendar, limit: Int = 40) -> [Date] {
        plan(s, now: now, calendar: calendar, limit: limit).dates
    }

    /// A timeline's dates and when to ask for the next one.
    public struct Plan: Equatable, Sendable {
        public var dates: [Date]
        /// The first change the limit left out: the timeline should be asked for again then. Nil: every change is in.
        public var reloadAt: Date?
        /// `now` is past the days the snapshot knows: only the app can bring the next ones.
        public var beyondCoverage: Bool
    }

    /// Every midnight after `now` up to and including `end`.
    public static func midnights(after now: Date, through end: Date, calendar: Calendar, max: Int = 14) -> [Date] {
        var out: [Date] = []
        var d = nextMidnight(after: now, calendar: calendar)
        while d <= end && out.count < max {
            out.append(d)
            d = nextMidnight(after: d, calendar: calendar)
        }
        return out
    }

    /// The moments the snapshot's content changes by itself: events starting and ending, episodes coming out,
    /// timed reminders becoming overdue.
    public static func changes(_ s: WidgetSnapshot) -> [Date] {
        var dates: [Date] = []
        for e in s.events {
            dates.append(e.start)
            dates.append(e.end)
        }
        if let l = s.later { dates.append(l.start) }
        for item in s.tv + s.upcomingTV {
            if let a = item.airs { dates.append(a) }
        }
        for r in s.reminders where r.hasTime {
            if let d = r.due { dates.append(d) }
        }
        return dates
    }

    public static func plan(_ s: WidgetSnapshot, now: Date, calendar: Calendar, limit: Int = 40, extra: [Date] = []) -> Plan {
        let end = s.coverageEnd(calendar: calendar)
        let required = midnights(after: now, through: end, calendar: calendar)
        return capped(now: now, required: required, optional: changes(s) + extra, until: end, limit: limit,
                      beyondCoverage: now >= end)
    }

    /// `now`, then `required` and `optional` after `now` (up to `until`), sorted and unique (whole seconds), at most
    /// `limit`: every required date that fits first, then the earliest optional ones. The first optional date left
    /// out is `reloadAt`.
    public static func capped(now: Date, required: [Date], optional: [Date], until: Date, limit: Int,
                              beyondCoverage: Bool = false) -> Plan {
        func key(_ d: Date) -> Double { d.timeIntervalSince1970.rounded() }
        let nowKey = key(now)
        let req = Set(required.map(key).filter { $0 > nowKey && $0 <= key(until) })
        let opt = Set(optional.map(key).filter { $0 > nowKey && $0 <= key(until) }).subtracting(req).sorted()
        let room = max(0, max(1, limit) - 1)
        let keptRequired = Array(req.sorted().prefix(room))
        let roomLeft = max(0, room - keptRequired.count)
        let keptOptional = Array(opt.prefix(roomLeft))
        let dropped = opt.dropFirst(roomLeft).first
        let all = (keptRequired + keptOptional).sorted().map { Date(timeIntervalSince1970: $0) }
        return Plan(dates: [now] + all, reloadAt: dropped.map { Date(timeIntervalSince1970: $0) },
                    beyondCoverage: beyondCoverage)
    }
}

/// What a widget shows at one moment of a snapshot's timeline (`WidgetTimeline.entryDates`), with the reminders
/// already checked off in the widget left out.
public struct WidgetMoment: Equatable, Sendable {
    public enum Next: Equatable, Sendable {
        case event(WidgetEvent)
        case reminder(WidgetReminder)
        case episode(WidgetItem)

        public var title: String {
            switch self {
            case .event(let e): return e.title
            case .reminder(let r): return r.title
            case .episode(let i): return i.title
            }
        }

        /// When it happens, if it has a time.
        public var date: Date? {
            switch self {
            case .event(let e): return e.isAllDay ? nil : e.start
            case .reminder(let r): return r.hasTime ? r.due : nil
            case .episode(let i): return i.airs
            }
        }

        public var link: String {
            switch self {
            case .event(let e): return e.link
            case .reminder(let r): return r.link
            case .episode(let i): return i.link
            }
        }
    }

    public private(set) var date: Date
    /// Today's events not over at `date` (all-day first, as the calendar orders them).
    public private(set) var agenda: [WidgetEvent]
    /// The first timed event starting at `date` or later (today or tomorrow), else the next one after that.
    public private(set) var nextEvent: WidgetEvent?
    /// Due today or overdue, soonest first.
    public private(set) var dueReminders: [WidgetReminder]
    /// Without a date, flagged first.
    public private(set) var undatedReminders: [WidgetReminder]
    public private(set) var overdueCount: Int
    /// Episodes; one whose time has come shows as out (`airs` nil).
    public private(set) var tv: [WidgetItem]
    public private(set) var movie: WidgetItem?
    public private(set) var books: [WidgetItem]
    public private(set) var games: [WidgetItem]
    public private(set) var music: WidgetMusic?
    /// Renewals not yet passed.
    public private(set) var renewals: [WidgetRenewal]
    public private(set) var rssUnread: Int
    public private(set) var socialPending: Int
    /// Tomorrow's events (all-day first), for the Agenda and Focus widgets.
    public private(set) var tomorrow: [WidgetEvent]
    /// Open reminders due tomorrow (the snapshot carries them through the end of tomorrow).
    public private(set) var tomorrowReminders: [WidgetReminder] = []
    public private(set) var counters: [WidgetCounter]
    public private(set) var rssHeadlines: [WidgetHeadline]
    public private(set) var socialQueued: Int
    /// The soonest queued post still ahead of `date`.
    public private(set) var socialNext: Date?
    public private(set) var shop: WidgetShop?
    public private(set) var presence: [WidgetMetric]
    public private(set) var memos: WidgetMemos?
    public private(set) var notes: [WidgetNote]
    public private(set) var activity: WidgetActivity?
    /// `date` is past the days the snapshot covers (`WidgetSnapshot.coverageEnd`): the app has not run for a week
    /// (two days for a version 1 file), so the dated parts are no longer known.
    public private(set) var isStale: Bool

    /// The open reminders a list shows: due (overdue included), then undated.
    public var openReminders: [WidgetReminder] { dueReminders + undatedReminders }

    public var dueCount: Int { dueReminders.count }
    /// Rows the agenda list could show: today's events and the open reminders (due, then undated).
    public var agendaCount: Int { agenda.count + dueReminders.count + undatedReminders.count }

    public init(_ s: WidgetSnapshot, at date: Date, calendar: Calendar, completed: Set<UUID> = []) {
        self.date = date
        let day = calendar.startOfDay(for: date)
        agenda = s.events.filter { e in
            e.isOn(day, calendar: calendar) && (e.isAllDay || e.end > date || (e.start == e.end && e.start >= date))
        }
        nextEvent = s.events.first { !$0.isAllDay && $0.start >= date } ?? s.later.flatMap { $0.start >= date ? $0 : nil }
        let open = s.reminders.filter { !completed.contains($0.id) }
        dueReminders = open.filter { $0.isDue(by: date, calendar: calendar) }
        undatedReminders = open.filter { $0.due == nil }
        overdueCount = dueReminders.filter { $0.isOverdue(at: date, calendar: calendar) }.count
        tv = WidgetMoment.episodes(s, at: date, calendar: calendar)
        movie = s.movie
        books = s.books
        games = s.games
        music = s.music
        renewals = s.renewals.filter { $0.date >= day }
        rssUnread = s.rssUnread
        socialPending = s.socialPending
        let nextDay = WidgetTimeline.nextMidnight(after: date, calendar: calendar)
        tomorrow = s.events.filter { $0.isOn(nextDay, calendar: calendar) && ($0.isAllDay || $0.start >= nextDay) }
        let dayAfter = WidgetTimeline.nextMidnight(after: nextDay, calendar: calendar)
        tomorrowReminders = open.filter { r in r.due.map { $0 >= nextDay && $0 < dayAfter } ?? false }
        // Counted on the snapshot's day: they start again from 0 at midnight.
        let sameDay = calendar.isDate(date, inSameDayAs: s.generatedAt)
        counters = sameDay ? s.counters : s.counters.map { c in
            var out = c
            out.today = 0
            return out
        }
        rssHeadlines = s.rssHeadlines
        socialQueued = s.socialQueued
        socialNext = s.socialNext.flatMap { $0 > date ? $0 : nil }
        shop = s.shop
        presence = s.presence
        memos = s.memos
        notes = s.notes
        activity = WidgetMoment.activity(s, at: date, calendar: calendar)
        isStale = date >= s.coverageEnd(calendar: calendar)
    }

    /// The episodes at `date`: the coming days' ones airing that day first (by time), then the snapshot's own
    /// (airing today, then Next Up); one per show, at most `WidgetSnapshotBuilder.maxCovers`. One whose time has
    /// come shows as out (`airs` nil).
    static func episodes(_ s: WidgetSnapshot, at date: Date, calendar: Calendar) -> [WidgetItem] {
        let airingThatDay = s.upcomingTV.filter { i in i.released.map { calendar.isDate($0, inSameDayAs: date) } ?? false }
        guard !airingThatDay.isEmpty else {
            return s.tv.map { item in
                var i = item
                if let a = i.airs, a <= date { i.airs = nil }
                return i
            }
        }
        var shows = Set<String>()
        var out: [WidgetItem] = []
        for item in airingThatDay + s.tv {
            let show = item.id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? item.id
            guard shows.insert(show).inserted else { continue }
            var i = item
            if let a = i.airs, a <= date { i.airs = nil }
            out.append(i)
            if out.count >= WidgetSnapshotBuilder.maxCovers { break }
        }
        return out
    }

    /// Today's and yesterday's counts as of `date`: the next day today's become yesterday's; later, nothing.
    static func activity(_ s: WidgetSnapshot, at date: Date, calendar: Calendar) -> WidgetActivity? {
        guard let a = s.activity else { return nil }
        if calendar.isDate(date, inSameDayAs: s.generatedAt) { return a }
        let snapshotDay = calendar.startOfDay(for: s.generatedAt)
        if calendar.isDate(date, inSameDayAs: WidgetTimeline.nextMidnight(after: snapshotDay, calendar: calendar)) {
            return WidgetActivity(today: 0, yesterday: a.today, top: [])
        }
        return nil
    }

    /// Only the parts the widget's configuration keeps.
    public func showing(_ sections: WidgetSections) -> WidgetMoment {
        var m = self
        if !sections.agenda {
            m.agenda = []
            m.nextEvent = nil
        }
        if !sections.reminders {
            m.dueReminders = []
            m.undatedReminders = []
            m.tomorrowReminders = []
            m.overdueCount = 0
        }
        if !sections.watch {
            m.tv = []
            m.movie = nil
        }
        if !sections.read { m.books = [] }
        if !sections.play { m.games = [] }
        if !sections.listen { m.music = nil }
        if !sections.agenda { m.tomorrow = [] }
        if !sections.footer {
            m.renewals = []
            m.rssUnread = 0
            m.socialPending = 0
        }
        return m
    }

    /// The hero: the next episode, else today's film, else the book being read, else the game.
    public var hero: WidgetItem? { tv.first ?? movie ?? books.first ?? games.first }

    /// One cover per kind for a row: next episode, film, book, game (then more episodes, books, games to fill).
    public func coverRow(_ count: Int) -> [WidgetItem] {
        var row = [tv.first, movie, books.first, games.first].compactMap { $0 }
        for extra in tv.dropFirst() + books.dropFirst() + games.dropFirst() where row.count < count {
            row.append(extra)
        }
        return Array(row.prefix(max(0, count)))
    }

    /// What comes next, for "Next: …": the soonest timed thing still to come today (event, reminder, episode),
    /// else the first reminder due, else the next episode, else the next event on a later day.
    public func next(calendar: Calendar) -> Next? {
        var timed: [(Date, Next)] = []
        if let e = nextEvent, e.start >= date, calendar.isDate(e.start, inSameDayAs: date) {
            timed.append((e.start, .event(e)))
        }
        if let r = dueReminders.first(where: { $0.hasTime && ($0.due ?? .distantPast) >= date }), let d = r.due {
            timed.append((d, .reminder(r)))
        }
        if let ep = tv.first(where: { $0.airs != nil }), let a = ep.airs { timed.append((a, .episode(ep))) }
        if let soonest = timed.min(by: { $0.0 < $1.0 }) { return soonest.1 }
        if let r = dueReminders.first { return .reminder(r) }
        if let ep = tv.first { return .episode(ep) }
        if let e = nextEvent { return .event(e) }
        return nil
    }
}

/// Which parts a widget shows (its configuration in the widget's edit sheet). All on by default.
public struct WidgetSections: Codable, Equatable, Hashable, Sendable {
    public var agenda: Bool
    public var reminders: Bool
    /// TV next up and the film pick.
    public var watch: Bool
    public var read: Bool
    public var play: Bool
    public var listen: Bool
    /// RSS unread, renewals, Social posts.
    public var footer: Bool

    public init(agenda: Bool = true, reminders: Bool = true, watch: Bool = true, read: Bool = true, play: Bool = true,
                listen: Bool = true, footer: Bool = true) {
        self.agenda = agenda
        self.reminders = reminders
        self.watch = watch
        self.read = read
        self.play = play
        self.listen = listen
        self.footer = footer
    }

    public static let all = WidgetSections()
}

// MARK: - Reminder check-off queue

/// One reminder checked off in a widget, waiting for the app to apply it to the Reminders files.
public struct WidgetCompletion: Codable, Equatable, Sendable {
    public var id: UUID
    public var at: Date

    public init(id: UUID, at: Date) {
        self.id = id
        self.at = at
    }
}

/// Reminders live in the app's own Documents (not shared with extensions), so a widget never writes them: it drops
/// one small file per check-off in the App Group (`Widgets/Completions/`), and the app applies them through the
/// ReminderStore when it next runs (it also listens for a Darwin notification while it is alive). One file per
/// check-off means the widget and the app never write the same file: no lost updates, no locking.
public struct WidgetCompletionQueue: Sendable {
    public static let folder = "Completions"
    /// Posted by the widget after a check-off (CFNotificationCenterGetDarwinNotifyCenter).
    public static let darwinNotification = "com.nowfrog.app.widget.completion"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    @discardableResult
    public func enqueue(_ id: UUID, at: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ms = Int64((at.timeIntervalSince1970 * 1000).rounded())
        let url = directory.appendingPathComponent("\(ms)-\(id.uuidString).json")
        let completion = WidgetCompletion(id: id, at: at)
        try WidgetSnapshot.encoder().encode(completion).write(to: url, options: WidgetFileProtection.data)
        return url
    }

    /// Waiting check-offs, oldest first. Unreadable files are skipped (and left for `remove`).
    public func pending() -> [(url: URL, completion: WidgetCompletion)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = WidgetSnapshot.decoder()
        return names.filter { $0.hasSuffix(".json") }.sorted().compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let c = try? decoder.decode(WidgetCompletion.self, from: data) else {
                return nil
            }
            return (url, c)
        }
    }

    public func pendingIDs() -> Set<UUID> { Set(pending().map(\.completion.id)) }

    public func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Files nobody can read (a damaged write): removed so they do not pile up.
    public func removeUnreadable() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = WidgetSnapshot.decoder()
        for name in names where name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            if (try? Data(contentsOf: url)).flatMap({ try? decoder.decode(WidgetCompletion.self, from: $0) }) == nil {
                remove(url)
            }
        }
    }
}
