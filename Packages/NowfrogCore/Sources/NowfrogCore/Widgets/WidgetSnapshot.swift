import Foundation

// The Home and Lock Screen widgets' copy of Today. The app writes it (compact JSON plus small cover JPEGs) into the
// App Group container whenever Today changes and when it goes to the background; the widget extension only reads it
// (and queues reminder check-offs, `WidgetCompletionQueue`). Nothing here touches the network or the sections' stores.
//
// Privacy (hard rules): no Diary (Journal, ExploreIT, SmileAI), no Photos, no Finance amounts or links, never a locked
// note (only the titles of pinned, unlocked notes, and only while Today shows its Notes card; the same for Voice
// Memos), and no money at all: subscription renewals carry only a name and a date, the Shop only counts.
// `WidgetPrivacy` enforces the link rules again on everything the builder produces and on everything the widget reads.

/// What the widgets show, as of `generatedAt`. Small on purpose: a widget has a few MB of memory.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// 2: a week of dated data (`coversUntil`, `upcomingTV`). Version 1 files still read (they cover two days).
    public static let currentVersion = 2
    /// How many days, today included, the dated parts (events, reminders, episodes) cover.
    public static let days = 7
    /// The file in the App Group's `Widgets` folder.
    public static let fileName = "snapshot.json"

    public var version: Int
    public var generatedAt: Date
    /// The events of the next `days` days (today included) not over when the snapshot was made, in calendar order
    /// (all-day first per day): enough for the widget to roll over at each midnight on its own for a week.
    public var events: [WidgetEvent]
    /// The first event after `events` (after the covered days), for "Next: …" on a quiet day.
    public var later: WidgetEvent?
    /// Not completed and due before `coversUntil` (overdue included), soonest first; then undated ones (flagged first).
    public var reminders: [WidgetReminder]
    /// Episodes airing today first (by time), then the rest of Next Up.
    public var tv: [WidgetItem]
    /// Today's pick from the watchlist.
    public var movie: WidgetItem?
    /// Books being read, with progress.
    public var books: [WidgetItem]
    /// Games being played.
    public var games: [WidgetItem]
    public var music: WidgetMusic?
    /// Renewals in the next week: name and date only.
    public var renewals: [WidgetRenewal]
    public var rssUnread: Int
    /// Social posts still to go out today plus the missed ones.
    public var socialPending: Int
    public var counters: [WidgetCounter]

    // The "Everything" page's extras. Absent in snapshots written before they existed (read as empty).

    /// The latest RSS headlines (Today's top articles), at most three.
    public var rssHeadlines: [WidgetHeadline]
    /// Social posts still waiting to go out (the Queue's Upcoming list) and the soonest scheduled time.
    public var socialQueued: Int
    public var socialNext: Date?
    /// The Shop's last seven days: items listed and sold. Counts only, never an amount.
    public var shop: WidgetShop?
    /// Each platform's headline metric from its last good reading.
    public var presence: [WidgetMetric]
    /// How many voice memos and the latest one's title (only while Today shows the Voice Memos card).
    public var memos: WidgetMemos?
    /// Pinned notes' titles, never a locked note (only while Today shows the Notes card).
    public var notes: [WidgetNote]
    /// Things recorded today and yesterday (the Diary never counts).
    public var activity: WidgetActivity?

    // Version 2: the week ahead. Absent in version 1 files.

    /// The end (exclusive, a midnight) of the days the dated parts cover. Nil in a version 1 file: the end of the
    /// day after `generatedAt` (`coverageEnd`).
    public var coversUntil: Date?
    /// Episodes airing after today and before `coversUntil`, soonest first (`released` and `airs` are the air time):
    /// on their day the widget shows them as airing today.
    public var upcomingTV: [WidgetItem]

    public init(version: Int = WidgetSnapshot.currentVersion, generatedAt: Date, events: [WidgetEvent] = [],
                later: WidgetEvent? = nil, reminders: [WidgetReminder] = [], tv: [WidgetItem] = [],
                movie: WidgetItem? = nil, books: [WidgetItem] = [], games: [WidgetItem] = [], music: WidgetMusic? = nil,
                renewals: [WidgetRenewal] = [], rssUnread: Int = 0, socialPending: Int = 0, counters: [WidgetCounter] = [],
                rssHeadlines: [WidgetHeadline] = [], socialQueued: Int = 0, socialNext: Date? = nil,
                shop: WidgetShop? = nil, presence: [WidgetMetric] = [], memos: WidgetMemos? = nil,
                notes: [WidgetNote] = [], activity: WidgetActivity? = nil, coversUntil: Date? = nil,
                upcomingTV: [WidgetItem] = []) {
        self.version = version
        self.generatedAt = generatedAt
        self.events = events
        self.later = later
        self.reminders = reminders
        self.tv = tv
        self.movie = movie
        self.books = books
        self.games = games
        self.music = music
        self.renewals = renewals
        self.rssUnread = rssUnread
        self.socialPending = socialPending
        self.counters = counters
        self.rssHeadlines = rssHeadlines
        self.socialQueued = socialQueued
        self.socialNext = socialNext
        self.shop = shop
        self.presence = presence
        self.memos = memos
        self.notes = notes
        self.activity = activity
        self.coversUntil = coversUntil
        self.upcomingTV = upcomingTV
    }

    /// Where the dated parts stop being known: `coversUntil`, else (a version 1 file) the end of the day after
    /// `generatedAt`.
    public func coverageEnd(calendar: Calendar) -> Date {
        if let coversUntil { return coversUntil }
        return WidgetTimeline.nextMidnight(after: WidgetTimeline.nextMidnight(after: generatedAt, calendar: calendar),
                                           calendar: calendar)
    }

    /// Anything at all to show. A snapshot without content written over one with content is suspicious (the app's
    /// sections had not loaded yet): the widget keeps the good one (`WidgetFallback`), the app does not write it.
    public var hasContent: Bool {
        !events.isEmpty || later != nil || !reminders.isEmpty || !tv.isEmpty || movie != nil || !books.isEmpty
            || !games.isEmpty || music != nil || !renewals.isEmpty || !counters.isEmpty || !rssHeadlines.isEmpty
            || !presence.isEmpty || memos != nil || !notes.isEmpty || !upcomingTV.isEmpty || rssUnread > 0
            || socialQueued > 0 || shop != nil || activity != nil
    }

    /// Shown in the widget gallery and before the app first runs.
    public static func empty(_ now: Date) -> WidgetSnapshot { WidgetSnapshot(generatedAt: now) }

    /// Every image file the snapshot refers to (the app deletes the others).
    public var imageNames: Set<String> {
        var out = Set<String>()
        for item in allItems {
            if let i = item.image { out.insert(i) }
            if let b = item.backdrop { out.insert(b) }
        }
        return out
    }

    /// Every cover item, music included.
    public var allItems: [WidgetItem] {
        tv + upcomingTV + [movie].compactMap { $0 } + books + games + (music?.items ?? [])
    }

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case version, generatedAt, events, later, reminders, tv, movie, books, games, music, renewals, rssUnread
        case socialPending, counters, rssHeadlines, socialQueued, socialNext, shop, presence, memos, notes, activity
        case coversUntil, upcomingTV
    }

    /// Tolerant of the fields later versions added: a missing one reads as empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        events = try c.decodeIfPresent([WidgetEvent].self, forKey: .events) ?? []
        later = try c.decodeIfPresent(WidgetEvent.self, forKey: .later)
        reminders = try c.decodeIfPresent([WidgetReminder].self, forKey: .reminders) ?? []
        tv = try c.decodeIfPresent([WidgetItem].self, forKey: .tv) ?? []
        movie = try c.decodeIfPresent(WidgetItem.self, forKey: .movie)
        books = try c.decodeIfPresent([WidgetItem].self, forKey: .books) ?? []
        games = try c.decodeIfPresent([WidgetItem].self, forKey: .games) ?? []
        music = try c.decodeIfPresent(WidgetMusic.self, forKey: .music)
        renewals = try c.decodeIfPresent([WidgetRenewal].self, forKey: .renewals) ?? []
        rssUnread = try c.decodeIfPresent(Int.self, forKey: .rssUnread) ?? 0
        socialPending = try c.decodeIfPresent(Int.self, forKey: .socialPending) ?? 0
        counters = try c.decodeIfPresent([WidgetCounter].self, forKey: .counters) ?? []
        rssHeadlines = try c.decodeIfPresent([WidgetHeadline].self, forKey: .rssHeadlines) ?? []
        socialQueued = try c.decodeIfPresent(Int.self, forKey: .socialQueued) ?? 0
        socialNext = try c.decodeIfPresent(Date.self, forKey: .socialNext)
        shop = try c.decodeIfPresent(WidgetShop.self, forKey: .shop)
        presence = try c.decodeIfPresent([WidgetMetric].self, forKey: .presence) ?? []
        memos = try c.decodeIfPresent(WidgetMemos.self, forKey: .memos)
        notes = try c.decodeIfPresent([WidgetNote].self, forKey: .notes) ?? []
        activity = try c.decodeIfPresent(WidgetActivity.self, forKey: .activity)
        coversUntil = try c.decodeIfPresent(Date.self, forKey: .coversUntil)
        upcomingTV = try c.decodeIfPresent([WidgetItem].self, forKey: .upcomingTV) ?? []
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }

    public func encoded() throws -> Data { try Self.encoder().encode(self) }

    /// A snapshot from a newer, unknown format or a damaged file reads as nil (the widget then falls back to its own
    /// copy of the last good one, `WidgetFallback`).
    public static func decode(_ data: Data) -> WidgetSnapshot? {
        guard let s = try? decoder().decode(WidgetSnapshot.self, from: data), s.version <= currentVersion else { return nil }
        return WidgetPrivacy.sanitized(s)
    }
}

