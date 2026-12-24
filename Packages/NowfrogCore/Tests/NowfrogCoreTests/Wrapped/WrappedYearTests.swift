import Foundation
import Testing
@testable import NowfrogCore

/// nowfrog Wrapped: the year's numbers worked out from what the sections store (pure), the pages with data.
@Suite struct WrappedYearTests {
    let rome = RomeTime()

    func event(_ section: AppSection, _ kind: ActivityKind, _ item: String, _ title: String, at: Date,
               value: Decimal? = nil, origin: ActivityOrigin? = nil) -> ActivityEvent {
        ActivityEvent(section: section, kind: kind, itemId: item, title: title, at: at, value: value, origin: origin)
    }

    func track(_ id: String, _ title: String, _ artist: String) -> WrappedTrack {
        WrappedTrack(id: id, title: title, artists: [artist], durationSec: 200)
    }

    func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }

    // MARK: TV

    @Test func tvCountsOnlyTheEpisodesWatchedInTheYearAndFindsTheTopShow() {
        var doc = TVDocument()
        var bear = ShowSnapshot(id: ShowID(key: "tvmaze:1"), name: "The Bear")
        bear.runtime = 30
        bear.genres = ["Drama"]
        let other = ShowSnapshot(id: ShowID(key: "tvmaze:2"), name: "Other")
        doc.shows = ["tvmaze:1": bear, "tvmaze:2": other]
        doc.watched = [
            "tvmaze:1": ["1-1": .stamp("2026-12-20T20:00:00Z"), "1-2": .stamp("2026-12-21T20:00:00Z"),
                         "1-3": .stamp("2025-06-01T20:00:00Z"), "1-4": .flag],
            "tvmaze:2": ["1-1": .stamp("2026-12-22T21:00:00Z")],
            // not described by the document: left out
            "tvmaze:3": ["1-1": .stamp("2026-12-22T21:00:00Z")],
        ]
        var sources = WrappedSources()
        sources.tv = doc
        let y = WrappedBuilder.build(year: 2026, sources: sources, calendar: rome.calendar)
        let tv = try! #require(y.tv)
        #expect(tv.episodes == 3)
        #expect(tv.shows == 2)
        #expect(tv.minutes == 30 * 2 + Double(TVStats.defaultRuntime))
        #expect(tv.top == WrappedRanked(name: "The Bear", count: 2, minutes: 60))
        #expect(y.months[11] == 30 * 2 + Double(TVStats.defaultRuntime))
        // nothing watched in 2024
        #expect(WrappedBuilder.build(year: 2024, sources: sources, calendar: rome.calendar).tv == nil)
    }

    // MARK: Movies

    @Test func moviesCountEveryWatchInTheYearWithTopDirectorAndGenre() {
        let nolan = MoviePerson(id: 1, name: "Christopher Nolan")
        let gerwig = MoviePerson(id: 2, name: "Greta Gerwig")
        let events = [
            Movie(id: 1, title: "Oppenheimer", runtime: 180, genres: ["Drama", "History"], directors: [nolan], rating: "4.5", addedDate: "2026-03-04"),
            Movie(id: 2, title: "Tenet", runtime: 150, genres: ["Action"], directors: [nolan], rating: "3", addedDate: "2026-05-01"),
            Movie(id: 3, title: "Lady Bird", runtime: 94, genres: ["Drama"], directors: [gerwig], addedDate: "2026-05-02 10:00:00"),
            Movie(id: 4, title: "Old", runtime: 100, genres: ["Drama"], directors: [gerwig], addedDate: "2025-12-31"),
            Movie(id: 5, title: "Undated", runtime: 100),
        ]
        var sources = WrappedSources()
        sources.movieEvents = events
        let y = WrappedBuilder.build(year: 2026, sources: sources, calendar: rome.calendar)
        let m = try! #require(y.movies)
        #expect(m.films == 3)
        #expect(m.minutes == 180 + 150 + 94)
        #expect(m.topDirector == WrappedRanked(name: "Christopher Nolan", count: 2, minutes: 330))
        #expect(m.topGenre?.name == "Drama")
        #expect(m.topGenre?.count == 2)
        #expect(m.favourite == "Oppenheimer")
        #expect(y.months[2] == 180)
        #expect(y.months[4] == 150 + 94)
    }

    // MARK: Music

    @Test func musicSumsTheSecondsHeardAndRanksTracksByPlaysAndArtistsByMinutes() {
        let a = track("a", "Song A", "Artist One")
        let b = track("b", "Song B", "Artist Two")
        let c = track("c", "Song C", "artist two ")
        let jan = ms(rome.date(2026, 1, 10, 10))
        let plays = [
            WrappedPlay(startedAtMs: jan, seconds: 120, counted: true, track: a),
            WrappedPlay(startedAtMs: jan + 1000, seconds: 120, counted: true, track: a),
            WrappedPlay(startedAtMs: jan + 2000, seconds: 600, counted: true, track: b),
            WrappedPlay(startedAtMs: jan + 3000, seconds: 300, counted: true, track: c),
            // skipped: minutes count, plays do not
            WrappedPlay(startedAtMs: jan + 4000, seconds: 6, counted: false, track: a),
            // another year
            WrappedPlay(startedAtMs: ms(rome.date(2025, 12, 31, 23)), seconds: 6000, counted: true, track: b),
        ]
        var sources = WrappedSources()
        sources.plays = plays
        let y = WrappedBuilder.build(year: 2026, sources: sources, calendar: rome.calendar)
        let m = try! #require(y.music)
        #expect(abs(m.minutes - 1146.0 / 60) < 1e-9)
        #expect(m.plays == 4)
        #expect(m.tracks == 3)
        #expect(m.topTrack == WrappedRanked(name: "Song A", detail: "Artist One", count: 2, minutes: 246.0 / 60))
        // "Artist Two" and "artist two " are one artist (first artist, lower-cased and trimmed), named as first seen
        #expect(m.topArtist == WrappedRanked(name: "Artist Two", count: 2, minutes: 15))
        #expect(m.artists == 2)
        #expect(m.soundtrack.map(\.id) == ["a", "b", "c"])
        #expect(abs(y.months[0] - 1146.0 / 60) < 1e-9)
    }

    // MARK: Books

    @Test func booksCountTheOnesFinishedInTheYear() {
        func book(_ id: String, _ title: String, pages: Int, finished: Date?, status: ReadingStatus = .read, author: String = "A") -> Book {
            var b = Book(id: id)
            b.title = title
            b.pageCount = pages
            b.status = status
            b.finishedAt = finished
            b.authors = [author]
            return b
        }
        let books = [
            book("1", "Short", pages: 120, finished: rome.date(2026, 2, 1), author: "Calvino"),
            book("2", "Long", pages: 900, finished: rome.date(2026, 8, 1), author: "Calvino"),
            book("3", "Last year", pages: 300, finished: rome.date(2025, 8, 1)),
            book("4", "Reading", pages: 300, finished: nil, status: .reading),
            book("5", "Abandoned", pages: 300, finished: rome.date(2026, 8, 1), status: .abandoned),
        ]
        var sources = WrappedSources()
        sources.books = books
        let y = WrappedBuilder.build(year: 2026, sources: sources, calendar: rome.calendar)
        let b = try! #require(y.books)
        #expect(b.finished == 2)
        #expect(b.pages == 1020)
        #expect(b.longest == WrappedRanked(name: "Long", count: 900))
        #expect(b.topAuthor == WrappedRanked(name: "Calvino", count: 2))
        #expect(b.minutes == 1020 * WrappedYear.bookMinutesPerPage)
    }

    // MARK: Games

    @Test func gamesAddUpTheSessionsOfTheYear() {
        let events = [
            event(.games, .played, "g1", "Zelda", at: rome.date(2026, 4, 1, 20), value: 90),
            event(.games, .played, "g1", "Zelda", at: rome.date(2026, 4, 2, 20), value: 60),
            event(.games, .played, "g2", "Tetris", at: rome.date(2026, 4, 3, 20), value: 100),
            event(.games, .played, "g2", "Tetris", at: rome.date(2025, 4, 3, 20), value: 1000),
            event(.games, ActivityKind(rawValue: "started"), "g3", "Other", at: rome.date(2026, 4, 3, 20)),
        ]
        var sources = WrappedSources()
        sources.activity = events
        let y = WrappedBuilder.build(year: 2026, sources: sources, calendar: rome.calendar)
        let g = try! #require(y.games)
        #expect(g.minutes == 250)
        #expect(g.sessions == 3)
        #expect(g.games == 2)
        #expect(g.top == WrappedRanked(name: "Zelda", count: 2, minutes: 150))
        #expect(y.months[3] == 250)
    }

    // MARK: Life, words, world

    @Test func lifeWordsAndWorldCountOnlyWhatTheUserDidInTheYear() {
        let d = rome.date(2026, 6, 1, 12)
        var events = [
            event(.reminders, .completed, "r1", "Pay", at: d),
            event(.reminders, .completed, "r1", "Pay", at: d.addingTimeInterval(86_400)),
            event(.reminders, .completed, "r2", "Imported", at: d, origin: .import),
            event(.counters, .counted, "c1", "Coffee", at: d, value: 1),
            event(.counters, .counted, "c1", "Coffee", at: d, value: 1),
            event(.counters, .counted, "c1", "Coffee", at: d, value: -1),
            event(.counters, .counted, "c2", "Push-ups", at: d, value: 20),
            event(.notes, .created, "n1", "Locked note", at: d),
            event(.notes, .edited, "n1", "Locked note", at: d),
            event(.voiceMemos, .recorded, "v1", "Memo", at: d, value: 3),
            event(.rss, .read, "a1", "Article", at: d),
            event(.rss, .read, "a1", "Article", at: d.addingTimeInterval(10)),
            event(.rss, .read, "a2", "Article 2", at: d),
            // history from the server: counted with its real date, once per post / item
            event(.social, .published, "p1", "Post", at: d, origin: .sync),
            event(.social, .published, "p1", "Post", at: d),
            event(.social, .queued, "p2", "Queued", at: d),
            event(.shop, .sold, "s1", "Chair", at: d, value: 120),
            event(.shop, .sold, "s2", "Table", at: d, value: 80, origin: .import),
            event(.shop, .discarded, "s3", "Broken", at: d),
            // the Diary never counts
            event(.journal, .created, "j1", "Secret", at: d),
            // another year
            event(.reminders, .completed, "r3", "Old", at: rome.date(2025, 6, 1)),
        ]
        events.append(event(.notes, .created, "n2", "Idea", at: d))
        var sources = WrappedSources()
        sources.activity = events
        sources.presence = [
            PresenceSnapshot(date: "2025-12-31", takenAt: rome.date(2025, 12, 31), readings: [
                PresenceReading(platform: .instagram, status: .ok, metrics: ["followers": 50]),
            ]),
            PresenceSnapshot(date: "2026-01-02", takenAt: rome.date(2026, 1, 2), readings: [
                PresenceReading(platform: .instagram, status: .ok, metrics: ["followers": 100]),
                PresenceReading(platform: .youtube, status: .ok, metrics: ["subscribers": 10]),
            ]),
            PresenceSnapshot(date: "2026-07-01", takenAt: rome.date(2026, 7, 1), readings: [
                PresenceReading(platform: .instagram, status: .unavailable, metrics: [:]),
                PresenceReading(platform: .youtube, status: .ok, metrics: ["subscribers": 8]),
            ]),
            PresenceSnapshot(date: "2026-12-20", takenAt: rome.date(2026, 12, 20), readings: [
                PresenceReading(platform: .instagram, status: .ok, metrics: ["followers": 160]),
            ]),
        ]
        let y = WrappedBuilder.build(year: 2026, sources: sources, calendar: rome.calendar)
        let life = try! #require(y.life)
        #expect(life.remindersCompleted == 2)
        #expect(life.counted == 21)
        #expect(life.countersUsed == 2)
        #expect(life.topCounter == WrappedRanked(name: "Push-ups", count: 20))
        #expect(life.presence == [
            WrappedGrowth(platform: "Instagram", metric: "Followers", from: 100, to: 160),
            WrappedGrowth(platform: "YouTube", metric: "Subscribers", from: 10, to: 8),
        ])
        #expect(life.bestGrowth == WrappedGrowth(platform: "Instagram", metric: "Followers", from: 100, to: 160))
        let words = try! #require(y.words)
        #expect(words.notes == 2)
        #expect(words.voiceMemos == 1)
        #expect(words.voiceMinutes == 3)
        #expect(words.articlesRead == 2)
        let world = try! #require(y.world)
        #expect(world.postsPublished == 1)
        #expect(world.itemsSold == 2)
    }

    // MARK: Months, pages

    @Test func theBusiestMonthIsTheOneWithTheMostMinutes() {
        var y = WrappedYear(year: 2026)
        y.months = [10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 300, 20]
        #expect(y.busiestMonth == WrappedMonth(month: 11, minutes: 300))
        y.months = Array(repeating: 0, count: 12)
        #expect(y.busiestMonth == nil)
    }

    @Test func pagesSkipEverythingWithoutDataAndAnEmptyYearHasNone() {
        #expect(WrappedPages.pages(for: WrappedYear(year: 2026)).isEmpty)
        var y = WrappedYear(year: 2026)
        y.books = WrappedYear.Books(finished: 1, pages: 200, longest: WrappedRanked(name: "B", count: 200), topAuthor: nil)
        // one month only: no busiest month page
        y.months = [0, 300, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        #expect(WrappedPages.pages(for: y) == [.opening, .books, .closing])
        y.months[5] = 10
        y.games = WrappedYear.Games(minutes: 10, sessions: 1, games: 1, top: WrappedRanked(name: "G", count: 1, minutes: 10))
        y.world = WrappedYear.World(postsPublished: 0, itemsSold: 3)
        #expect(WrappedPages.pages(for: y) == [.opening, .books, .games, .busiestMonth, .world, .closing])
    }

    @Test func candidateYearsAreTheYearsWithDatedData() {
        var sources = WrappedSources()
        sources.movieEvents = [Movie(id: 1, title: "A", runtime: 100, addedDate: "2019-03-04")]
        sources.activity = [event(.games, .played, "g", "G", at: rome.date(2024, 1, 1, 12), value: 10),
                            event(.journal, .created, "j", "J", at: rome.date(2018, 1, 1, 12))]
        sources.plays = [WrappedPlay(startedAtMs: ms(rome.date(2025, 5, 5)), seconds: 100, counted: true, track: track("a", "A", "B"))]
        #expect(WrappedBuilder.candidateYears(sources, calendar: rome.calendar) == [2019, 2024, 2025])
    }
}
