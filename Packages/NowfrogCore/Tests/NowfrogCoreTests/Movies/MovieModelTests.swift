import XCTest
@testable import NowfrogCore

final class MovieModelTests: XCTestCase {
    // MARK: Ratings (bug 12: free text)

    func testRatingParsesTheShapesFoundInTheLists() {
        XCTAssertEqual(MovieRating.value("6"), 6)
        XCTAssertEqual(MovieRating.value("7.5"), 7.5)
        XCTAssertEqual(MovieRating.value("5,5"), 5.5)
        XCTAssertEqual(MovieRating.value("7/10"), 7)
        XCTAssertEqual(MovieRating.value(" 8 "), 8)
        XCTAssertNil(MovieRating.value("-"))
        XCTAssertNil(MovieRating.value(""))
        XCTAssertNil(MovieRating.value(nil))
        XCTAssertNil(MovieRating.value("great"))
        XCTAssertEqual(MovieRating.value("12"), 10, "clamped to the 0–10 scale")
    }

    func testRatingNormalisesForWriting() {
        XCTAssertEqual(MovieRating.normalized("7"), "7")
        XCTAssertEqual(MovieRating.normalized("7,50"), "7.5")
        XCTAssertEqual(MovieRating.normalized("7/10"), "7")
        XCTAssertEqual(MovieRating.normalized("6.25"), "6.3")
        XCTAssertNil(MovieRating.normalized("-"))
        XCTAssertEqual(MovieRating.text(8.0), "8")
        XCTAssertEqual(MovieRating.text(5.5), "5.5")
    }

    func testRatingToneIsTheTrafficLight() {
        XCTAssertEqual(MovieRating.tone(7), .high)
        XCTAssertEqual(MovieRating.tone(6.9), .medium)
        XCTAssertEqual(MovieRating.tone(5), .medium)
        XCTAssertEqual(MovieRating.tone(4.9), .low)
        XCTAssertEqual(MovieRating.tone(nil), .none)
    }

    // MARK: Server format

    func testDecodesAListFileTolerantly() throws {
        let movies = try NowMoviesFormat.decodeList(Data(MoviesFixtures.seen2025.utf8))
        XCTAssertEqual(movies.map(\.id).sorted(), [105, 603, 9999])
        let matrix = try XCTUnwrap(movies.first { $0.id == 603 })
        XCTAssertEqual(matrix.title, "The Matrix")
        XCTAssertEqual(matrix.localizedTitle, "Matrix")
        XCTAssertEqual(matrix.year, "1999")
        XCTAssertEqual(matrix.runtime, 136)
        XCTAssertEqual(matrix.genres, ["Action", "Science Fiction"])
        XCTAssertEqual(matrix.originCountry, ["US"])
        XCTAssertEqual(matrix.collection, "The Matrix Collection")
        XCTAssertEqual(matrix.directors.map(\.name), ["Lana Wachowski", "Lilly Wachowski"])
        XCTAssertEqual(matrix.cast.first?.character, "Neo")
        XCTAssertEqual(matrix.cast.first?.profilePath, "/k.jpg")
        XCTAssertEqual(matrix.rating, "9")
        XCTAssertEqual(matrix.addedDate, "2025-02-01")
        XCTAssertEqual(matrix.screenshots, ["screenshots/603/abc_IMG_1.png"])
        XCTAssertEqual(matrix.imdbId, "tt0133093")
        XCTAssertEqual(matrix.tagline, "Welcome to the Real World.")

        let bttf = try XCTUnwrap(movies.first { $0.id == 105 })
        XCTAssertNil(bttf.runtime)
        XCTAssertNil(bttf.posterPath)
        XCTAssertNil(bttf.imdbId)
        XCTAssertEqual(bttf.ratingValue, 7.5)
        XCTAssertEqual(bttf.originCountry, ["US"], "falls back to production countries")

        let numbers = try XCTUnwrap(movies.first { $0.id == 9999 })
        XCTAssertEqual(numbers.rating, "8", "numeric ratings read as text")
        XCTAssertNil(numbers.year, "empty release date")
        XCTAssertEqual(numbers.cast.first?.character, "")
    }

    func testEmptyListWrittenAsArrayIsEmpty() throws {
        XCTAssertEqual(try NowMoviesFormat.decodeList(Data("[]".utf8)), [])
        XCTAssertEqual(try NowMoviesFormat.decodeList(Data("{}".utf8)), [])
        XCTAssertThrowsError(try NowMoviesFormat.decodeList(Data("<html>".utf8)))
    }

    func testDecodesTheManifestKeepingNamesAndLegacyEntries() throws {
        let lists = try NowMoviesFormat.decodeManifest(Data(MoviesFixtures.manifest.utf8))
        XCTAssertEqual(lists.map(\.slug), ["favourites", "watchlist", "seen_in_2025", "seen_before_2024", "cronenberg", "legacy_list"])
        XCTAssertTrue(lists[0].isProtected)
        XCTAssertEqual(lists[0].color, "#ff3b30")
        XCTAssertEqual(lists[4].displayName, "The Baron")
        XCTAssertEqual(lists[5].color, "#8e8e93")
        XCTAssertEqual(lists[5].displayName, "Legacy List")
        XCTAssertEqual(lists[2].displayName, "Seen In 2025")
    }

