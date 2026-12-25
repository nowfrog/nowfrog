import Foundation
import Testing
@testable import NowfrogCore

/// The widgets' second file (`sidecar.json`): what the new widgets read besides Today's snapshot, how it is built,
/// its privacy rules and the counter taps queued by a widget.
@Suite struct WidgetSidecarBuilderTests {
    let rome = calendar("Europe/Rome")

    private func book(_ id: String, cover: String = "", page: Int = 0, pages: Int = 0, status: String = "reading") throws -> Book {
        try Book(raw: ["id": .string(id), "title": .string("B\(id)"), "status": .string(status), "cover": .string(cover),
                       "lastReadingPage": .int(Int64(page)), "pageCount": .int(Int64(pages))])
    }

    private func game(_ id: String, status: String, coverUrl: String = "") -> GameRecord {
        GameRecord(raw: ["id": .string(id), "title": .string("G\(id)"), "status": .string(status),
                         "coverUrl": .string(coverUrl), "platform": .string("Switch")])
    }

    @Test func theLifeClockBecomesWeeksAndAnEnd() {
        let now = at(2026, 12, 8, 12, 0)
        let clock = LifeClock(birth: at(1990, 1, 1, 12, 0), calendar: rome, expectedYears: 80)
        let s = WidgetSidecarBuilder.build(.init(now: now, life: clock), calendar: rome).sidecar
        let life = try! #require(s.life)
        #expect(life.weekIndex == clock.currentWeekIndex(at: now))
        #expect(life.totalWeeks == clock.expectedTotalWeeks)
        #expect(abs(life.fraction(at: now) - clock.fractionLived(at: now)) < 0.0001)
        // a week later the widget moves on by itself
        let later = now.addingTimeInterval(7 * 86_400)
        #expect(life.weekIndex(at: later) == clock.currentWeekIndex(at: later))
        #expect(life.weekIndex(at: now.addingTimeInterval(-3 * 7 * 86_400)) == life.weekIndex)
    }

    @Test func theYearRingIsTheShareOfTheYearGone() {
        #expect(WidgetLife.yearFraction(at(2026, 1, 1, 0, 0), calendar: rome) == 0)
        let mid = WidgetLife.yearFraction(at(2026, 7, 2, 12, 0), calendar: rome)
        #expect(mid > 0.49 && mid < 0.51)
        #expect(WidgetLife.yearFraction(at(2026, 12, 31, 23, 59), calendar: rome) > 0.99)
    }

    @Test func timeSpentIsTodaysMinutesWithTheDailyLimit() {
        let now = at(2026, 12, 8, 21, 0)
        let today = rome.startOfDay(for: now)
        let ledger = TimeSpentLedger(entries: [
            TimeSpentEntry(category: .tv, day: today, minutes: 90),
            TimeSpentEntry(category: .games, day: today, minutes: 30),
            TimeSpentEntry(category: .music, day: today, minutes: 200),
            TimeSpentEntry(category: .tv, day: rome.date(byAdding: .day, value: -1, to: today)!, minutes: 400),
        ], calendar: rome)
        var limits = TimeLimits()
        limits.set(TimeLimit(target: .total, period: .day, minutes: 180, isOn: true))
        let s = WidgetSidecarBuilder.build(.init(now: now, timeSpent: ledger, limits: limits), calendar: rome).sidecar
        let t = try! #require(s.timeSpent)
        #expect(t.minutes == 120)          // music is not "dedicated" time
        #expect(t.tvMinutes == 90)
        #expect(t.limitMinutes == 180)
        #expect(t.top.map(\.category) == ["tv", "games"])
        #expect(t.minutes(at: now, calendar: rome) == 120)
        // tomorrow starts from zero until the app writes again
        #expect(t.minutes(at: at(2026, 12, 9, 8, 0), calendar: rome) == 0)
        #expect(t.tvMinutes(at: at(2026, 12, 9, 8, 0), calendar: rome) == 0)
    }

