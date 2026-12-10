import AppIntents
import CoreSpotlight
import Foundation
import NowfrogCore

// The things Siri can name: books, films, shows, playlists, Finance accounts and any searchable item. Counters
// (`CounterEntity`) and Buffer channels (`SocialChannelEntity`) live with their sections. Books, films and shows are
// also in Spotlight (`IndexedEntity`, indexed by `NowfrogSpotlight`). Nothing from the Diary, ever.

// MARK: Books

struct BookEntity: IndexedEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Book", numericFormat: "\(placeholder: .int) books")
    }
    static var defaultQuery: BookEntityQuery { BookEntityQuery() }

    let id: String
    @Property(title: "Title") var title: String
    @Property(title: "Author") var author: String
    @Property(title: "Page") var page: Int
    @Property(title: "Pages") var pages: Int
    @Property(title: "Reading") var reading: Bool

    init(_ book: Book) {
        id = book.id
        title = book.title
        author = book.authors.joined(separator: ", ")
        page = book.lastReadingPage
        pages = book.pageCount
        reading = book.status == .reading
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: author.isEmpty ? nil : intentText(author),
                              image: .init(systemName: "book.closed"))
    }
}

struct BookEntityQuery: EntityStringQuery {
    @Dependency private var env: AppEnvironment

    @MainActor private func all() async -> [Book] {
        await IntentReads.books(env).books
    }

    func entities(for identifiers: [BookEntity.ID]) async throws -> [BookEntity] {
        let books = await all()
        return identifiers.compactMap { id in books.first { $0.id == id }.map(BookEntity.init) }
    }

    func entities(matching string: String) async throws -> [BookEntity] {
        let books = await all()
        return AssistantMatch.rank(string, books, name: \.title).prefix(20).map(BookEntity.init)
    }

    /// What is being read first, then the most recently changed.
    func suggestedEntities() async throws -> [BookEntity] {
        let books = await all()
        let reading = books.filter { $0.status == .reading }
        let rest = books.filter { $0.status != .reading }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return (reading + rest).prefix(30).map(BookEntity.init)
    }
}

// MARK: Films

struct MovieEntity: IndexedEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Film", numericFormat: "\(placeholder: .int) films")
    }
    static var defaultQuery: MovieEntityQuery { MovieEntityQuery() }

    let id: Int
    @Property(title: "Title") var title: String
    @Property(title: "Year") var year: String

    init(_ movie: Movie) {
        id = movie.id
        title = movie.title
        year = IntentReads.year(movie.releaseDate)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: year.isEmpty ? nil : intentText(year), image: .init(systemName: "film"))
    }
}

struct MovieEntityQuery: EntityStringQuery {
    @Dependency private var env: AppEnvironment

    @MainActor private func all() async -> [Movie] {
        IntentReads.allMovies(await IntentReads.movies(env))
    }

    func entities(for identifiers: [MovieEntity.ID]) async throws -> [MovieEntity] {
        let catalog = await IntentReads.movies(env)
        return identifiers.compactMap { catalog.record($0).map(MovieEntity.init) }
    }

    func entities(matching string: String) async throws -> [MovieEntity] {
        let movies = await all()
        return AssistantMatch.rank(string, movies, name: \.title).prefix(20).map(MovieEntity.init)
    }

    /// The watchlist.
    func suggestedEntities() async throws -> [MovieEntity] {
        let catalog = await IntentReads.movies(env)
        let watchlist = catalog.watchlist.map { catalog.movies(in: $0.slug) } ?? []
        return watchlist.prefix(30).map(MovieEntity.init)
    }
}

// MARK: Shows

struct ShowEntity: IndexedEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Show", numericFormat: "\(placeholder: .int) shows")
    }
    static var defaultQuery: ShowEntityQuery { ShowEntityQuery() }

    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "Network") var network: String

    init(_ show: ShowSnapshot) {
        id = show.id.key
        name = show.name
        network = show.network ?? ""
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: network.isEmpty ? nil : intentText(network), image: .init(systemName: "tv"))
    }
}

struct ShowEntityQuery: EntityStringQuery {
    @Dependency private var env: AppEnvironment