    func testListKinds() {
        XCTAssertEqual(MovieList(slug: "favourites").kind, .favourites)
        XCTAssertEqual(MovieList(slug: "watchlist").kind, .watchlist)
        XCTAssertEqual(MovieList(slug: "seen_in_2026").kind, .watched)
        XCTAssertEqual(MovieList(slug: "italian").kind, .collection)
        XCTAssertEqual(MovieList.humanize("special_agent_dinozzos_watchlist"), "Special Agent Dinozzos Watchlist")
        XCTAssertEqual(MovieList.slug(fromName: "  My New List! 2 "), "my_new_list_2")
    }

    func testMovieRoundTripsThroughTheMirror() throws {
        let movies = try NowMoviesFormat.decodeList(Data(MoviesFixtures.seen2025.utf8))
        let data = try JSONFileStore.makeEncoder().encode(movies)
        let back = try JSONFileStore.makeDecoder().decode([Movie].self, from: data)
        XCTAssertEqual(back, movies)
    }

    func testImageURLs() {
        XCTAssertEqual(MovieImages.poster("/p.jpg", size: .w500)?.absoluteString, "https://image.tmdb.org/t/p/w500/p.jpg")
        XCTAssertNil(MovieImages.poster(nil, size: .w92))
        XCTAssertNil(MovieImages.poster("", size: .w92))
        XCTAssertEqual(MovieImages.imdb("tt1")?.absoluteString, "https://www.imdb.com/title/tt1")
        let base = URL(string: "https://example.org/nowmovies")!
        XCTAssertEqual(MovieImages.screenshot("screenshots/603/a b.png", base: base)?.absoluteString,
                       "https://example.org/nowmovies/screenshots/603/a%20b.png")
        XCTAssertEqual(MovieImages.thumbnail("screenshots/603/a.png", width: 600, base: base)?.absoluteString,
                       "https://example.org/nowmovies/admin/api.php?action=thumb&path=screenshots/603/a.png&w=600")
    }

    // MARK: Sorting and filtering

    func testSortOrdersMatchTheWebApp() {
        let a = MoviesFixtures.movie(1, "Alpha", year: 1990, rating: "8", added: "2024-01-02", runtime: 90)
        let b = MoviesFixtures.movie(2, "beta", year: 2010, rating: nil, added: "2024-03-01", runtime: 150)
        let c = MoviesFixtures.movie(3, "Gamma", year: 2000, rating: "4", added: nil, runtime: nil)
        let all = [b, c, a]
        XCTAssertEqual(MovieSort.titleAscending.sorted(all).map(\.id), [1, 2, 3])
        XCTAssertEqual(MovieSort.titleDescending.sorted(all).map(\.id), [3, 2, 1])
        XCTAssertEqual(MovieSort.ratingDescending.sorted(all).map(\.id), [1, 3, 2], "unrated last")
        XCTAssertEqual(MovieSort.ratingAscending.sorted(all).map(\.id), [3, 1, 2], "unrated last")
        XCTAssertEqual(MovieSort.runtimeDescending.sorted(all).map(\.id), [2, 1, 3])
        XCTAssertEqual(MovieSort.runtimeAscending.sorted(all).map(\.id), [1, 2, 3])
        XCTAssertEqual(MovieSort.yearDescending.sorted(all).map(\.id), [2, 3, 1])
        XCTAssertEqual(MovieSort.yearAscending.sorted(all).map(\.id), [1, 3, 2])
        XCTAssertEqual(MovieSort.addedDescending.sorted(all).map(\.id), [2, 1, 3])
        XCTAssertEqual(MovieSort.addedAscending.sorted(all).map(\.id), [1, 2, 3])
    }

    func testDefaultSortIsAddedOnlyWhenTheListHasDates() {
        // Bug 13: "Added" on a list without dates gave an arbitrary order.
        let dated = [MoviesFixtures.movie(1, "A", added: "2024-01-01")]
        let undated = [MoviesFixtures.movie(1, "A"), MoviesFixtures.movie(2, "B")]
        XCTAssertEqual(MovieSort.defaultSort(for: dated), .addedDescending)
        XCTAssertEqual(MovieSort.defaultSort(for: undated), .ratingDescending)
        XCTAssertEqual(MovieSort.defaultSort(for: []), .addedDescending)
    }

    func testFilterMatchesTitleOverviewYearDirectorsAndCast() throws {
        let movies = try NowMoviesFormat.decodeList(Data(MoviesFixtures.seen2025.utf8))
        func ids(_ q: String) -> [Int] { movies.filter { MovieFilter.matches($0, query: q) }.map(\.id).sorted() }
        XCTAssertEqual(ids("matrix"), [603])
        XCTAssertEqual(ids("TRUTH"), [603])
        XCTAssertEqual(ids("1985"), [105])
        XCTAssertEqual(ids("wachowski"), [603])
        XCTAssertEqual(ids("keanu"), [603, 9999])
        XCTAssertEqual(ids(""), [105, 603, 9999])
        XCTAssertEqual(ids("zzz"), [])
    }

    func testIMDbInputIsRecognised() {
        XCTAssertEqual(MovieInput.parse("https://www.imdb.com/title/tt0133093/?ref_=nv"), .imdb("tt0133093"))
        XCTAssertEqual(MovieInput.parse("tt0133093"), .imdb("tt0133093"))
        XCTAssertEqual(MovieInput.parse("tmdb:603"), .tmdb(603))
        XCTAssertEqual(MovieInput.parse("https://www.themoviedb.org/movie/603-the-matrix"), .tmdb(603))
        XCTAssertEqual(MovieInput.parse("the matrix"), .text("the matrix"))
        XCTAssertEqual(MovieInput.parse("  "), .text(""))
    }
}