    @Test func anOffLimitIsNoLimit() {
        let now = at(2026, 12, 8, 21, 0)
        let ledger = TimeSpentLedger(entries: [TimeSpentEntry(category: .tv, day: rome.startOfDay(for: now), minutes: 10)],
                                     calendar: rome)
        var limits = TimeLimits()
        limits.set(TimeLimit(target: .total, period: .day, minutes: 180, isOn: false))
        let s = WidgetSidecarBuilder.build(.init(now: now, timeSpent: ledger, limits: limits), calendar: rome).sidecar
        #expect(s.timeSpent?.limitMinutes == nil)
    }

    @Test func remindersDoneTodayAreCounted() {
        let now = at(2026, 12, 8, 15, 0)
        let list = UUID()
        let rs = [
            Reminder(listId: list, title: "a", completedAt: at(2026, 12, 8, 9, 0)),
            Reminder(listId: list, title: "b", completedAt: at(2026, 12, 8, 14, 0)),
            Reminder(listId: list, title: "yesterday", completedAt: at(2026, 12, 7, 23, 0)),
            Reminder(listId: list, title: "open"),
        ]
        let s = WidgetSidecarBuilder.build(.init(now: now, reminders: rs), calendar: rome).sidecar
        #expect(s.remindersDone == 2)
        #expect(s.remindersDone(at: now, calendar: rome) == 2)
        #expect(s.remindersDone(at: at(2026, 12, 9, 9, 0), calendar: rome) == 0)
    }

    @Test func releasesAreTheNextEpisodesAndFilmsStillToCome() {
        let now = at(2026, 12, 8, 12, 0)
        var show = ShowSnapshot(id: ShowID(key: "tvmaze:1"), name: "Severance")
        show.image = ShowImage(medium: "https://img/m.jpg", original: "https://img/o.jpg")
        let soon = Episode(season: 2, number: 4, name: "Woe's Hollow", airstamp: "2026-12-10T03:00:00+01:00")
        let past = Episode(season: 2, number: 3, name: "Old", airstamp: "2026-12-07T03:00:00+01:00")
        let upcoming = [
            TVSchedule.UpcomingItem(show: show, episode: past, date: at(2026, 12, 7, 3, 0), countdown: .today),
            TVSchedule.UpcomingItem(show: show, episode: soon, date: at(2026, 12, 10, 3, 0), countdown: .today),
        ]
        let films = [Movie(id: 1, title: "Dune: Part Three", releaseDate: "2026-12-18", posterPath: "/d.jpg", backdropPath: "/db.jpg"),
                     Movie(id: 2, title: "Heat", releaseDate: "1995-12-15", posterPath: "/h.jpg"),
                     Movie(id: 3, title: "No date")]
        let built = WidgetSidecarBuilder.build(.init(now: now, upcoming: upcoming, watchlist: films, watchlistSlug: "watchlist"),
                                               calendar: rome)
        let r = built.sidecar.releases
        #expect(r.map(\.title) == ["Severance", "Dune: Part Three"])
        #expect(r[0].subtitle == "S02E04 · Woe's Hollow")
        #expect(r[0].hasTime)
        #expect(r[0].link == ItemRoute.tvShow("tvmaze:1").string)
        #expect(!r[1].hasTime)
        #expect(wall(r[1].date, rome) == "2026-12-18 00:00")
        #expect(r[1].link == ItemRoute.movie(1, list: "watchlist").string)
        #expect(r[0].backdrop != nil && r[1].image != nil)
        #expect(built.images.contains { $0.source == .moviePoster("/d.jpg") })
        #expect(built.images.contains { $0.source == .url("https://img/o.jpg") })
    }

