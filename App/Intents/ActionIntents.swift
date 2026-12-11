import AppIntents
import Foundation
import NowfrogCore

// MARK: TV Shows

@MainActor
enum TVIntentWork {
    struct Found {
        let show: ShowSnapshot
        let episodes: [Episode]
        let watched: Set<EpisodeKey>
        let next: Episode?
        let left: Int
        let upcoming: Episode?
    }

    static func next(_ key: String, env: AppEnvironment) async throws -> Found {
        let id = ShowID(key: key)
        let doc = await IntentReads.tv(env)
        guard let show = doc.show(id) else { throw NowfrogIntentError("That show isn't in TV Shows.") }
        var episodes = env.tvShows.episodes(for: id)
        if episodes.isEmpty { episodes = await env.tvShows.library.loadEpisodes(id, force: false).episodes }
        let watched = doc.watchedSet(id)
        let now = Date()
        let cal = NowfrogAnswers.calendar
        let next = TVSchedule.nextToWatch(episodes, watched: watched, source: id.source, now: now, calendar: cal)
        let left = TVSchedule.leftAfterNext(episodes, watched: watched, source: id.source, now: now, calendar: cal)
        let upcoming = TVSchedule.nextAiring(episodes, source: id.source, now: now, calendar: cal)
        return Found(show: show, episodes: episodes, watched: watched, next: next, left: left, upcoming: upcoming)
    }

    nonisolated static func info(_ e: Episode) -> AssistantSpeech.EpisodeInfo {
        AssistantSpeech.EpisodeInfo(season: e.season, number: e.number, name: e.name,
                                    airDate: TVSchedule.airDate(e, calendar: NowfrogAnswers.calendar))
    }
}

