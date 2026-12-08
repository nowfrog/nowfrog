import XCTest
@testable import NowfrogCore

final class MovieStatsTests: XCTestCase {
    func sample() -> [Movie] {
        let coppola = MoviePerson(id: 1, name: "Francis Ford Coppola", profilePath: "/c.jpg")
        let pacino = MoviePerson(id: 2, name: "Al Pacino", character: "Michael")
        var a = Movie(id: 1, title: "Il Padrino", releaseDate: "1972-03-14", runtime: 175, genres: ["Drama", "Crime"],
                      originCountry: ["US"], directors: [coppola], cast: [pacino], rating: "10", addedDate: "2024-01-05",
                      screenshots: ["screenshots/1/a.png", "screenshots/1/b.png"])
        a.posterPath = "/a.jpg"
        let b = Movie(id: 2, title: "Il Padrino II", releaseDate: "1974-12-20", runtime: 202, genres: ["Drama"],
                      originCountry: ["US"], directors: [coppola], cast: [pacino], rating: "9,5", addedDate: "2024-02-10")
        let c = Movie(id: 3, title: "Short", releaseDate: "2001-01-01", runtime: 25, genres: ["Animation"],
                      originCountry: ["IT"], rating: "4", addedDate: "2025-02-11")
        let d = Movie(id: 4, title: "Bad", releaseDate: "2003-01-01", runtime: 90, genres: ["Drama"],
                      originCountry: ["IT"], rating: "3", addedDate: "2025-03-01")
        let e = Movie(id: 5, title: "Unrated", releaseDate: "", runtime: nil, rating: "-")
        return [a, b, c, d, e]
    }

    func testAnalyzeMatchesStatsPage() {
        let s = MovieStats.analyze(sample())
        XCTAssertEqual(s.count, 5)
        XCTAssertEqual(s.ratings.count, 4)
        XCTAssertEqual(s.average, (10 + 9.5 + 4 + 3) / 4, accuracy: 0.001)
        XCTAssertEqual(s.averageText, "6.6")
        XCTAssertEqual(s.totalMinutes, 175 + 202 + 25 + 90)
        XCTAssertEqual(s.genres.first?.name, "Drama")
        XCTAssertEqual(s.genres.first?.count, 3)
        XCTAssertEqual(s.decades.map(\.name), ["1970s", "2000s"])
        XCTAssertEqual(s.countries.first?.name, "US")
        XCTAssertEqual(s.ratingBuckets.map(\.name), ["3", "4", "9", "10"])
        XCTAssertEqual(s.topRated.map(\.id), [1, 2, 3, 4])
        XCTAssertEqual(s.lowestRated.map(\.id), [4, 3])
        XCTAssertEqual(s.longest?.id, 2)
        XCTAssertEqual(s.shortest?.id, 4, "films of 30 minutes or less are not 'shortest'")
        XCTAssertEqual(s.topDecade?.name, "1970s")
        XCTAssertEqual(s.perfectTens.map(\.id), [1])
        XCTAssertEqual(s.topDirectors.first?.person.name, "Francis Ford Coppola")
        XCTAssertEqual(s.topDirectors.first?.count, 2)
        XCTAssertEqual(s.topActors.first?.person.name, "Al Pacino")
        XCTAssertEqual(s.withScreenshots, 1)
        XCTAssertEqual(s.screenshotCount, 2)
    }

    func testEmptyListAnalysesToZero() {
        let s = MovieStats.analyze([])
        XCTAssertEqual(s.count, 0)
        XCTAssertEqual(s.averageText, "0.0")
        XCTAssertNil(s.longest)
    }

