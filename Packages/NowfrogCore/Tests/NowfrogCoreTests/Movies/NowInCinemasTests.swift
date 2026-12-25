import Foundation
import Testing
@testable import NowfrogCore

/// "Now in Cinemas": the release window, the 12-hour cache rule, the bridge's answer, the badges, and what the
/// "Coming out" widget picks and says.
@Suite struct NowInCinemasTests {
    let rome = calendar("Europe/Rome")

    private func film(_ id: Int, _ date: String?, genres: [String] = []) -> CinemaFilm {
        CinemaFilm(id: id, title: "F\(id)", releaseDate: date, posterPath: "/p\(id).jpg", backdropPath: "/b\(id).jpg",
                   genres: genres)
    }

    // MARK: Window

    @Test func keepsFilmsOutInTheLastSixWeeksAndUndatedOnes() {
        let now = at(2026, 12, 25, 10, 0)
        let films = [film(1, "2026-12-25"), film(2, "2026-11-14"), film(3, "2026-11-13"), film(4, "2026-12-26"),
                     film(5, nil), film(1, "2026-12-25"), film(6, "2025-01-01")]
        let kept = NowInCinemas.filter(films, minimumDate: nil, now: now, calendar: rome)
        // today and 41 days ago stay; 42+ days ago, tomorrow, and the duplicate go; no date stays (TMDB lists it)
        #expect(kept.map(\.id) == [1, 2, 3, 5])
        let days42 = NowInCinemas.filter([film(7, "2026-11-12")], minimumDate: nil, now: now, calendar: rome)
        #expect(days42.isEmpty)
    }

    @Test func tmdbsOwnWindowWidensItButNeverNarrowsIt() {
        let now = at(2026, 12, 25, 10, 0)
        let films = [film(1, "2026-10-20"), film(2, "2026-12-01")]
        #expect(NowInCinemas.filter(films, minimumDate: "2026-10-15", now: now, calendar: rome).map(\.id) == [1, 2])
        #expect(NowInCinemas.filter(films, minimumDate: "2026-12-10", now: now, calendar: rome).map(\.id) == [2])
    }

    @Test func downloadsAgainEveryTwelveHours() {
        let now = at(2026, 12, 25, 12, 0)
        #expect(NowInCinemas.needsRefresh(nil, now: now))
        #expect(!NowInCinemas.needsRefresh(CinemaListing(fetchedAt: now.addingTimeInterval(-11 * 3600), films: []), now: now))
        #expect(NowInCinemas.needsRefresh(CinemaListing(fetchedAt: now.addingTimeInterval(-12 * 3600), films: []), now: now))
        // a clock moved back: download again rather than trust it
        #expect(NowInCinemas.needsRefresh(CinemaListing(fetchedAt: now.addingTimeInterval(3600), films: []), now: now))
    }

    @Test func theBridgeAnswerBecomesAFilteredListing() async throws {
        let t = MockTransport { _ in
            MockTransport.json(200, #"{"ok":true,"region":"IT","dates":{"minimum":"2026-11-10","maximum":"2026-12-24"},"results":[{"id":10,"title":"The Big Day","original_title":"Il grande giorno","release_date":"2026-12-18","poster_path":"/a.jpg","backdrop_path":null,"overview":"o","genres":["Comedy","Drama"],"popularity":12.5},{"id":11,"title":"Later","original_title":"Later","release_date":"2027-01-08","poster_path":"","genres":[]},{"title":"no id"}]}"#)
        }
        let api = NowMoviesAPI(baseURL: URL(string: "https://example.org/nowmovies/")!, token: "tok", transport: t)
        let now = at(2026, 12, 25, 9, 0)
        let listing = try await api.nowPlaying(now: now, calendar: rome)
        #expect(listing.films.map(\.id) == [10])
        let f = try #require(listing.films.first)
        #expect(f.title == "Il grande giorno")
        #expect(f.localizedTitle == "The Big Day")
        #expect(f.genres == ["Comedy", "Drama"])
        #expect(f.backdropPath == nil)
        #expect(listing.minimumDate == "2026-11-10")
        #expect(listing.fetchedAt == now)
        #expect(t.requests[0].url.query?.contains("action=tmdb_now_playing") == true)
        let body = (try? JSONSerialization.jsonObject(with: t.requests[0].body ?? Data())) as? [String: Any] ?? [:]
        #expect(body["region"] as? String == "IT")
        #expect(body["language"] as? String == "en-US")
        #expect(body["pages"] as? Int == 3)
    }

    @Test func theCacheRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cinemas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = CinemaCache(directory: dir)
        #expect(cache.load() == nil)
        let listing = CinemaListing(fetchedAt: Date(timeIntervalSince1970: 1_800_000_000), minimumDate: "2026-11-10",
                                    films: [film(1, "2026-12-18", genres: ["Drama"])])
        try cache.save(listing)
        #expect(cache.load() == listing)
    }