/// "Mark the next episode of Severance watched" (or a given season and episode).
struct MarkEpisodeWatchedIntent: AppIntent {
    static var title: LocalizedStringResource { "Mark Episode Watched" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription {
        IntentDescription("Marks the next episode of a show as watched, or the season and episode you give.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Show")
    var show: ShowEntity

    @Parameter(title: "Season", description: "Leave empty for the next episode to watch.")
    var season: Int?

    @Parameter(title: "Episode", description: "Leave empty for the next episode to watch.")
    var episode: Int?

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary {
        Summary("Mark \(\.$show) watched") {
            \.$season
            \.$episode
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await env.readyForIntents()
        let found = try await TVIntentWork.next(show.id, env: env)
        let target: Episode?
        if let season, let episode {
            target = found.episodes.first { $0.season == season && $0.number == episode }
        } else {
            target = found.next
        }
        guard let target else {
            throw NowfrogIntentError(season == nil ? "You're up to date with \(found.show.name)." : "\(found.show.name) has no such episode.")
        }
        try await env.tvShows.library.markWatched(found.show, episode: target)
        env.tvShows.requestSync()
        var watched = found.watched
        watched.insert(target.key)
        let aired = TVSchedule.aired(found.episodes, source: found.show.id.source, now: Date(), calendar: NowfrogAnswers.calendar)
        let left = aired.filter { !watched.contains($0.key) }.count
        return .result(dialog: "\(AssistantSpeech.episodeMarked(show: found.show.name, season: target.season, number: target.number, nextLeft: left))")
    }
}

// MARK: Watchlist (films and shows)

enum WatchlistKind: String, AppEnum {
    case film, show

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Kind" }
    static var caseDisplayRepresentations: [WatchlistKind: DisplayRepresentation] {
        [.film: DisplayRepresentation(title: "Film", synonyms: ["movie"]),
         .show: DisplayRepresentation(title: "Show", synonyms: ["TV show", "series"])]
    }
}

/// "Add a film to my watchlist": searches TMDB (films) or TVMaze and the anime sources (shows), asks to confirm the match.
struct AddToWatchlistIntent: AppIntent {
    static var title: LocalizedStringResource { "Add to Watchlist" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription {
        IntentDescription("Finds a film (NowMovies) or a show (TV Shows) by its title and adds it to your watchlist after you confirm.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Kind", default: .film)
    var kind: WatchlistKind

    @Parameter(title: "Title", requestValueDialog: "What's it called?")
    var name: String

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Add the \(\.$kind) \(\.$name) to the watchlist") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await env.readyForIntents()
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw NowfrogIntentError("Say a title.") }
        switch kind {
        case .film: return .result(dialog: "\(try await addFilm(query))")
        case .show: return .result(dialog: "\(try await addShow(query))")
        }
    }

    @MainActor
    private func addFilm(_ query: String) async throws -> String {
        let results: [MovieSearchResult]
        do {
            results = try await env.movies.searchTMDB(query)
        } catch {
            throw NowfrogIntentError("NowMovies can't search right now: \(AppEnvironment.describe(error))")
        }
        guard let pick = AssistantMatch.best(query, results, name: \.title) ?? results.first else {
            throw NowfrogIntentError("Nothing on TMDB for “\(query)”.")
        }
        let year = pick.year ?? IntentReads.year(pick.releaseDate)
        let label = year.isEmpty ? pick.title : "\(pick.title) (\(year))"
        try await requestConfirmation(result: .result(dialog: "Add \(label) to your NowMovies watchlist?"), confirmationActionName: .add)
        let movie = try await env.movies.preview(pick.id)
        let catalog = await IntentReads.movies(env)
        let slug = catalog.watchlist?.slug ?? "watchlist"
        try await env.movies.store.add(movie, to: slug, rating: nil, date: env.movies.today())
        Task { await env.sync(.nowmovies) }
        return "Added \(label) to your watchlist."
    }

    @MainActor
    private func addShow(_ query: String) async throws -> String {
        let results = await env.tvShows.metadata.search(query)
        guard let pick = AssistantMatch.best(query, results, name: \.name) ?? results.first else {
            throw NowfrogIntentError("No show called “\(query)” found.")
        }
        let label = pick.year.isEmpty ? pick.name : "\(pick.name) (\(pick.year))"
        try await requestConfirmation(result: .result(dialog: "Add \(label) to your TV Shows watchlist?"), confirmationActionName: .add)
        let show = try await env.tvShows.fetchShow(pick.id)
        try await env.tvShows.library.add(show, toList: "Watchlist")
        env.tvShows.requestSync()
        return "Added \(label) to your watchlist."
    }
}

// MARK: Films

/// "Rate Dune 8".
struct RateMovieIntent: AppIntent {
    static var title: LocalizedStringResource { "Rate Film" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Gives a film in your NowMovies lists a rating from 0 to 10.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Film")
    var movie: MovieEntity

    @Parameter(title: "Rating", description: "0 to 10, halves allowed (7.5).")
    var rating: Double

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Rate \(\.$movie) \(\.$rating)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard rating.isFinite, (0...10).contains(rating) else { throw NowfrogIntentError("Give a rating from 0 to 10.") }
        await env.readyForIntents()
        let text = MovieRating.text(rating)
        try await env.movies.store.perform(.setRating(id: movie.id, rating: text))
        Task { await env.sync(.nowmovies) }
        return .result(dialog: "Rated \(movie.title) \(text) out of 10.")
    }
}

// MARK: Books

/// "I'm on page 120 of Dune".
struct UpdateBookProgressIntent: AppIntent {
    static var title: LocalizedStringResource { "Update Reading Progress" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Sets the page you're on in a book.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Book")
    var book: BookEntity

    @Parameter(title: "Page", requestValueDialog: "Which page are you on?")
    var page: Int

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$book) to page \(\.$page)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard page >= 0 else { throw NowfrogIntentError("Give a page number.") }
        await env.readyForIntents()
        _ = await IntentReads.books(env)
        try await env.books.store.setProgress(book.id, page: page)
        env.books.requestSync()
        let pages = env.books.book(book.id)?.pageCount ?? book.pages
        return .result(dialog: "\(AssistantSpeech.bookProgress(title: book.title, page: page, pages: pages))")
    }
}

/// "I finished Dune".
struct MarkBookFinishedIntent: AppIntent {
    static var title: LocalizedStringResource { "Mark Book Finished" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Marks a book as read, with today as the date you finished it.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Book")
    var book: BookEntity

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Mark \(\.$book) finished") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await env.readyForIntents()
        _ = await IntentReads.books(env)
        try await env.books.store.setStatus(book.id, .read)
        env.books.requestSync()
        return .result(dialog: "Marked \(book.title) as read.")
    }
}

// MARK: Reminders

/// "Remind me to … in nowfrog".
struct AddReminderIntent: AppIntent {
    static var title: LocalizedStringResource { "Add Reminder" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Adds a reminder to nowfrog's Reminders, with an optional date and time.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Title", requestValueDialog: "What should I remind you about?")
    var text: String

    @Parameter(title: "Due")
    var due: Date?

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary {
        Summary("Remind me to \(\.$text)") { \.$due }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw NowfrogIntentError("Say what to be reminded about.") }
        await env.readyForIntents()
        let store = LifeStores.shared.reminders
        let list = try await store.defaultListID()
        _ = try await store.add(title: title, to: list, due: due.map { DueDate(date: $0, hasTime: true) })
        env.reminders.scheduleNotifications()
        guard let due else { return .result(dialog: "Added “\(title)” to Reminders.") }
        let cal = NowfrogAnswers.calendar
        let when = AssistantFormat.onDay(due, now: Date(), calendar: cal) + " at " + AssistantFormat.time(due, calendar: cal)
        return .result(dialog: "Added “\(title)”, due \(when).")
    }
}

// MARK: Finance

enum TransactionKindChoice: String, AppEnum {
    case expense, income

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Kind" }
    static var caseDisplayRepresentations: [TransactionKindChoice: DisplayRepresentation] {
        [.expense: DisplayRepresentation(title: "Expense", synonyms: ["payment", "spending"]),
         .income: DisplayRepresentation(title: "Income", synonyms: ["earning"])]
    }

    var core: AssistantTransactionKind { self == .expense ? .expense : .income }
}

/// "Log an expense in nowfrog": unlocked phone only; the answer repeats the amount only with the Finance setting on.
struct LogTransactionIntent: AppIntent {
    static var title: LocalizedStringResource { "Log Expense or Income" }
    static var description: IntentDescription {
        IntentDescription("Adds an expense or an income to a Finance account (the Apple Pay account, or the first one, when you don't pick one).")
    }
    static var openAppWhenRun: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Kind", default: .expense)
    var kind: TransactionKindChoice

    @Parameter(title: "Amount", requestValueDialog: "How much?")
    var amount: Double

    @Parameter(title: "Account")
    var account: FinanceAccountEntity?

    @Parameter(title: "Payee")
    var payee: String?

    @Parameter(title: "Category")
    var category: String?

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$kind) of \(\.$amount)") {
            \.$account
            \.$payee
            \.$category
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard amount.isFinite, amount > 0 else { throw NowfrogIntentError("Give an amount above zero.") }
        let store = env.finance.store
        let snapshot = await store.snapshot()
        let open = snapshot.file.accounts.filter { !$0.archived }
        guard let target = account.flatMap({ a in open.first { $0.id == a.id } })
                ?? snapshot.file.settings.applePayAccount.flatMap({ id in open.first { $0.id == id } })
                ?? open.first else {
            throw NowfrogIntentError("Add an account in Finance first.")
        }
        let value = Decimal(string: String(format: "%.2f", amount)) ?? Decimal(amount)
        let categories = snapshot.file.categories.filter { $0.income == (kind == .income) }
        let pickedCategory = category.flatMap { c in AssistantMatch.best(c, categories, name: \.name)?.name } ?? ""
        let draft = FinanceTransaction(accountId: target.id, date: Date(), amount: kind == .expense ? -value : value,
                                       payee: payee?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", category: pickedCategory)
        _ = try await store.addTransaction(draft)
        let text = AssistantSpeech.transactionLogged(kind: kind.core, amount: value, currency: target.currency, account: target.name,
                                                     payee: draft.payee, amounts: snapshot.file.settings.assistantAmounts)
        return .result(dialog: "\(text)")
    }
}

// MARK: Music

/// "Play Road Trip in nowfrog": plays a Music playlist without opening the app.
struct PlayPlaylistIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play Playlist" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Plays one of your nowfrog Music playlists.") }

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let music = await env.ensureMusic(), let id = Int64(playlist.id) else {
            throw NowfrogIntentError("Music isn't ready. Open nowfrog › Music once.")
        }
        let tracks = try await music.library.playlistTracks(id)
        guard !tracks.isEmpty else { throw NowfrogIntentError("\(playlist.name) is empty.") }
        music.play(tracks, at: 0, context: PlayContext(type: .playlist, id: playlist.id, title: playlist.name))
        return .result()
    }
}

