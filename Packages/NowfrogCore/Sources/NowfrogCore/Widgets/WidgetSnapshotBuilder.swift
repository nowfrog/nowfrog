import Foundation

/// Where a cover comes from; the app turns each into a small JPEG with the section's own image cache.
public enum WidgetImageSource: Equatable, Hashable, Sendable {
    /// A plain https picture (TV posters, music artwork).
    case url(String)
    /// A TMDB path (`MovieImages`).
    case moviePoster(String)
    case movieBackdrop(String)
    /// The book's cover through the Books cover cache (server covers need the BookFrog session).
    case book(id: String)
    /// The game's cover through the Games image loader (IGDB or the HalfFrog asset).
    case game(id: String)
}

/// One picture the snapshot refers to: the file name it should have and where to get it.
public struct WidgetImageJob: Equatable, Hashable, Sendable {
    public let name: String
    public let source: WidgetImageSource
    public let backdrop: Bool
}

/// Builds the widgets' snapshot from what Today already worked out (`TodayContent` in the app) plus the raw
/// reminders, occurrences and upcoming episodes (the widget carries the week ahead, to roll over at every midnight by
/// itself while the app does not run). Pure.
public enum WidgetSnapshotBuilder {
    public struct Input: Sendable {
        public var now: Date
        /// Occurrences of the visible calendars from today on (as `TodayAgenda.range` gives), in calendar order.
        public var occurrences: [EventOccurrence]
        /// Calendar id → "#RRGGBB".
        public var calendarColors: [UUID: String]
        public var reminders: [Reminder]
        public var renewals: [UpcomingRenewal]
        public var tv: TodayTV
        /// The TV schedule's upcoming episodes (`TVSchedule.UpcomingItem`): the ones of the coming days go in
        /// `upcomingTV`.
        public var upcoming: [TVSchedule.UpcomingItem]
        public var moviePick: Movie?
        /// The list the pick comes from (the film link's context).
        public var moviePickList: String?
        public var books: [Book]
        public var games: [GameRecord]
        public var music: TodayMusicSnapshot?
        /// The Weekly Discoveries of `music` are this week's.
        public var weeklyIsFresh: Bool
        public var rssUnread: Int
        public var social: TodaySocial
        public var counters: [TodayCounterRow]
        /// Today's top RSS articles (`TodayModel.rssTop`).
        public var rssTop: [Headline]
        /// Every Social draft Today holds (the queue count and the next time come from them).
        public var socialDrafts: [SocialDraft]
        public var shop: TodayShop?
        public var presence: [TodayPresenceRow]
        public var lastMemo: VoiceMemo?
        public var memoCount: Int
        /// Today's Notes card rows (pinned first; locked ones are dropped here).
        public var notes: [NotesToday.Row]
        public var activity: TodayActivitySummary?
        /// The Today cards switched off: a hidden Voice Memos or Notes card keeps them off the widgets too.
        public var hiddenCards: Set<TodayCard>

        public struct Headline: Equatable, Sendable {
            public var id: String
            public var title: String
            public var feed: String

            public init(id: String, title: String, feed: String) {
                self.id = id
                self.title = title
                self.feed = feed
            }
        }

        public init(now: Date, occurrences: [EventOccurrence] = [], calendarColors: [UUID: String] = [:],
                    reminders: [Reminder] = [], renewals: [UpcomingRenewal] = [],
                    tv: TodayTV? = nil, upcoming: [TVSchedule.UpcomingItem] = [], moviePick: Movie? = nil,
                    moviePickList: String? = nil, books: [Book] = [], games: [GameRecord] = [],
                    music: TodayMusicSnapshot? = nil, weeklyIsFresh: Bool = false, rssUnread: Int = 0,
                    social: TodaySocial? = nil, counters: [TodayCounterRow] = [], rssTop: [Headline] = [],
                    socialDrafts: [SocialDraft] = [], shop: TodayShop? = nil, presence: [TodayPresenceRow] = [],
                    lastMemo: VoiceMemo? = nil, memoCount: Int = 0, notes: [NotesToday.Row] = [],
                    activity: TodayActivitySummary? = nil, hiddenCards: Set<TodayCard> = []) {
            self.now = now
            self.occurrences = occurrences
            self.calendarColors = calendarColors
            self.reminders = reminders
            self.renewals = renewals
            self.tv = tv ?? TodayTV(airingToday: [], nextUp: [])
            self.upcoming = upcoming
            self.moviePick = moviePick
            self.moviePickList = moviePickList
            self.books = books
            self.games = games
            self.music = music
            self.weeklyIsFresh = weeklyIsFresh
            self.rssUnread = rssUnread
            self.social = social ?? TodaySocial(scheduledToday: [], overdue: [])
            self.counters = counters
            self.rssTop = rssTop
            self.socialDrafts = socialDrafts
            self.shop = shop
            self.presence = presence
            self.lastMemo = lastMemo
            self.memoCount = memoCount
            self.notes = notes
            self.activity = activity
            self.hiddenCards = hiddenCards
        }
    }

