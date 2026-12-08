import XCTest
@testable import NowfrogCore

/// The stats page (stats.html) plus what real watch dates add, and what the global search gets.
final class TVStatsTests: XCTestCase {
    func cal() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }

    func snap(_ id: Int, _ name: String, genres: [String] = [], network: String? = nil, country: String? = nil,
              runtime: Int? = nil, rating: Double? = nil, eps: Int = 10, seasons: Int = 1, premiered: String? = nil,
              status: String = "Ended", added: String? = nil, cast: [String] = []) -> ShowSnapshot {
        var s = ShowSnapshot(id: .number(id), name: name)
        s.genres = genres
        s.network = network
        s.country = country
        s.averageRuntime = runtime
        s.rating = rating
        s.episodeCount = eps
        s.seasonCount = seasons
        s.premiered = premiered
        s.status = status
        s.addedDate = added
        s.cast = cast.map { CastMember(name: $0, character: "", image: nil) }
        return s
    }

    func doc() -> TVDocument {
        var d = TVDocument()
        d.shows = ["1": snap(1, "One", genres: ["Drama", "Crime"], network: "HBO", country: "US", runtime: 60, rating: 9,
                             eps: 4, seasons: 2, premiered: "1999-01-01", added: "2025-02-02", cast: ["Ann", "Bob"]),
                   "2": snap(2, "Two", genres: ["Drama"], network: "BBC", country: "GB", rating: 7, eps: 20,
                             premiered: "2011-05-05", status: "Running", added: "2026-03-03", cast: ["Ann"]),
                   "3": snap(3, "Three", genres: ["Comedy"], network: "HBO", runtime: 30, eps: 8, added: "2026-01-01")]
        d.lists = ["Seen": [.number(1), .number(2)], "Watchlist": [.number(3)]]
        d.listOrder = ["Seen", "Watchlist"]
        d.watched = [
            "1": ["1-1": .stamp("2017-07-30"), "1-2": .flag, "2-1": .stamp("2026-12-07T20:00:00Z"), "2-2": .stamp("2026-12-09T21:00:00Z")],
            "2": ["1-1": .stamp("2026-12-09T22:30:00Z")],
            // Watched but in no list: the web stats ignored these.
            "3": ["1-1": .flag, "1-2": .flag],
        ]
        return d
    }

    func testTotalsCountEveryWatchedShowNotOnlySeen() {
        let now = ISO8601DateFormatter().date(from: "2026-12-10T12:00:00Z")!
        let s = TVStats.compute(doc(), now: now, calendar: cal())
        XCTAssertEqual(s.episodesWatched, 7)
        XCTAssertEqual(s.showsWatched, 3)
        // 4 × 60 + 1 × 40 (unknown runtime) + 2 × 30
        XCTAssertEqual(s.minutesWatched, 340)
        XCTAssertEqual(s.seenCount, 2)
        XCTAssertEqual(s.averageRating ?? 0, 8, accuracy: 0.001)
        XCTAssertEqual(s.totalSeasons, 3)
        XCTAssertEqual(s.averageEpisodes, 12)
        XCTAssertEqual(s.mostWatched.map(\.show.name), ["One", "Three", "Two"])
        XCTAssertEqual(s.completion.first?.watched, 4)
        XCTAssertEqual(s.completion.first?.total, 4)
        XCTAssertEqual(s.episodesByGenre.first?.label, "Drama")
        XCTAssertEqual(s.episodesByGenre.first?.count, 5)
        XCTAssertEqual(s.episodesByNetwork.first?.label, "HBO")
        XCTAssertEqual(s.episodesByNetwork.first?.count, 6)
    }

    func testSeenListCharts() {
        let s = TVStats.compute(doc(), now: Date(), calendar: cal())
        XCTAssertEqual(s.genres.map(\.label), ["Drama", "Crime"])
        XCTAssertEqual(s.networks.map(\.label), ["BBC", "HBO"])
        XCTAssertEqual(s.decades.map(\.label), ["1990s", "2010s"])
        XCTAssertEqual(s.countries.map(\.label), ["GB", "US"])
        XCTAssertEqual(s.statuses.map(\.label), ["Ended", "Running"])
        XCTAssertEqual(s.addedPerYear.map(\.label), ["2025", "2026"])
        XCTAssertEqual(s.topActors.first?.name, "Ann")
        XCTAssertEqual(s.topActors.first?.count, 2)
        XCTAssertEqual(s.topRated.map(\.name), ["One", "Two"])
        XCTAssertEqual(s.longest.map(\.name), ["Two", "One"])
        XCTAssertEqual(s.recentlyAdded.map(\.name), ["Two", "One"])
    }

    func testDatedStatsUseOnlyRealDates() {
        let now = ISO8601DateFormatter().date(from: "2026-12-10T12:00:00Z")!
        let s = TVStats.compute(doc(), now: now, calendar: cal())
        XCTAssertEqual(s.datedEpisodes, 3)
        XCTAssertEqual(s.firstDated, ISO8601DateFormatter().date(from: "2026-12-07T20:00:00Z"))
        // Dec 7, Dec 9 (twice, the second after 23:00 Rome is Dec 9 still: 22:30Z = 23:30 Rome).
        XCTAssertEqual(s.perDay.map(\.count), [1, 2])
        XCTAssertEqual(s.thisWeek, 3)
        XCTAssertEqual(s.thisMonth, 3)
        XCTAssertEqual(s.thisYear, 3)
        XCTAssertEqual(s.currentStreak, 1, "Dec 9 counts while Dec 10 is not over; Dec 8 was empty")
        XCTAssertEqual(s.bestStreak, 1)
        XCTAssertEqual(s.lastWatched.first?.episode, EpisodeKey(season: 1, number: 1))
        XCTAssertEqual(s.lastWatched.first?.show.name, "Two")
    }

    func testStreakCountsConsecutiveDays() {
        var d = TVDocument()
        d.shows = ["1": snap(1, "One")]
        d.watched = ["1": ["1-1": .stamp("2026-12-08T10:00:00Z"), "1-2": .stamp("2026-12-09T10:00:00Z"), "1-3": .stamp("2026-12-10T10:00:00Z")]]
        let now = ISO8601DateFormatter().date(from: "2026-12-10T18:00:00Z")!
        let s = TVStats.compute(d, now: now, calendar: cal())
        XCTAssertEqual(s.currentStreak, 3)
        XCTAssertEqual(s.bestStreak, 3)
    }

    func testSearchItemsForShowsAndEpisodes() {
        let d = doc()
        let items = TVSearchItems.items(d, episodes: ["2": [Episode(season: 1, number: 1, name: "The Start", airdate: "2011-05-05"),
                                                          Episode(season: 1, number: 2, name: "")]])
        let showItem = items.first { $0.id == "tvShows:show:2" }
        XCTAssertEqual(showItem?.title, "Two")
        XCTAssertEqual(showItem?.subtitle, "2011 · BBC · Seen")
        XCTAssertTrue(showItem?.body.contains("Ann") == true)
        XCTAssertEqual(showItem?.section, .tvShows)
        let ep = items.first { $0.id == "tvShows:ep:2:1-1" }
        XCTAssertEqual(ep?.title, "The Start")
        XCTAssertEqual(ep?.subtitle, "Two · S01E01")
        XCTAssertNil(items.first { $0.id == "tvShows:ep:2:1-2" }, "unnamed episodes are not worth a row")
        XCTAssertEqual(TVSearchItems.showKey(fromItemID: "tvShows:ep:al-2:1-1"), "al-2")
        XCTAssertEqual(TVSearchItems.showKey(fromItemID: "tvShows:show:4"), "4")
    }
}