/// "Play a song in nowfrog": a song from your Music library (saved songs and liked ones) by its title or artist.
struct PlaySongIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play Song" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Plays a song from your nowfrog Music library by title or artist.") }

    @Parameter(title: "Song", requestValueDialog: "Which song?")
    var song: String

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$song)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let music = await env.ensureMusic() else { throw NowfrogIntentError("Music isn't ready. Open nowfrog › Music once.") }
        var seen = Set<String>()
        let pool = ((try? await music.library.librarySongs()) ?? []) + ((try? await music.library.likedTracks()) ?? [])
        let unique = pool.filter { seen.insert($0.id).inserted }
        let matches = AssistantMatch.rank(song, unique) { "\($0.title) \($0.artists.joined(separator: " "))" }
        guard let first = matches.first else { throw NowfrogIntentError("No song like “\(song)” in your Music library.") }
        music.play(Array(matches.prefix(50)), at: 0, context: PlayContext(type: .search, title: song))
        return .result(dialog: "Playing \(first.title)\(first.artists.isEmpty ? "" : " by " + first.artists.joined(separator: ", ")).")
    }
}

// MARK: Opening things

/// "Open … in nowfrog": any item found by the global search (the Diary and Finance never appear).
struct OpenNowfrogItemIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Item" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Opens a book, film, show, game, Shop item, article, voice memo… in nowfrog.") }
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "Item")
    var item: NowfrogItemEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$item)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let route = AssistantRoutes.route(searchID: item.searchID) {
            IntentRouter.shared.open(route)
        } else if let section = AssistantRoutes.section(searchID: item.searchID) {
            IntentRouter.shared.open(section)
        }
        return .result()
    }
}