    /// Limits: a widget shows a handful of each per day; the file stays a few tens of KB for the whole week.
    public static let maxEvents = 80
    /// Dated reminders (the week's, overdue included) and, after them, undated ones.
    public static let maxDatedReminders = 40
    public static let maxReminders = 12
    public static let maxUpcomingTV = 12
    public static let maxCovers = 4
    public static let maxCounters = 6
    public static let maxHeadlines = 3
    public static let maxNotes = 3

    public static let musicLink = OpenLinkText.section(.music)

    public static func build(_ input: Input, calendar: Calendar) -> (snapshot: WidgetSnapshot, images: [WidgetImageJob]) {
        let now = input.now
        var jobs: [WidgetImageJob] = []
        func image(_ kind: WidgetItem.Kind, _ id: String, _ source: WidgetImageSource?, backdrop: Bool = false) -> String? {
            guard let source else { return nil }
            let name = WidgetImages.name(kind: kind, id: id, source: "\(source)", backdrop: backdrop)
            jobs.append(WidgetImageJob(name: name, source: source, backdrop: backdrop))
            return name
        }

        // Calendar: the week (today and the next six days), not over; then the first thing after.
        let today = calendar.startOfDay(for: now)
        let tomorrow = WidgetTimeline.nextMidnight(after: now, calendar: calendar)
        let coversUntil = WidgetSnapshotBuilder.coverageEnd(now: now, calendar: calendar)
        func event(_ o: EventOccurrence) -> WidgetEvent {
            WidgetEvent(id: "\(o.event.id.uuidString)@\(Int64(o.start.timeIntervalSince1970))",
                        title: o.event.title.isEmpty ? "Untitled" : o.event.title,
                        start: o.start, end: o.end, isAllDay: o.isAllDay,
                        colorHex: input.calendarColors[o.event.calendarId],
                        link: ItemRoute.event(o.event.id, start: o.start).string)
        }
        let window = input.occurrences.filter { o in
            o.start < coversUntil && (o.isAllDay ? o.end > today : (o.end > now || (o.start == o.end && o.start >= now)))
        }
        let events = Array(window.prefix(maxEvents)).map(event)
        let later = input.occurrences.first { $0.start >= coversUntil }.map(event)

        // Reminders: due within the week (overdue included), then undated (flagged first).
        let dated = input.reminders
            .filter { !$0.isCompleted && ($0.due.map { $0.date < coversUntil } ?? false) }
            .enumerated()
            .sorted { a, b in
                let da = a.element.due!.date, db = b.element.due!.date
                return da != db ? da < db : a.offset < b.offset
            }
            .map(\.element)
        let undated = ReminderQueries.undated(input.reminders)
        let reminders = (Array(dated.prefix(maxDatedReminders)) + Array(undated.prefix(maxReminders))).map { r in
            WidgetReminder(id: r.id, title: r.title.isEmpty ? "New Reminder" : r.title, due: r.due?.date,
                           hasTime: r.due?.hasTime ?? false, flagged: r.flagged, link: ItemRoute.reminder(r.id).string)
        }

        // TV: airing today (with the time when still to come), then Next Up.
        var tv: [WidgetItem] = []
        for a in input.tv.airingToday {
            tv.append(episode(a.show, a.episode, airs: a.aired ? nil : a.date, released: a.date, image: image))
        }
        for n in input.tv.nextUp {
            tv.append(episode(n.show, n.episode, airs: nil, released: nil, image: image))
        }
        tv = Array(tv.prefix(maxCovers))

        // The coming days' episodes: on its day each one shows as airing today (the widget works it out).
        var upcomingTV: [WidgetItem] = []
        var seenEpisodes = Set<String>()
        for u in input.upcoming.sorted(by: { $0.date < $1.date }) where u.date >= tomorrow && u.date < coversUntil {
            let item = episode(u.show, u.episode, airs: u.episode.airstamp == nil ? nil : u.date, released: u.date,
                               image: image)
            guard seenEpisodes.insert(item.id).inserted else { continue }
            upcomingTV.append(item)
            if upcomingTV.count >= maxUpcomingTV { break }
        }

        let movie = input.moviePick.map { m in
            WidgetItem(id: String(m.id), kind: .movie, title: m.title, subtitle: m.year ?? "",
                       image: image(.movie, String(m.id), m.posterPath.flatMap { $0.isEmpty ? nil : WidgetImageSource.moviePoster($0) }),
                       backdrop: image(.movie, String(m.id), m.backdropPath.flatMap { $0.isEmpty ? nil : WidgetImageSource.movieBackdrop($0) },
                                       backdrop: true),
                       link: ItemRoute.movie(m.id, list: input.moviePickList).string)
        }

        // A book or game without any cover keeps the title placeholder; the cover's own name is in the file name, so
        // a new cover gets a new file.
        let books = input.books.prefix(maxCovers).map { b in
            let hasCover = !b.cover.isEmpty || !b.coverUrl.isEmpty
            return WidgetItem(id: b.id, kind: .book, title: b.title, subtitle: b.firstAuthor,
                              progress: b.progress.map { min(1, max(0, $0)) },
                              image: image(.book, b.id + "|" + b.cover + "|" + b.coverUrl, hasCover ? WidgetImageSource.book(id: b.id) : nil),
                              link: ItemRoute.book(b.id).string)
        }

        let games = input.games.prefix(maxCovers).map { g in
            let sources = GameCover.sources(g)
            return WidgetItem(id: g.id, kind: .game, title: g.title, subtitle: g.platform,
                              image: image(.game, g.id + "|" + "\(sources)", sources.isEmpty ? nil : WidgetImageSource.game(id: g.id)),
                              link: ItemRoute.game(g.id).string)
        }

        var music: WidgetMusic?
        if let m = input.music {
            if input.weeklyIsFresh, let w = m.weekly {
                let items = w.artworks.prefix(maxCovers).enumerated().map { pair in
                    WidgetItem(id: "\(w.id)#\(pair.offset)", kind: .playlist, title: w.title, subtitle: w.subtitle,
                               image: image(.playlist, "\(w.id)#\(pair.offset)", .url(pair.element)), link: musicLink)
                }
                music = WidgetMusic(title: w.title, subtitle: w.count == 1 ? "1 song" : "\(w.count) songs", isWeekly: true,
                                    items: items, link: musicLink)
            } else if !m.recent.isEmpty {
                let items = m.recent.prefix(maxCovers).map { t in
                    WidgetItem(id: t.id, kind: .track, title: t.title, subtitle: t.artist,
                               image: image(.track, t.id, t.artworkUrl.flatMap { $0.isEmpty ? nil : WidgetImageSource.url($0) }), link: musicLink)
                }
                music = WidgetMusic(title: "Recently played", subtitle: m.recent[0].title + " · " + m.recent[0].artist,
                                    isWeekly: false, items: items, link: musicLink)
            }
        }

        let renewals = input.renewals.prefix(6).map { r in
            WidgetRenewal(id: r.subscription.id, name: r.subscription.name, date: r.date,
                          link: ItemRoute.subscription(r.subscription.id).string)
        }

        let counters = input.counters.prefix(maxCounters).map { c in
            WidgetCounter(id: c.id, name: c.name, symbol: c.symbol, colorHex: c.colorHex, today: c.today, goal: c.goal,
                          link: ItemRoute.counter(c.id).string)
        }

        let headlines = input.rssTop.prefix(maxHeadlines).map { h in
            WidgetHeadline(id: h.id, title: h.title.isEmpty ? "Untitled" : h.title, feed: h.feed,
                           link: ItemRoute.rssArticle(h.id).string)
        }

        // Social: what the Queue lists as Upcoming, and the soonest time still ahead.
        let queued = input.socialDrafts.filter { SocialQueries.list(of: $0, now: now) == .upcoming }
        let socialNext = queued.compactMap(\.scheduledAt).filter { $0 > now }.min()

        // Shop: counts only (TodayShop also has the amount sold: never copied).
        let shop = input.shop.flatMap { $0.isEmpty ? nil : WidgetShop(listed: $0.listed, sold: $0.sold) }

        let presence = input.presence.map { r in
            WidgetMetric(id: r.platform.rawValue, platform: r.platform.name, label: r.metric.label, value: r.value,
                         delta: r.delta, link: ItemRoute.presence(r.platform.rawValue).string)
        }

        // Voice memos and notes only while Today shows their cards; never a locked note, not even its title.
        var memos: WidgetMemos?
        if !input.hiddenCards.contains(.voiceMemos), let m = input.lastMemo {
            memos = WidgetMemos(count: max(1, input.memoCount), lastTitle: m.title.isEmpty ? "New Recording" : m.title,
                                lastDate: m.recordedAt, link: ItemRoute.voiceMemo(m.id).string)
        }
        let notes = input.hiddenCards.contains(.notes) ? [] : input.notes
            .filter { $0.pinned && !$0.locked }
            .prefix(maxNotes)
            .map { WidgetNote(id: $0.id, title: $0.title.isEmpty ? "New Note" : $0.title, link: ItemRoute.note($0.id).string) }

        var activity: WidgetActivity?
        if let a = input.activity, !a.isEmpty {
            let top = a.rows.filter { $0.today > 0 && !WidgetPrivacy.excluded.contains($0.section) }.prefix(3)
                .map { WidgetActivity.Row(section: $0.section.rawValue, today: $0.today) }
            activity = WidgetActivity(today: a.today, yesterday: a.yesterday, top: Array(top))
        }

        let snapshot = WidgetSnapshot(generatedAt: now, events: events, later: later, reminders: reminders, tv: tv,
                                      movie: movie, books: Array(books), games: Array(games), music: music,
                                      renewals: Array(renewals), rssUnread: max(0, input.rssUnread),
                                      socialPending: input.social.scheduledToday.count + input.social.overdue.count,
                                      counters: Array(counters), rssHeadlines: Array(headlines),
                                      socialQueued: queued.count, socialNext: socialNext, shop: shop, presence: presence,
                                      memos: memos, notes: Array(notes), activity: activity, coversUntil: coversUntil,
                                      upcomingTV: upcomingTV)
        let clean = WidgetPrivacy.sanitized(snapshot)
        let used = clean.imageNames
        var seen = Set<String>()
        let neededJobs = jobs.filter { used.contains($0.name) && seen.insert($0.name).inserted }
        return (clean, neededJobs)
    }