public struct WidgetEvent: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The occurrence: series id and start.
    public var id: String
    public var title: String
    public var start: Date
    /// Exclusive; equal to `start` for a zero-length event.
    public var end: Date
    public var isAllDay: Bool
    /// "#RRGGBB" of its calendar.
    public var colorHex: String?
    /// `nowfrog://open/calendar/<id>?ctx=<start>`
    public var link: String

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool, colorHex: String?, link: String) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.colorHex = colorHex
        self.link = link
    }

    /// Covers part of the day starting at `day`.
    public func isOn(_ day: Date, calendar: Calendar) -> Bool {
        let end = WidgetTimeline.nextMidnight(after: day, calendar: calendar)
        return start < end && (self.end > day || (start == self.end && start >= day))
    }
}

public struct WidgetReminder: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var due: Date?
    public var hasTime: Bool
    public var flagged: Bool
    /// `nowfrog://open/reminders/<id>`
    public var link: String

    public init(id: UUID, title: String, due: Date?, hasTime: Bool, flagged: Bool, link: String) {
        self.id = id
        self.title = title
        self.due = due
        self.hasTime = hasTime
        self.flagged = flagged
        self.link = link
    }

    /// Due before the end of the day of `now` (overdue included).
    public func isDue(by now: Date, calendar: Calendar) -> Bool {
        guard let due else { return false }
        return due < WidgetTimeline.nextMidnight(after: now, calendar: calendar)
    }

    /// As the Reminders section says it: a timed one is late after its time, a dated one after its day.
    public func isOverdue(at now: Date, calendar: Calendar) -> Bool {
        guard let due else { return false }
        return hasTime ? due < now : calendar.startOfDay(for: due) < calendar.startOfDay(for: now)
    }
}