    @Test func theBacklogMixesUnplayedGamesAndTheWatchlist() {
        let now = at(2026, 12, 8, 12, 0)
        let games = [game("1", status: "backlog"), game("2", status: "playing"), game("3", status: "backlog", coverUrl: "https://c/3.jpg")]
        let films = [Movie(id: 7, title: "Heat", posterPath: "/h.jpg")]
        let s = WidgetSidecarBuilder.build(.init(now: now, watchlist: films, watchlistSlug: "watchlist", games: games),
                                           calendar: rome).sidecar
        #expect(s.backlog.map(\.title) == ["G1", "Heat", "G3"])
        #expect(s.backlog.map(\.kind) == [.game, .movie, .game])
    }

    @Test func theShelfHoldsTheBooksBeingRead() throws {
        let now = at(2026, 12, 8, 12, 0)
        let books = [try book("1", cover: "c.jpg", page: 50, pages: 200), try book("2")]
        let s = WidgetSidecarBuilder.build(.init(now: now, books: books), calendar: rome).sidecar
        #expect(s.shelf.map(\.title) == ["B1", "B2"])
        #expect(s.shelf[0].progress == 0.25)
        #expect(s.shelf[0].image != nil)
        #expect(s.shelf[1].image == nil)
    }

    @Test func nowPlayingKeepsOnlyWhatTheWidgetShows() {
        let now = at(2026, 12, 8, 12, 0)
        let track = Track(id: "t1", title: "Teardrop", artists: ["Massive Attack"], durationSec: 330, artworkUrl: "https://a/t.jpg")
        let built = WidgetSidecarBuilder.build(.init(now: now, nowPlaying: .init(track: track, isPlaying: true)), calendar: rome)
        let p = try! #require(built.sidecar.nowPlaying)
        #expect(p.title == "Teardrop")
        #expect(p.artist == "Massive Attack")
        #expect(p.isPlaying)
        #expect(p.link == OpenLinkText.section(.music))
        #expect(built.images.contains { $0.source == .url("https://a/t.jpg") })
    }

    @Test func theSidecarListsItsPictures() {
        let now = at(2026, 12, 8, 12, 0)
        let films = [Movie(id: 7, title: "Heat", posterPath: "/h.jpg")]
        let built = WidgetSidecarBuilder.build(.init(now: now, watchlist: films, watchlistSlug: "w"), calendar: rome)
        #expect(built.sidecar.imageNames == Set(built.images.map(\.name)))
        // the app keeps every picture either file uses
        let stale = WidgetImages.stale(existing: ["a.jpg"] + Array(built.sidecar.imageNames), keep: built.sidecar.imageNames)
        #expect(stale == ["a.jpg"])
    }

    @Test func itRoundTripsAndToleratesOldOrDamagedFiles() throws {
        let now = at(2026, 12, 8, 12, 0)
        let films = [Movie(id: 7, title: "Heat", posterPath: "/h.jpg")]
        let s = WidgetSidecarBuilder.build(.init(now: now, watchlist: films, watchlistSlug: "w"), calendar: rome).sidecar
        #expect(WidgetSidecar.decode(try s.encoded()) == s)
        #expect(WidgetSidecar.decode(Data("{\"version\":1,\"generatedAt\":0}".utf8))?.backlog == [])
        #expect(WidgetSidecar.decode(Data("{\"version\":99,\"generatedAt\":0}".utf8)) == nil)
        #expect(WidgetSidecar.decode(Data("nope".utf8)) == nil)
    }
}