    func testHeroCopyPerList() {
        let s = MovieStats.analyze(sample())
        XCTAssertEqual(MovieStats.heroText(slug: "favourites", summary: s), "5 masterpieces. The films that defined your taste.")
        XCTAssertEqual(MovieStats.heroText(slug: "cronenberg", summary: s), "5 entries into the body horror universe. Long live the new flesh.")
        XCTAssertEqual(MovieStats.heroText(slug: "seen_in_2024", summary: s), "5 movies watched. That's 0 days of pure cinema.")
        XCTAssertEqual(MovieStats.heroText(slug: "random", summary: s), "A curated collection of 5 films.")
        XCTAssertEqual(MovieStats.heroLabel(slug: "watchlist"), "on the watchlist")
        XCTAssertEqual(MovieStats.heroLabel(slug: "seen_x"), "movies watched")
        XCTAssertEqual(MovieStats.heroLabel(slug: "italian"), "in this collection")
    }

    func testFactsForAWatchedList() {
        let facts = MovieStats.facts(slug: "seen_in_2024", summary: MovieStats.analyze(sample()))
        XCTAssertEqual(facts.first, "**1** perfect 10. Rare but unforgettable.")
        XCTAssertTrue(facts.contains("Most watched director: **Francis Ford Coppola** with 2 films."))
        XCTAssertTrue(facts.contains("**Al Pacino** — 2 appearances."))
        XCTAssertTrue(facts.contains("Longest entry: **Il Padrino II** (202 min). A true marathon."))
        XCTAssertTrue(facts.contains("Your sweet spot: the **1970s** with 2 films."))
        XCTAssertTrue(facts.contains("Average **6.6** — balanced, you enjoy the good and the weird."))
        XCTAssertTrue(facts.contains("**1** movies with screenshots — 2 images captured."))
    }

    func testFactsForTheWatchlist() {
        let facts = MovieStats.facts(slug: "watchlist", summary: MovieStats.analyze(sample()))
        XCTAssertEqual(facts.first, "Most anticipated director: **Francis Ford Coppola** with 2 films queued.")
        XCTAssertTrue(facts.contains("**8 hours** of cinema ahead of you. No rush."))
        XCTAssertTrue(facts.contains("You're craving **Drama** — 3 films of that genre waiting."))
    }

    func testSectionTitles() {
        XCTAssertEqual(MovieStats.directorsTitle(slug: "cronenberg"), "The Maestro")
        XCTAssertEqual(MovieStats.directorsTitle(slug: "watchlist"), "Directors to Discover")
        XCTAssertEqual(MovieStats.directorsTitle(slug: "seen_in_2025"), "Most Watched Directors")
        XCTAssertEqual(MovieStats.actorsTitle(slug: "special_agent_dinozzos_watchlist"), "DiNozzo's Favourite Actors")
        XCTAssertEqual(MovieStats.topTitle(slug: "favourites"), "The Masterpieces")
        XCTAssertFalse(MovieStats.showsLowest(slug: "favourites", summary: MovieStats.analyze(sample())))
        XCTAssertTrue(MovieStats.showsLowest(slug: "seen_in_2025", summary: MovieStats.analyze(sample())))
    }

    func testRuntimeUnitsCycle() {
        let units = MovieStats.runtimeUnits(totalMinutes: 60 * 24 * 45)
        XCTAssertEqual(units.map(\.value), ["1,080h", "45.0 days", "1.5 months", "0.12 years"])
        XCTAssertEqual(units.map(\.label), ["hours", "days", "months", "years"])
    }

    func testAllWatchedTimeline() {
        let w = MovieStats.watched(unique: sample(), events: sample() + [sample()[0]])
        XCTAssertEqual(w.perYear.map(\.name), ["2024", "2025"])
        XCTAssertEqual(w.perYear.map(\.count), [3, 2], "the repeated watch counts in its year")
        XCTAssertEqual(w.perMonth.map(\.name), ["2024-01", "2024-02", "2025-02", "2025-03"])
        XCTAssertEqual(w.cumulative.map(\.count), [2, 3, 4, 5])
        XCTAssertEqual(w.bestYear?.name, "2024")
        XCTAssertEqual(w.recent.first?.id, 4)
        XCTAssertEqual(w.recent.count, 4)
        XCTAssertTrue(w.facts.contains("Your most active year: **2024** with **3** movies."))
        XCTAssertEqual(MovieStats.yearColor("2025"), "#007aff")
        XCTAssertEqual(MovieStats.yearColor("2019"), "#8e8e93")
    }
}