/// One cover: an episode, a film, a book, a game, a track or a playlist.
public struct WidgetItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case episode, movie, book, game, track, playlist
    }

    public var id: String
    public var kind: Kind
    public var title: String
    /// Episode code and name, the film's year, the author, the platform, the artist.
    public var subtitle: String
    /// Reading progress 0…1.
    public var progress: Double?
    /// An episode's air time (today's) or nil for one already out.
    public var airs: Date?
    /// The cover's file name in the App Group's `Widgets/Images` folder.
    public var image: String?
    /// A wide picture for the hero (a film's backdrop, a show's large poster).
    public var backdrop: String?
    public var link: String
    /// An episode's season and number, and its name as the guide gives it (often just "13" or "Episode 13"):
    /// `WidgetWording` decides what is worth showing. Absent in snapshots written before they existed.
    public var season: Int?
    public var episodeNumber: Int?
    public var episodeName: String?
    /// When an episode airing today comes out (kept after it is out, unlike `airs`): "New" for the rest of that day.
    public var released: Date?

    public init(id: String, kind: Kind, title: String, subtitle: String = "", progress: Double? = nil, airs: Date? = nil,
                image: String? = nil, backdrop: String? = nil, link: String, season: Int? = nil,
                episodeNumber: Int? = nil, episodeName: String? = nil, released: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.airs = airs
        self.image = image
        self.backdrop = backdrop
        self.link = link
        self.season = season
        self.episodeNumber = episodeNumber
        self.episodeName = episodeName
        self.released = released
    }
}