@Suite struct WidgetSidecarPrivacyTests {
    @Test func privateSectionsNeverSurviveAReadOrAWrite() {
        var s = WidgetSidecar(generatedAt: Date(timeIntervalSince1970: 0))
        s.backlog = [
            WidgetItem(id: "1", kind: .game, title: "ok", link: ItemRoute.game("1").string),
            WidgetItem(id: "p", kind: .game, title: "photo", link: ItemRoute.explorePhoto("p").string),
            WidgetItem(id: "b", kind: .book, title: "wrong kind", link: ItemRoute.book("b").string),
        ]
        s.shelf = [WidgetItem(id: "j", kind: .book, title: "diary", link: "nowfrog://open/journal")]
        s.releases = [WidgetRelease(id: "f", kind: .movie, title: "money", subtitle: "", date: Date(), hasTime: false,
                                    link: ItemRoute.financeHolding(UUID()).string)]
        s.ticker = [WidgetTickerRow(id: "x", platform: "X", label: "Followers", value: 1, delta: nil, spark: [],
                                    link: ItemRoute.smileMedia("k").string)]
        s.nowPlaying = WidgetNowPlaying(title: "t", artist: "a", isPlaying: true, link: "nowfrog://open/photos")
        let clean = WidgetSidecarPrivacy.sanitized(s)
        #expect(clean.backlog.map(\.title) == ["ok"])
        #expect(clean.shelf.isEmpty)
        #expect(clean.releases.isEmpty)
        #expect(clean.ticker.isEmpty)
        #expect(clean.nowPlaying == nil)
    }

    @Test func theFileHasNoPlaceForPrivateData() throws {
        // the sidecar's keys: nothing from the Diary, Photos or Finance (amounts) can be written
        let s = WidgetSidecar(generatedAt: Date(timeIntervalSince1970: 0))
        let json = String(decoding: try s.encoded(), as: UTF8.self).lowercased()
        for word in ["journal", "diary", "photo", "finance", "amount", "balance", "price", "birth"] {
            #expect(!json.contains(word), "sidecar mentions \(word)")
        }
    }
}

@Suite struct WidgetCounterTapTests {
    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("taps-\(UUID().uuidString)", isDirectory: true)
        return url
    }

    @Test func tapsQueueAndAddUpPerCounterForTheDay() throws {
        let rome = calendar("Europe/Rome")
        let q = WidgetCounterTapQueue(directory: tempDir())
        let water = UUID(), coffee = UUID()
        try q.enqueue(water, at: at(2026, 12, 8, 9, 0))
        try q.enqueue(water, at: at(2026, 12, 8, 10, 0))
        try q.enqueue(coffee, at: at(2026, 12, 8, 11, 0))
        try q.enqueue(water, at: at(2026, 12, 7, 23, 0))
        #expect(q.pending().count == 4)
        #expect(q.pendingDeltas(on: at(2026, 12, 8, 12, 0), calendar: rome) == [water: 2, coffee: 1])
        let first = q.pending()[0]
        #expect(first.tap.counter == water)
        #expect(wall(first.tap.at, rome) == "2026-12-07 23:00")   // oldest first
        q.remove(first.url)
        #expect(q.pending().count == 3)
    }

    @Test func damagedTapFilesAreDropped() throws {
        let dir = tempDir()
        let q = WidgetCounterTapQueue(directory: dir)
        try q.enqueue(UUID())
        try Data("x".utf8).write(to: dir.appendingPathComponent("0-bad.json"))
        #expect(q.pending().count == 1)
        q.removeUnreadable()
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).count == 1)
    }

    @Test func theStoreRecordsATapAtTheMomentItWasMade() async throws {
        let rome = calendar("Europe/Rome")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("counters-\(UUID().uuidString)")
        let clock = TestClock(at(2026, 12, 9, 8, 0))
        let store = CounterStore(directory: dir, now: clock.closure, calendar: rome)
        let c = try await store.create(name: "Water", symbol: "drop", colorHex: "#3D7BFF", dailyGoal: 8)
        // tapped in the widget last night, applied when the app opens this morning
        let tapped = at(2026, 12, 8, 22, 30)
        let after = try await store.add(1, to: c.id, at: tapped)
        #expect(after.events.last?.at == tapped)
        #expect(CounterStats.today(after.events, now: at(2026, 12, 8, 23, 0), calendar: rome) == 1)
        #expect(CounterStats.today(after.events, now: clock.now, calendar: rome) == 0)
        // without a time it is now, as before
        let now = try await store.add(1, to: c.id)
        #expect(now.events.last?.at == clock.now)
    }
}
