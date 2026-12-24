import Foundation

// The Home and Lock Screen widgets' copy of Today. The app writes it (compact JSON plus small cover JPEGs) into the
// App Group container whenever Today changes and when it goes to the background; the widget extension only reads it
// (and queues reminder check-offs, `WidgetCompletionQueue`). Nothing here touches the network or the sections' stores.
//
// Privacy (hard rules): no Diary (Journal, ExploreIT, SmileAI), no Photos, no Finance amounts or links, no notes at
// all (so never a locked one), and subscription renewals carry only a name and a date. `WidgetPrivacy` enforces the
// link rules again on everything the builder produces and on everything the widget reads.

/// What the widgets show, as of `generatedAt`. Small on purpose: a widget has a few MB of memory.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    /// The file in the App Group's `Widgets` folder.
    public static let fileName = "snapshot.json"

    public var version: Int
    public var generatedAt: Date
    /// Today's and tomorrow's events not over when the snapshot was made, in calendar order (all-day first per day):
    /// enough for the widget to roll over at midnight on its own.
    public var events: [WidgetEvent]
    /// The first event after `events` (later than tomorrow), for "Next: …" on a quiet day.
    public var later: WidgetEvent?
    /// Not completed and due before the end of tomorrow, soonest first; then undated ones (flagged first).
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

    public init(version: Int = WidgetSnapshot.currentVersion, generatedAt: Date, events: [WidgetEvent] = [],
                later: WidgetEvent? = nil, reminders: [WidgetReminder] = [], tv: [WidgetItem] = [],
                movie: WidgetItem? = nil, books: [WidgetItem] = [], games: [WidgetItem] = [], music: WidgetMusic? = nil,
                renewals: [WidgetRenewal] = [], rssUnread: Int = 0, socialPending: Int = 0, counters: [WidgetCounter] = []) {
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
        tv + [movie].compactMap { $0 } + books + games + (music?.items ?? [])
    }

    // MARK: Coding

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

    /// A snapshot from a newer, unknown format or a damaged file reads as nil (the widget then shows its empty state).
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
        out.movie = s.movie.flatMap { $0.kind == .movie && allowed($0.link, .movies) ? $0 : nil }
        out.books = s.books.filter { $0.kind == .book && allowed($0.link, .books) }
        out.games = s.games.filter { $0.kind == .game && allowed($0.link, .games) }
        if var m = s.music {
            m.items = m.items.filter { ($0.kind == .track || $0.kind == .playlist) && allowed($0.link, .music) }
            out.music = allowed(m.link, .music) ? m : nil
        }
        out.renewals = s.renewals.filter { allowed($0.link, .subscriptions) }
        out.counters = s.counters.filter { allowed($0.link, .counters) }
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