    // MARK: Shelf

    @Test func badgesSayWatchedBeforeWatchlist() {
        let catalog = MovieCatalog(lists: [MovieList(slug: "watchlist"), MovieList(slug: "seen_2026"), MovieList(slug: "favourites")],
                                   movies: ["watchlist": [Movie(id: 1, title: "a"), Movie(id: 2, title: "b")],
                                            "seen_2026": [Movie(id: 2, title: "b")],
                                            "favourites": [Movie(id: 3, title: "c")]])
        #expect(NowInCinemas.badge(1, catalog: catalog) == .watchlist)
        #expect(NowInCinemas.badge(2, catalog: catalog) == .watched)
        #expect(NowInCinemas.badge(3, catalog: catalog) == nil)
        #expect(NowInCinemas.badge(4, catalog: catalog) == nil)
    }

    @Test func theLibraryFillsInRuntimeAndGenres() {
        let catalog = MovieCatalog(lists: [MovieList(slug: "watchlist")],
                                   movies: ["watchlist": [Movie(id: 1, title: "a", runtime: 128, genres: ["Drama"])]])
        let f = NowInCinemas.enriched(film(1, "2026-12-18"), catalog: catalog)
        #expect(f.runtime == 128)
        #expect(f.genres == ["Drama"])
        #expect(NowInCinemas.meta(f) == "Out Dec 18 · 128 min. · Drama")
        #expect(NowInCinemas.meta(film(2, nil)) == "")
    }
}

@Suite struct WidgetComingOutTests {
    let rome = calendar("Europe/Rome")

    private func release(_ id: String, _ kind: WidgetItem.Kind = .movie, date: Date) -> WidgetRelease {
        WidgetRelease(id: id, kind: kind, title: "T\(id)", subtitle: "", date: date, hasTime: false,
                      link: ItemRoute.movie(Int(id) ?? 0, list: nil).string)
    }

    private func cinemas(_ ids: [String], watchlisted: [String] = []) -> WidgetCinemas {
        WidgetCinemas(films: ids.map { release($0, date: at(2026, 12, 18, 0, 0)) }, watchlisted: watchlisted)
    }

