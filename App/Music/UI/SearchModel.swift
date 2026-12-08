import NowfrogCore
import Observation

/// Search state (SF `state/search.ts` useSearch + `state/recentSearches.ts`), owned by MusicService so it survives
/// view rebuilds. The query is searched 300 ms after the last letter; every change cancels the wait and makes answers in
/// flight stale (the last query always wins; a late answer only lands in the cache). `retry` repeats the current query
/// at once. `loadMore` appends the next page of a category (only once the search is done, one request at a time,
/// until hasMore is false); an answer arriving after a query change only updates that query's cache.
@MainActor
@Observable
final class SearchModel {
    static let debounceMs = 300

    enum Status {
        case idle
        /// Waiting or running; `previous` are the last results shown meanwhile (with their own query: who plays or
        /// remembers them must use `previous.query`).
        case loading(query: String, previous: (query: String, results: SearchResults)?)
        case done(query: String, results: SearchResults)
        case error(query: String)
    }

    /// Filters of the catalog results (SF search.tsx `Filter`).
    enum Filter: String, CaseIterable, Hashable { case all, songs, albums, artists, playlists
        var kind: SearchResults.Kind? { SearchResults.Kind(rawValue: rawValue) }
    }

    /// Where the search looks (Apple Music's scope bar): the YouTube Music catalog or the Library.
    enum Scope: Hashable { case catalog, library }

    /// Text of the field.
    var text = ""
    /// Search active (field touched): it ends only with Cancel, even when the keyboard closes on scroll.
    var active = false
    var filter: Filter = .all
    var scope: Scope = .catalog
    private(set) var status: Status = .idle
    /// Recent searches: in memory only, as in Spotifrog (lost when the app closes).
    private(set) var recents: [String] = []
    /// Category loading more pages / whose last load failed (a failed one waits for "Retry"), for `moreQuery`.
    private(set) var moreLoading: SearchResults.Kind?
    private(set) var moreFailed: SearchResults.Kind?
    private var moreQuery: String?

    @ObservationIgnored private let youtube: YouTubeClient
    @ObservationIgnored private var cache = SearchCache()
    @ObservationIgnored private var query: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(youtube: YouTubeClient) { self.youtube = youtube }

    /// Normalized text of the field (nil: nothing to search).
    var normalized: String? { SearchQuery.normalize(text) }

    /// Results shown and their query: while loading, those of the previous query.
    var shown: (query: String, results: SearchResults)? {
        switch status {
        case .done(let q, let r): (q, r)
        case .loading(_, let previous): previous
        case .idle, .error: nil
        }
    }

    /// More-pages state of the shown query (nothing for another query).
    var shownMoreLoading: SearchResults.Kind? { isDone && moreQuery == doneQuery ? moreLoading : nil }
    var shownMoreFailed: SearchResults.Kind? { isDone && moreQuery == doneQuery ? moreFailed : nil }

    private var isDone: Bool { if case .done = status { true } else { false } }
    private var doneQuery: String? { if case .done(let q, _) = status { q } else { nil } }

    /// New text in the field (typing, a recent search, Cancel): a new query goes back to the "All" filter.
    func setText(_ next: String) {
        if SearchQuery.normalize(next) != normalized { filter = .all }
        text = next
    }

    /// The catalog query to search now (nil in the Library scope or with an empty field).
    func update(_ next: String?, retry: Bool = false) {
        guard next != query || retry else { return }
        query = next
        task?.cancel()
        guard let next else { status = .idle; return }
        if let cached = cache.results(next) {
            status = .done(query: next, results: cached)
            return
        }
        let previous: (query: String, results: SearchResults)? = switch status {
        case .done(let q, let r): (q, r)
        case .loading(_, let p): p
        case .idle, .error: nil
        }
        status = .loading(query: next, previous: previous)
        let delay = retry ? 0 : Self.debounceMs
        let youtube = youtube
        task = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
            }
            do {
                let results = try await youtube.search(next)
                guard let self else { return }
                self.cache.remember(next, results)
                if self.query == next { self.status = .done(query: next, results: results) }
            } catch {
                guard let self, self.query == next, !Task.isCancelled else { return }
                self.status = .error(query: next)
            }
        }
    }

    /// "Retry" after a failed search: the current query at once.
    func retry() { update(query, retry: true) }

    /// Next page of `kind` for the shown results (SF loadMore).
    func loadMore(_ kind: SearchResults.Kind, force: Bool = false) {
        guard case .done(let q, _) = status, shownMoreLoading == nil else { return }
        if shownMoreFailed == kind && !force { return }
        guard cache.canLoadMore(q, kind) else { return }
        moreQuery = q
        moreLoading = kind
        moreFailed = nil
        let youtube = youtube
        Task { [weak self] in
            do {
                let page = try await youtube.searchMore(q, kind)
                guard let self else { return }
                let updated = self.cache.addPage(q, kind, page.items, hasMore: page.hasMore)
                // if the query changed meanwhile, the page stays only in the cache
                if case .done(let current, _) = self.status, current == q, let updated {
                    self.status = .done(query: q, results: updated)
                }
                if self.moreQuery == q { self.moreLoading = nil }
            } catch {
                guard let self, self.moreQuery == q else { return }
                self.moreLoading = nil
                self.moreFailed = kind
            }
        }
    }

    func remember(_ raw: String) { recents = RecentSearches.add(recents, raw) }

    func clearRecents() { recents = [] }
}