struct OpenBookIntent: OpenIntent {
    static var title: LocalizedStringResource { "Open Book" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Book") var target: BookEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentRouter.shared.open(.book(target.id))
        return .result()
    }
}

struct OpenMovieIntent: OpenIntent {
    static var title: LocalizedStringResource { "Open Film" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Film") var target: MovieEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentRouter.shared.open(.movie(target.id, list: nil))
        return .result()
    }
}

struct OpenShowIntent: OpenIntent {
    static var title: LocalizedStringResource { "Open Show" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Show") var target: ShowEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentRouter.shared.open(.tvShow(target.id))
        return .result()
    }
}

enum NowfrogSectionChoice: String, AppEnum {
    case books, movies, tvShows, games, shop, wardrobe, social, presence, rss, reminders, calendar, finance, subscriptions
    case voiceMemos, counters, notes, saved

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Section" }
    static var caseDisplayRepresentations: [NowfrogSectionChoice: DisplayRepresentation] {
        [.books: "Books", .movies: DisplayRepresentation(title: "Films", synonyms: ["Movies", "NowMovies"]),
         .tvShows: "TV Shows", .games: "Games", .shop: DisplayRepresentation(title: "Shop", synonyms: ["FrogShop"]),
         .wardrobe: "Wardrobe", .social: DisplayRepresentation(title: "Queue", synonyms: ["Social", "Buffer"]),
         .presence: "Presence", .rss: DisplayRepresentation(title: "RSS", synonyms: ["News", "Feeds"]),
         .reminders: "Reminders", .calendar: "Calendar", .finance: "Finance", .subscriptions: "Subscriptions",
         .voiceMemos: "Voice Memos", .counters: "Counters", .notes: "Notes",
         .saved: DisplayRepresentation(title: "Saved", synonyms: ["Read Later", "Pocket"])]
    }

    var section: AppSection { AppSection(rawValue: rawValue) ?? .books }
}

/// "Open Books in nowfrog". Finance opens behind its own screen; the Diary is not offered.
struct OpenSectionIntent: AppIntent {
    static var title: LocalizedStringResource { "Open Section" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "Section")
    var section: NowfrogSectionChoice

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$section)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        // Finance is a normal section in the app (not the Diary): only its data stays out of Siri and Spotlight.
        IntentRouter.shared.target = .section(section.section)
        return .result()
    }
}

// MARK: Social

/// "Take a Presence snapshot": the Worker measures every profile now.
struct TakePresenceSnapshotIntent: AppIntent {
    static var title: LocalizedStringResource { "Take Presence Snapshot" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Measures your YouTube, Instagram, Scholar… numbers now instead of at the daily run.") }
    static var openAppWhenRun: Bool { false }

    @Dependency private var env: AppEnvironment

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await env.presence.reload()
        await env.presence.takeSnapshotNow()
        return .result(dialog: "\(env.presence.banner ?? "Snapshot taken.")")
    }
}

/// "Add an RSS feed": a site or feed address; nowfrog finds the feed.
struct AddRSSFeedIntent: AppIntent {
    static var title: LocalizedStringResource { "Add RSS Feed" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Subscribes to a feed in nowfrog's RSS, by its address or the site's.") }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Address", requestValueDialog: "What's the address?")
    var address: String

    @Parameter(title: "Folder")
    var folder: String?

    @Dependency private var env: AppEnvironment

    static var parameterSummary: some ParameterSummary {
        Summary("Add the feed \(\.$address)") { \.$folder }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        await env.readyForIntents()
        let feed: RSSFeed
        do {
            feed = try await env.rss.addFeed(address.trimmingCharacters(in: .whitespacesAndNewlines), folder: folder)
        } catch {
            throw NowfrogIntentError("Couldn't add that feed: \(AppEnvironment.describe(error))")
        }
        return .result(dialog: "Subscribed to \(feed.title).")
    }
}