public struct WidgetMusic: Codable, Equatable, Sendable {
    /// This week's Weekly Discoveries ("Weekly Discoveries · 30 songs"), else "Recently played".
    public var title: String
    public var subtitle: String
    public var isWeekly: Bool
    /// Up to four covers.
    public var items: [WidgetItem]
    public var link: String

    public init(title: String, subtitle: String, isWeekly: Bool, items: [WidgetItem], link: String) {
        self.title = title
        self.subtitle = subtitle
        self.isWeekly = isWeekly
        self.items = items
        self.link = link
    }
}

/// A renewal in the next week. No amount and no currency, by design.
public struct WidgetRenewal: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var date: Date
    public var link: String

    public init(id: UUID, name: String, date: Date, link: String) {
        self.id = id
        self.name = name
        self.date = date
        self.link = link
    }
}

public struct WidgetCounter: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var symbol: String
    public var colorHex: String
    public var today: Int
    public var goal: Int?
    public var link: String

    public init(id: UUID, name: String, symbol: String, colorHex: String, today: Int, goal: Int?, link: String) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.colorHex = colorHex
        self.today = today
        self.goal = goal
        self.link = link
    }
}

/// An RSS article: its title and feed, opening the article.
public struct WidgetHeadline: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var feed: String
    /// `nowfrog://open/rss/<id>`
    public var link: String

    public init(id: String, title: String, feed: String, link: String) {
        self.id = id
        self.title = title
        self.feed = feed
        self.link = link
    }
}

/// The Shop's week in counts. There is deliberately no amount, price or currency.
public struct WidgetShop: Codable, Equatable, Hashable, Sendable {
    public var listed: Int
    public var sold: Int

    public init(listed: Int, sold: Int) {
        self.listed = listed
        self.sold = sold
    }

    public var isEmpty: Bool { listed <= 0 && sold <= 0 }
}

/// A Presence platform's headline metric: "YouTube · 1.2K subscribers (+12)".
public struct WidgetMetric: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The platform's raw value.
    public var id: String
    public var platform: String
    public var label: String
    public var value: Double
    /// Change since the day before.
    public var delta: Double?
    /// `nowfrog://open/presence/<platform>`
    public var link: String

    public init(id: String, platform: String, label: String, value: Double, delta: Double?, link: String) {
        self.id = id
        self.platform = platform
        self.label = label
        self.value = value
        self.delta = delta
        self.link = link
    }
}

/// Voice Memos: how many and the latest one's title (no audio, no transcript).
public struct WidgetMemos: Codable, Equatable, Hashable, Sendable {
    public var count: Int
    public var lastTitle: String
    public var lastDate: Date
    /// The latest memo: `nowfrog://open/voiceMemos/<id>`
    public var link: String

    public init(count: Int, lastTitle: String, lastDate: Date, link: String) {
        self.count = count
        self.lastTitle = lastTitle
        self.lastDate = lastDate
        self.link = link
    }
}

/// A pinned note's title (never a locked note: the builder leaves those out entirely).
public struct WidgetNote: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    /// `nowfrog://open/notes/<id>`
    public var link: String

    public init(id: UUID, title: String, link: String) {
        self.id = id
        self.title = title
        self.link = link
    }
}

/// Today's and yesterday's recorded actions, and the busiest sections today.
public struct WidgetActivity: Codable, Equatable, Hashable, Sendable {
    public struct Row: Codable, Equatable, Hashable, Sendable {
        /// The section's raw value.
        public var section: String
        public var today: Int

        public init(section: String, today: Int) {
            self.section = section
            self.today = today
        }
    }