    /// The end of the covered days: the midnight `WidgetSnapshot.days` days after the start of `now`'s day.
    public static func coverageEnd(now: Date, calendar: Calendar) -> Date {
        var end = calendar.startOfDay(for: now)
        for _ in 0..<WidgetSnapshot.days { end = WidgetTimeline.nextMidnight(after: end, calendar: calendar) }
        return end
    }

    private static func episode(_ show: ShowSnapshot, _ e: Episode, airs: Date?, released: Date?,
                                image: (WidgetItem.Kind, String, WidgetImageSource?, Bool) -> String?) -> WidgetItem {
        let code = e.key.code
        let poster = show.image?.best.map(WidgetImageSource.url)
        // the episode's still is wide: the best hero; else the show's large poster
        let still = e.image.flatMap { $0.isEmpty ? nil : WidgetImageSource.url($0) }
        let large = still ?? show.image?.large.map(WidgetImageSource.url)
        return WidgetItem(id: show.id.key + "|" + e.key.key, kind: .episode, title: show.name,
                          subtitle: e.name.isEmpty ? code : code + " · " + e.name, airs: airs,
                          image: image(.episode, show.id.key, poster, false),
                          backdrop: image(.episode, show.id.key + "|" + e.key.key, large, true),
                          link: ItemRoute.tvShow(show.id.key).string, season: e.key.season, episodeNumber: e.key.number,
                          episodeName: e.name.isEmpty ? nil : e.name, released: released)
    }
}

/// `nowfrog://open/<section>` for a whole section (what `OpenLink.section` parses).
public enum OpenLinkText {
    public static func section(_ s: AppSection) -> String { "\(ItemRoute.scheme)://\(ItemRoute.host)/\(s.rawValue)" }
}