    @Test func aWatchlistFilmInCinemasComesFirst() throws {
        let now = at(2026, 12, 25, 10, 0)
        let upcoming = [release("99", .episode, date: at(2026, 12, 25, 21, 0))]
        for day in 0..<7 {
            let date = now.addingTimeInterval(Double(day) * 86_400)
            let p = try #require(WidgetComingOut.pick(releases: upcoming, cinemas: cinemas(["1", "2", "3"], watchlisted: ["2"]),
                                                      at: date, calendar: rome))
            #expect(p.release.id == "2")
            #expect(p.label == "In cinemas")
            #expect(p.inCinemas)
        }
    }

    @Test func otherwiseTheFilmChangesAtMidnightAndHoldsAllDay() throws {
        let c = cinemas(["30", "10", "20"])
        let morning = try #require(WidgetComingOut.cinemaPick(c, at: at(2026, 12, 25, 0, 1), calendar: rome))
        let evening = try #require(WidgetComingOut.cinemaPick(c, at: at(2026, 12, 25, 23, 59), calendar: rome))
        let tomorrow = try #require(WidgetComingOut.cinemaPick(c, at: at(2026, 12, 26, 0, 1), calendar: rome))
        #expect(morning == evening)
        #expect(tomorrow != morning)
        // three days in a row show the three films
        let week = (0..<3).compactMap { WidgetComingOut.cinemaPick(c, at: at(2026, 12, 25 + $0, 12, 0), calendar: rome)?.id }
        #expect(Set(week) == ["10", "20", "30"])
        // TMDB reordering the list does not change the day's film
        let reordered = cinemas(["20", "30", "10"])
        #expect(WidgetComingOut.cinemaPick(reordered, at: at(2026, 12, 25, 12, 0), calendar: rome) == morning)
        // one step per day across the switch to summer time, none within a day
        let d = { (day: Int, hour: Int) in WidgetComingOut.dayNumber(at(2027, 3, day, hour, 30), calendar: rome) }
        #expect(d(28, 0) == d(27, 23) + 1)
        #expect(d(28, 23) == d(28, 0))
        #expect(d(29, 0) == d(28, 23) + 1)
    }

    @Test func withoutCinemasItIsTheNextReleaseAsBefore() throws {
        let now = at(2026, 12, 25, 10, 0)
        let film = release("5", date: at(2027, 1, 9, 0, 0))
        let p = try #require(WidgetComingOut.pick(releases: [film], cinemas: WidgetCinemas(), at: now, calendar: rome))
        #expect(p.release == film)
        #expect(!p.inCinemas)
        #expect(p.label == "Out Jan 9")
        let none = WidgetComingOut.pick(releases: [film], cinemas: nil, at: now, calendar: rome)
        #expect(none?.release == film)
        #expect(WidgetComingOut.pick(releases: [], cinemas: WidgetCinemas(), at: now, calendar: rome) == nil)
    }

    @Test func labelsSayWhatItIs() {
        let now = at(2026, 12, 25, 10, 0)
        #expect(WidgetComingOut.label(release("1", .episode, date: at(2026, 12, 27, 21, 0)), now: now, calendar: rome) == "New episode")
        #expect(WidgetComingOut.label(release("1", date: at(2026, 12, 25, 0, 0)), now: now, calendar: rome) == "Out today")
        #expect(WidgetComingOut.label(release("1", date: at(2026, 12, 26, 0, 0)), now: now, calendar: rome) == "Out Dec 26")
        #expect(WidgetComingOut.label(release("1", date: at(2027, 1, 9, 0, 0)), now: now, calendar: rome) == "Out Jan 9")
        #expect(WidgetComingOut.momentLabel(.movie) == "Watchlist pick")
        #expect(WidgetComingOut.momentLabel(.episode) == "New episode")
    }

    @Test func theSidecarCarriesTheCinemaFilmsWithTheirPictures() throws {
        let now = at(2026, 12, 25, 10, 0)
        let films = (1...14).map { CinemaFilm(id: $0, title: "F\($0)", releaseDate: "2026-12-18", posterPath: "/p\($0).jpg",
                                               backdropPath: $0 == 1 ? nil : "/b\($0).jpg", genres: ["Drama", "War", "History"]) }
        let watchlist = [Movie(id: 12, title: "F12", releaseDate: "2026-12-18"), Movie(id: 99, title: "later", releaseDate: "2027-03-01")]
        let built = WidgetSidecarBuilder.build(.init(now: now, watchlist: watchlist, watchlistSlug: "watchlist", cinemas: films),
                                               calendar: rome)
        let c = built.sidecar.cinemas
        #expect(c.films.count == WidgetCinemas.maxFilms)
        #expect(c.films.first?.id == "12")           // the watchlist one first, even past the cap
        #expect(c.watchlisted == ["12"])
        #expect(c.films.first?.link == ItemRoute.movie(12, list: "watchlist").string)
        #expect(c.films[1].link == ItemRoute.movie(1, list: nil).string)
        #expect(c.films[1].subtitle == "Out Dec 18 · Drama, War")
        #expect(c.films[1].backdrop == nil)
        #expect(c.films.allSatisfy { $0.image != nil })
        let names = Set(built.images.map(\.name))
        for f in c.films {
            #expect(names.contains(f.image!))
            if let b = f.backdrop { #expect(names.contains(b)) }
        }
        // the upcoming watchlist film is still a release, labelled with its date
        #expect(built.sidecar.releases.map(\.id) == ["99"])
        #expect(WidgetComingOut.label(built.sidecar.releases[0], now: now, calendar: rome) == "Out Mar 1")
    }

    @Test func cinemaFilmsOutsideMoviesNeverReachTheWidget() {
        var s = WidgetSidecar(generatedAt: Date(timeIntervalSince1970: 0))
        s.cinemas = WidgetCinemas(films: [
            WidgetRelease(id: "1", kind: .movie, title: "ok", subtitle: "", date: Date(), hasTime: false,
                          link: ItemRoute.movie(1, list: nil).string),
            WidgetRelease(id: "2", kind: .movie, title: "money", subtitle: "", date: Date(), hasTime: false,
                          link: ItemRoute.financeHolding(UUID()).string),
            WidgetRelease(id: "3", kind: .episode, title: "wrong kind", subtitle: "", date: Date(), hasTime: false,
                          link: ItemRoute.movie(3, list: nil).string),
        ], watchlisted: ["2", "1"])
        let clean = WidgetSidecarPrivacy.sanitized(s)
        #expect(clean.cinemas.films.map(\.title) == ["ok"])
        #expect(clean.cinemas.watchlisted == ["1"])
    }

    @Test func anOlderSidecarReadsWithNoCinemas() throws {
        let s = try #require(WidgetSidecar.decode(Data(#"{"version":1,"generatedAt":0}"#.utf8)))
        #expect(s.cinemas.isEmpty)
        var withFilms = WidgetSidecar(generatedAt: Date(timeIntervalSince1970: 0))
        withFilms.cinemas = WidgetCinemas(films: [WidgetRelease(id: "1", kind: .movie, title: "a", subtitle: "", date: Date(timeIntervalSince1970: 0),
                                                                hasTime: false, link: ItemRoute.movie(1, list: nil).string)],
                                          watchlisted: ["1"])
        #expect(WidgetSidecar.decode(try withFilms.encoded()) == withFilms)
    }
}