    public var today: Int
    public var yesterday: Int
    /// At most three, busiest first, only sections with something today.
    public var top: [Row]

    public init(today: Int, yesterday: Int, top: [Row]) {
        self.today = today
        self.yesterday = yesterday
        self.top = top
    }
}

// MARK: - Privacy

public enum WidgetPrivacy {
    /// Sections that never reach a widget: the Diary, Photos and Finance.
    public static let excluded: Set<AppSection> = TodayPrivacy.excluded.union([.finance])

    /// A link the widget may carry: a `nowfrog://open/…` link to an allowed section (anything else is dropped).
    public static func isAllowed(link: String) -> Bool {
        guard let parsed = OpenLink(string: link) else { return false }
        switch parsed {
        case .item(let route): return !excluded.contains(route.section)
        case .section(let section): return !excluded.contains(section)
        }
    }

    /// The snapshot with every entry whose link is not allowed removed, and the item kinds checked against their
    /// sections (a book row must link to Books, and so on).
    public static func sanitized(_ s: WidgetSnapshot) -> WidgetSnapshot {
        var out = s
        out.events = s.events.filter { allowed($0.link, .calendar) }
        out.later = s.later.flatMap { allowed($0.link, .calendar) ? $0 : nil }
        out.reminders = s.reminders.filter { allowed($0.link, .reminders) }
        out.tv = s.tv.filter { $0.kind == .episode && allowed($0.link, .tvShows) }
        out.upcomingTV = s.upcomingTV.filter { $0.kind == .episode && allowed($0.link, .tvShows) }
        out.movie = s.movie.flatMap { $0.kind == .movie && allowed($0.link, .movies) ? $0 : nil }
        out.books = s.books.filter { $0.kind == .book && allowed($0.link, .books) }
        out.games = s.games.filter { $0.kind == .game && allowed($0.link, .games) }
        if var m = s.music {
            m.items = m.items.filter { ($0.kind == .track || $0.kind == .playlist) && allowed($0.link, .music) }
            out.music = allowed(m.link, .music) ? m : nil
        }
        out.renewals = s.renewals.filter { allowed($0.link, .subscriptions) }
        out.counters = s.counters.filter { allowed($0.link, .counters) }
        out.rssHeadlines = s.rssHeadlines.filter { allowed($0.link, .rss) }
        out.presence = s.presence.filter { allowed($0.link, .presence) }
        out.memos = s.memos.flatMap { allowed($0.link, .voiceMemos) ? $0 : nil }
        out.notes = s.notes.filter { allowed($0.link, .notes) }
        if var a = s.activity {
            a.top = a.top.filter { AppSection(rawValue: $0.section).map { !excluded.contains($0) } ?? false }
            out.activity = a
        }
        out.rssUnread = max(0, s.rssUnread)
        out.socialQueued = max(0, s.socialQueued)
        return out
    }

    private static func allowed(_ link: String, _ section: AppSection) -> Bool {
        guard isAllowed(link: link), let parsed = OpenLink(string: link) else { return false }
        switch parsed {
        case .item(let route): return route.section == section
        case .section(let s): return s == section
        }
    }
}

// MARK: - Images

public enum WidgetImages {
    /// The folder in the App Group container.
    public static let folder = "Images"
    /// Long side of a cover, in pixels: sharp on a 3× systemLarge row, a few tens of KB as JPEG.
    public static let coverPixels = 360
    /// Long side of a hero/backdrop picture.
    public static let backdropPixels = 900

    /// A stable, short, file-system-safe name for an item's picture: "<kind>-<hash>[-b].jpg".
    public static func name(kind: WidgetItem.Kind, id: String, source: String, backdrop: Bool = false) -> String {
        "\(kind.rawValue)-\(fnv(id + "|" + source))\(backdrop ? "-b" : "").jpg"
    }

    static func fnv(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return String(h, radix: 16)
    }

    /// Files in the folder that the snapshot no longer uses.
    public static func stale(existing: [String], snapshot: WidgetSnapshot) -> [String] {
        let keep = snapshot.imageNames
        return existing.filter { $0.hasSuffix(".jpg") && !keep.contains($0) }
    }
}