    @MainActor private func all() async -> [ShowSnapshot] {
        await IntentReads.tv(env).shows.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func entities(for identifiers: [ShowEntity.ID]) async throws -> [ShowEntity] {
        let doc = await IntentReads.tv(env)
        return identifiers.compactMap { doc.show(ShowID(key: $0)).map(ShowEntity.init) }
    }

    func entities(matching string: String) async throws -> [ShowEntity] {
        let shows = await all()
        return AssistantMatch.rank(string, shows, name: \.name).prefix(20).map(ShowEntity.init)
    }

    /// The followed shows (what Next Up is about).
    func suggestedEntities() async throws -> [ShowEntity] {
        let doc = await IntentReads.tv(env)
        return doc.followed.compactMap { doc.show($0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map(ShowEntity.init)
    }
}

// MARK: Music playlists

struct PlaylistEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Playlist", numericFormat: "\(placeholder: .int) playlists")
    }
    static var defaultQuery: PlaylistEntityQuery { PlaylistEntityQuery() }

    /// The music library's playlist id, as text.
    let id: String
    let name: String
    let tracks: Int

    init(_ p: PlaylistSummary) {
        id = String(p.id)
        name = p.name
        tracks = p.trackCount
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(tracks) songs", image: .init(systemName: "music.note.list"))
    }
}

struct PlaylistEntityQuery: EntityStringQuery {
    @Dependency private var env: AppEnvironment

    @MainActor private func all() async -> [PlaylistSummary] {
        guard let music = await env.ensureMusic() else { return [] }
        return (try? await music.library.listPlaylists()) ?? []
    }

    func entities(for identifiers: [PlaylistEntity.ID]) async throws -> [PlaylistEntity] {
        let all = await all()
        return identifiers.compactMap { id in all.first { String($0.id) == id }.map(PlaylistEntity.init) }
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let playlists = await all()
        return AssistantMatch.rank(string, playlists, name: \.name).map(PlaylistEntity.init)
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        await all().map(PlaylistEntity.init)
    }
}

// MARK: Finance accounts (names only; never a balance)

struct FinanceAccountEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Finance Account" }
    static var defaultQuery: FinanceAccountQuery { FinanceAccountQuery() }

    let id: UUID
    let name: String
    let currency: String

    init(_ a: FinanceAccount) {
        id = a.id
        name = a.name
        currency = a.currency
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(currency)")
    }
}

struct FinanceAccountQuery: EntityStringQuery {
    @Dependency private var env: AppEnvironment

    @MainActor private func open() async -> [FinanceAccount] {
        await env.finance.store.snapshot().file.accounts.filter { !$0.archived }
    }

    func entities(for identifiers: [FinanceAccountEntity.ID]) async throws -> [FinanceAccountEntity] {
        let all = await open()
        return identifiers.compactMap { id in all.first { $0.id == id }.map(FinanceAccountEntity.init) }
    }

    func entities(matching string: String) async throws -> [FinanceAccountEntity] {
        let accounts = await open()
        return AssistantMatch.rank(string, accounts, name: \.name).map(FinanceAccountEntity.init)
    }

    func suggestedEntities() async throws -> [FinanceAccountEntity] {
        await open().map(FinanceAccountEntity.init)
    }
}

// MARK: Any item (global search, Diary and Finance left out)

struct NowfrogItemEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "nowfrog Item" }
    static var defaultQuery: NowfrogItemQuery { NowfrogItemQuery() }

    /// The global search id ("<section>:<native id>") and the title, joined by `separator`: a saved Shortcut keeps
    /// the name to show even when the index has not been filled yet.
    let id: String
    let title: String
    let subtitle: String

    static let separator: Character = "\u{1E}"

    var searchID: String { String(id.split(separator: Self.separator, maxSplits: 1).first ?? "") }

    init(_ item: SearchItem) {
        id = item.id + String(Self.separator) + item.title
        title = item.title
        subtitle = item.subtitle
    }

    init?(id: String) {
        let parts = id.split(separator: Self.separator, maxSplits: 1).map(String.init)
        guard let first = parts.first, AssistantRoutes.section(searchID: first) != nil else { return nil }
        self.id = id
        title = parts.count > 1 ? parts[1] : first
        subtitle = ""
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: subtitle.isEmpty ? nil : intentText(subtitle))
    }
}

struct NowfrogItemQuery: EntityStringQuery {
    @Dependency private var env: AppEnvironment

    private static var sections: Set<AppSection> { Set(AppSection.allCases.filter(AssistantRoutes.exposes)) }

    @MainActor private func search(_ text: String) async -> [SearchItem] {
        await env.readyForIntents()
        // The sections fill the index as their stores load: give a cold start a moment.
        for _ in 0..<10 {
            let groups = await env.search.search(text, sections: Self.sections, limitPerSection: 5)
            let items = groups.flatMap(\.items).filter { AssistantRoutes.section(searchID: $0.id) != nil }
            if !items.isEmpty { return items }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return []
    }

    func entities(for identifiers: [NowfrogItemEntity.ID]) async throws -> [NowfrogItemEntity] {
        identifiers.compactMap { NowfrogItemEntity(id: $0) }
    }

    func entities(matching string: String) async throws -> [NowfrogItemEntity] {
        let items = await search(string)
        return items.map(NowfrogItemEntity.init)
    }
}

/// Text shown as it is (names of books, films, accounts).
func intentText(_ s: String) -> LocalizedStringResource { "\(s)" }
