import SwiftUI
import NowfrogCore

/// Everything the Today cards show, worked out once per render from what the sections already hold in memory (their
/// mirrors and files) plus `TodayModel`. Pure reading: no network, no disk.
@MainActor
struct TodayContent {
    let now: Date
    let agenda: TodayAgenda
    let reminders: TodayReminders
    let renewals: [UpcomingRenewal]
    let counters: [TodayCounterRow]
    let music: TodayMusicSnapshot?
    let freshWeekly: TodayMusicSnapshot.Weekly?
    let tv: TodayTV
    let moviePick: Movie?
    let watchlistCount: Int
    let watchlistSlug: String?
    let books: [Book]
    let games: [GameRecord]
    let social: TodaySocial
    let shop: TodayShop
    let presence: [TodayPresenceRow]
    let presenceDay: String?
    let rssUnread: Int
    let rssToday: Int
    let rssTop: [RSSRow]
    let activity: TodayActivitySummary
    let lastMemo: VoiceMemo?
    let memoCount: Int
    /// Pinned and recently edited notes; locked ones as "Locked note".
    let notes: [NotesToday.Row]
    let noteCount: Int
    let available: Set<TodayCard>
    let connect: [ServiceID]

    init(env: AppEnvironment, model: TodayModel, now: Date = Date()) {
        let cal = Calendar.autoupdatingCurrent
        self.now = now

        let range = TodayAgenda.range(now: now, calendar: cal)
        agenda = TodayAgenda.make(env.calendar.occurrences(from: range.from, to: range.to), now: now, calendar: cal)
        reminders = TodayReminders.make(env.reminders.reminders, now: now, calendar: cal, limit: 5)
        renewals = SubscriptionMath.upcoming(env.subscriptions.subscriptions, days: 7, today: now, calendar: cal)
        counters = TodayCounters.rows(env.counters.counters, now: now, calendar: cal, limit: 6)

        music = model.music
        freshWeekly = model.music?.weekly.flatMap { $0.isFresh(now: now, calendar: cal) ? $0 : nil }

        tv = TodayTV.make(nextUp: env.tvShows.nextUp, upcoming: env.tvShows.upcoming, now: now, calendar: cal, limit: 3)

        let catalog = env.movies.catalog
        let watchlist = catalog.watchlist.map { catalog.movies(in: $0.slug) } ?? []
        watchlistCount = watchlist.count
        watchlistSlug = catalog.watchlist?.slug
        let pick = TodayPick.index(count: watchlist.count, day: DiscoveryPeriods.daily(now, calendar: cal), salt: "movies")
        moviePick = pick.map { watchlist[$0] }

        books = Array(TodayBooks.reading(env.books.library.books).prefix(3))
        games = Array(TodayGames.playing(env.games.games).prefix(3))
        social = TodaySocial.make(model.socialDrafts, now: now, calendar: cal)
        shop = TodayShop.make(model.recentActivity, now: now, calendar: cal, days: 7)
        presence = TodayPresence.rows(env.presence.snapshots)
        presenceDay = TodayPresence.latestDay(env.presence.snapshots)
        rssUnread = env.rss.totalUnread
        rssToday = env.rss.todayUnread
        rssTop = model.rssTop
        activity = TodayActivity.summary(model.recentActivity, now: now, calendar: cal)
        // only the memos outside folders (Andrea: a memo filed in a folder stays out of Today and the widgets)
        let loose = env.voiceMemos.snapshot.memos.filter { $0.folder?.isEmpty ?? true }
        lastMemo = loose.first
        memoCount = loose.count
        notes = NotesToday.rows(env.notes.snapshot, limit: 3)
        noteCount = env.notes.snapshot.notes.count

        var cards: Set<TodayCard> = [.lifeClock]
        // nowfrog Wrapped: December, with something to show
        if env.wrapped.currentYear != nil { cards.insert(.wrapped) }
        if !agenda.isEmpty { cards.insert(.calendar) }
        if !reminders.isEmpty { cards.insert(.reminders) }
        if !renewals.isEmpty { cards.insert(.subscriptions) }
        if !counters.isEmpty { cards.insert(.counters) }
        if !(music?.recent.isEmpty ?? true) || freshWeekly != nil { cards.insert(.music) }
        if !tv.isEmpty { cards.insert(.tvShows) }
        if moviePick != nil { cards.insert(.movies) }
        if !books.isEmpty { cards.insert(.books) }
        if !games.isEmpty { cards.insert(.games) }
        if !social.isEmpty { cards.insert(.social) }
        if !shop.isEmpty { cards.insert(.shop) }
        if !presence.isEmpty { cards.insert(.presence) }
        if rssUnread > 0 { cards.insert(.rss) }
        if !activity.isEmpty { cards.insert(.activity) }
        if lastMemo != nil { cards.insert(.voiceMemos) }
        if !notes.isEmpty { cards.insert(.notes) }
        if let spent = env.timeSpent.ledger, !spent.isEmpty { cards.insert(.timeSpent) }
        available = cards

        // What the phone holds for a card, even if there is nothing for today: no "Connect" for it then.
        var withData = cards
        if !env.books.library.books.isEmpty { withData.insert(.books) }
        if !env.games.games.isEmpty { withData.insert(.games) }
        if !catalog.isEmpty { withData.insert(.movies) }
        if !env.tvShows.doc.shows.isEmpty { withData.insert(.tvShows) }
        if !model.socialDrafts.isEmpty { withData.insert(.social) }
        if !env.shop.catalog.snapshot.items.isEmpty { withData.insert(.shop) }
        if !env.presence.snapshots.isEmpty { withData.insert(.presence) }
        // Hidden cards never ask for a login.
        let hidden = model.preferences.hidden
        connect = TodayConnect.missing(loggedIn: model.loggedIn, withData: withData)
            .filter { s in TodayConnect.card(for: s).map { !hidden.contains($0) } ?? false }
    }
}
