import Foundation
import Testing
@testable import NowfrogCore

/// Time spent consuming content: sources → ledger → totals, share of life, grid heat, this week, limits.
@Suite struct TimeSpentSourcesTests {
    let rome = RomeTime()

    @Test func tvCountsEveryWatchedEpisodeWithTheShowRuntimeAndDatesTheRealOnes() {
        var doc = TVDocument()
        var show = ShowSnapshot(id: ShowID(key: "tvmaze:1"), name: "Show")
        show.runtime = 30
        var noRuntime = ShowSnapshot(id: ShowID(key: "tvmaze:2"), name: "Other")
        noRuntime.runtime = nil
        doc.shows = ["tvmaze:1": show, "tvmaze:2": noRuntime]
        doc.watched = [
            "tvmaze:1": ["1-1": .stamp("2026-12-20T20:00:00Z"), "1-2": .flag, "1-3": .stamp("2020-01-01")],
            "tvmaze:2": ["1-1": .stamp("2026-12-21T21:00:00Z")],
            // a show the document does not describe is not counted (as TVStats.minutesWatched)
            "tvmaze:3": ["1-1": .flag],
        ]
        let entries = TimeSpentSources.tv(doc, calendar: rome.calendar)
        #expect(entries.reduce(0) { $0 + $1.minutes } == 30 * 3 + 40)
        #expect(entries.filter { $0.day == nil }.reduce(0) { $0 + $1.minutes } == 60)
        #expect(entries.contains(TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 20), minutes: 30)))
        #expect(entries.contains(TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 21), minutes: 40)))
        #expect(entries.allSatisfy { $0.category == .tv })
    }

    @Test func moviesCountEveryWatchWithItsRuntimeAndDay() {
        let a = Movie(id: 1, title: "A", runtime: 120, addedDate: "2025-03-04")
        let rewatch = Movie(id: 1, title: "A", runtime: 120, addedDate: "2026-01-02")
        let undated = Movie(id: 2, title: "B", runtime: 90)
        let unknown = Movie(id: 3, title: "C", runtime: nil, addedDate: "2026-01-02")
        let entries = TimeSpentSources.movies([a, rewatch, undated, unknown], calendar: rome.calendar)
        #expect(entries == [
            TimeSpentEntry(category: .movies, day: rome.date(2025, 3, 4), minutes: 120),
            TimeSpentEntry(category: .movies, day: rome.date(2026, 1, 2), minutes: 120),
            TimeSpentEntry(category: .movies, day: nil, minutes: 90),
        ])
    }

    @Test func gamesCountLoggedSessionsOnTheirDay() {
        let played = ActivityEvent(section: .games, kind: .played, itemId: "g1", title: "G",
                                   at: rome.date(2026, 12, 22, 23, 30), value: 95)
        let other = ActivityEvent(section: .games, kind: .completed, itemId: "g1", title: "G",
                                  at: rome.date(2026, 12, 22), value: 1)
        let tv = ActivityEvent(section: .tvShows, kind: .played, itemId: "x", title: "X", at: rome.date(2026, 12, 22), value: 50)
        let entries = TimeSpentSources.games([played, other, tv], calendar: rome.calendar)
        #expect(entries == [TimeSpentEntry(category: .games, day: rome.date(2026, 12, 22), minutes: 95)])
    }

    @Test func booksAreEstimatedFromThePagesOfFinishedBooks() {
        var read = Book(id: "b1")
        read.status = .read
        read.pageCount = 300
        read.finishedAt = rome.date(2026, 6, 1, 18)
        var undated = Book(id: "b2")
        undated.status = .read
        undated.pageCount = 100
        var reading = Book(id: "b3")
        reading.status = .reading
        reading.pageCount = 500
        var noPages = Book(id: "b4")
        noPages.status = .read
        let entries = TimeSpentSources.books([read, undated, reading, noPages], calendar: rome.calendar)
        #expect(TimeSpentSources.bookMinutesPerPage == 1.5)
        #expect(entries == [
            TimeSpentEntry(category: .books, day: rome.date(2026, 6, 1), minutes: 450),
            TimeSpentEntry(category: .books, day: nil, minutes: 150),
        ])
        #expect(TimeSpentCategory.books.isEstimate)
        #expect(!TimeSpentCategory.tv.isEstimate)
    }

    @Test func musicSumsTheSecondsListenedPerDay() {
        let ms = { (d: Date) in Int64(d.timeIntervalSince1970 * 1000) }
        let plays = [
            MusicListen(startedAtMs: ms(rome.date(2026, 12, 23, 9)), seconds: 180),
            MusicListen(startedAtMs: ms(rome.date(2026, 12, 23, 22)), seconds: 120),
            MusicListen(startedAtMs: ms(rome.date(2026, 12, 24, 0, 10)), seconds: 60),
            MusicListen(startedAtMs: ms(rome.date(2026, 12, 24, 0, 20)), seconds: 0),
        ]
        let entries = TimeSpentSources.music(plays, calendar: rome.calendar)
        #expect(entries == [
            TimeSpentEntry(category: .music, day: rome.date(2026, 12, 23), minutes: 5),
            TimeSpentEntry(category: .music, day: rome.date(2026, 12, 24), minutes: 1),
        ])
        #expect(!TimeSpentCategory.music.isDedicated)
        #expect(TimeSpentCategory.dedicated == [.tv, .movies, .games, .books, .videos, .rss])
    }

    @Test func listeningRowsComeFromThePlaysTable() async throws {
        let lib = try await MusicLibrary.open(path: ":memory:")
        let track = Track(id: "t1", title: "Song", artists: ["A"], durationSec: 200)
        try await lib.saveTrack(track)
        try await lib.recordPlay(Play(trackId: "t1", startedAt: 1_000, listenedSec: 42.5, counted: true, skipped: false))
        try await lib.recordPlay(Play(trackId: "t1", startedAt: 2_000, listenedSec: 0, counted: false, skipped: true))
        try await lib.recordPlay(Play(trackId: "t1", startedAt: 3_000, listenedSec: 10, counted: false, skipped: true))
        let rows = try await lib.listening()
        #expect(rows == [MusicListen(startedAtMs: 1_000, seconds: 42.5), MusicListen(startedAtMs: 3_000, seconds: 10)])
    }
}

@Suite struct TrackedTimeTests {
    let rome = RomeTime()

    @Test func sessionsShorterThanFiveSecondsAreIgnored() {
        var t = TrackedTime()
        let short = t.record(.rss, from: rome.date(2026, 12, 24, 10), to: rome.date(2026, 12, 24, 10, 0, 4), calendar: rome.calendar)
        #expect(!short)
        #expect(t.days.isEmpty)
        let enough = t.record(.rss, from: rome.date(2026, 12, 24, 10), to: rome.date(2026, 12, 24, 10, 0, 5), calendar: rome.calendar)
        #expect(enough)
        #expect(t.seconds(.rss, day: "2026-12-24") == 5)
    }

    @Test func dailyTotalsAddUpPerCategoryAndSplitAtMidnight() {
        var t = TrackedTime()
        t.record(.videos, from: rome.date(2026, 12, 23, 23, 50), to: rome.date(2026, 12, 24, 0, 20), calendar: rome.calendar)
        t.record(.videos, from: rome.date(2026, 12, 24, 9), to: rome.date(2026, 12, 24, 9, 10), calendar: rome.calendar)
        t.record(.rss, from: rome.date(2026, 12, 24, 9), to: rome.date(2026, 12, 24, 9, 1), calendar: rome.calendar)
        #expect(t.seconds(.videos, day: "2026-12-23") == 600)
        #expect(t.seconds(.videos, day: "2026-12-24") == 1200 + 600)
        #expect(t.seconds(.rss, day: "2026-12-24") == 60)
        let entries = TimeSpentSources.tracked(t, calendar: rome.calendar).sorted { ($0.day!, $0.category.rawValue) < ($1.day!, $1.category.rawValue) }
        #expect(entries == [
            TimeSpentEntry(category: .videos, day: rome.date(2026, 12, 23), minutes: 10),
            TimeSpentEntry(category: .rss, day: rome.date(2026, 12, 24), minutes: 1),
            TimeSpentEntry(category: .videos, day: rome.date(2026, 12, 24), minutes: 30),
        ])
    }

    @Test func backwardsOrEmptySessionsAreIgnored() {
        var t = TrackedTime()
        let backwards = t.record(.rss, from: rome.date(2026, 12, 24, 10), to: rome.date(2026, 12, 24, 9), calendar: rome.calendar)
        #expect(!backwards)
        #expect(t.days.isEmpty)
    }

    @Test func roundTripsAsJSON() throws {
        var t = TrackedTime()
        t.record(.rss, from: rome.date(2026, 12, 24, 10), to: rome.date(2026, 12, 24, 10, 30), calendar: rome.calendar)
        let data = try JSONFileStore.makeEncoder().encode(t)
        #expect(try JSONFileStore.makeDecoder().decode(TrackedTime.self, from: data) == t)
    }

    @Test func storeKeepsTheFileInTheProfileFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tracked-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let folders = LocalFolders(documents: dir.appendingPathComponent("Documents"), support: dir.appendingPathComponent("Support"))
        let store = TrackedTimeStore(folders: folders)
        #expect(try store.load() == TrackedTime())
        var t = TrackedTime()
        t.record(.videos, from: rome.date(2026, 12, 24, 10), to: rome.date(2026, 12, 24, 10, 2), calendar: rome.calendar)
        try store.save(t)
        #expect(try store.load() == t)
        #expect(store.fileURL.path.hasSuffix("Profile/time-spent.json") || store.fileURL.path.hasSuffix("Profile\\time-spent.json"))
        #expect(TrackedTimeStore.relativePath == "Profile/time-spent.json")
    }
}

@Suite struct TimeSpentLedgerTests {
    let rome = RomeTime()

    func ledger(_ entries: [TimeSpentEntry]) -> TimeSpentLedger { TimeSpentLedger(entries: entries, calendar: rome.calendar) }

    @Test func totalsIncludeUndatedAndTheDedicatedTotalLeavesMusicOut() {
        let l = ledger([
            TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 1), minutes: 60),
            TimeSpentEntry(category: .tv, day: nil, minutes: 30),
            TimeSpentEntry(category: .movies, day: rome.date(2026, 12, 2), minutes: 120),
            TimeSpentEntry(category: .music, day: rome.date(2026, 12, 2), minutes: 500),
        ])
        #expect(l.total(.tv) == 90)
        #expect(l.undated(.tv) == 30)
        #expect(l.total(.music) == 500)
        #expect(l.dedicatedTotal == 210)
        #expect(l.total(.all) == 210)
        #expect(l.total(.category(.music)) == 500)
        #expect(!l.isEmpty)
        #expect(ledger([]).isEmpty)
    }

    @Test func datedMinutesInAnIntervalSkipUndated() {
        let l = ledger([
            TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 1), minutes: 60),
            TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 1), minutes: 15),
            TimeSpentEntry(category: .games, day: rome.date(2026, 12, 3), minutes: 45),
            TimeSpentEntry(category: .tv, day: nil, minutes: 30),
        ])
        #expect(l.minutes(.all, from: rome.date(2026, 12, 1), to: rome.date(2026, 12, 2)) == 75)
        #expect(l.minutes(.all, from: rome.date(2026, 12, 1), to: rome.date(2026, 12, 4)) == 120)
        #expect(l.minutes(.category(.games), from: rome.date(2026, 11, 1), to: rome.date(2027, 1, 1)) == 45)
        #expect(l.minutes(.all, from: rome.date(2026, 12, 2), to: rome.date(2026, 12, 3)) == 0)
        #expect(l.minutes(.all, from: rome.date(2026, 12, 4), to: rome.date(2026, 12, 1)) == 0)
    }

    @Test func shareOfLifeIsTheDedicatedTimeOverTheTimeLived() {
        let birth = rome.date(2000, 1, 1)
        let now = birth.addingTimeInterval(1000 * 3600)
        let clock = LifeClock(birth: birth, calendar: rome.calendar, expectedYears: 80)
        let l = ledger([
            TimeSpentEntry(category: .tv, day: nil, minutes: 50 * 60),
            TimeSpentEntry(category: .music, day: nil, minutes: 500 * 60),
        ])
        #expect(abs(l.shareOfLife(clock: clock, now: now) - 0.05) < 1e-9)
        #expect(ledger([]).shareOfLife(clock: clock, now: birth) == 0)
    }

    @Test func yearRowNumbersPerCategory() {
        let birth = rome.date(1990, 5, 10, 8)
        let clock = LifeClock(birth: birth, calendar: rome.calendar, expectedYears: 80)
        let grid = LifeGrid(clock: clock, now: rome.date(2026, 12, 24, 12), unit: .weeks)
        let l = ledger([
            TimeSpentEntry(category: .tv, day: rome.date(2026, 5, 10), minutes: 60),   // age 36 row
            TimeSpentEntry(category: .tv, day: rome.date(2026, 5, 9), minutes: 30),    // age 35 row
            TimeSpentEntry(category: .games, day: rome.date(2026, 12, 1), minutes: 20),
            TimeSpentEntry(category: .music, day: rome.date(2026, 12, 1), minutes: 10),
            TimeSpentEntry(category: .books, day: nil, minutes: 99),
        ])
        let row36 = l.row(36, grid: grid)
        #expect(row36[.tv] == 60)
        #expect(row36[.games] == 20)
        #expect(row36[.music] == 10)
        #expect(row36[.books] == nil)
        #expect(l.row(35, grid: grid)[.tv] == 30)
        #expect(l.row(10, grid: grid).isEmpty)
    }
}

@Suite struct TimeSpentHeatTests {
    let rome = RomeTime()

    @Test func gridCellOfADateFollowsTheGridRows() {
        let clock = LifeClock(birth: rome.date(2000, 1, 1), calendar: rome.calendar, expectedYears: 80.3)
        let weeks = LifeGrid(clock: clock, now: rome.date(2026, 1, 15, 9), unit: .weeks)
        #expect(weeks.index(of: rome.date(2026, 1, 15, 9)) == weeks.currentIndex)
        #expect(weeks.index(of: rome.date(2000, 1, 1, 12)) == 0)
        #expect(weeks.index(of: rome.date(2000, 1, 8, 12)) == 1)
        #expect(weeks.index(of: rome.date(2000, 12, 31, 12)) == 51)
        #expect(weeks.index(of: rome.date(2001, 1, 1, 12)) == 52)
        #expect(weeks.index(of: rome.date(1999, 12, 31, 12)) == nil)
        let months = LifeGrid(clock: clock, now: rome.date(2026, 1, 15, 9), unit: .months)
        #expect(months.index(of: rome.date(2000, 3, 5, 12)) == 2)
        #expect(months.index(of: rome.date(2026, 1, 15, 9)) == months.currentIndex)
    }

    @Test func heatSumsEachCellAndScalesAgainstABusyCell() {
        let clock = LifeClock(birth: rome.date(2000, 1, 1), calendar: rome.calendar, expectedYears: 80.3)
        let grid = LifeGrid(clock: clock, now: rome.date(2026, 1, 15, 9), unit: .weeks)
        let l = TimeSpentLedger(entries: [
            TimeSpentEntry(category: .tv, day: rome.date(2000, 1, 1), minutes: 60),
            TimeSpentEntry(category: .movies, day: rome.date(2000, 1, 3), minutes: 120),
            TimeSpentEntry(category: .tv, day: rome.date(2000, 1, 8), minutes: 45),
            TimeSpentEntry(category: .music, day: rome.date(2000, 1, 8), minutes: 1000),
            TimeSpentEntry(category: .tv, day: nil, minutes: 5000),
            // after now: never on the grid
            TimeSpentEntry(category: .tv, day: rome.date(2030, 1, 1), minutes: 100),
        ], calendar: rome.calendar)
        let all = l.heat(grid: grid, filter: .all)
        #expect(all.minutes.count == grid.cellCount)
        #expect(all.minutes[0] == 180)
        #expect(all.minutes[1] == 45)
        #expect(all.minutes.reduce(0, +) == 225)
        #expect(all.level(0) == 1)
        #expect(all.level(1) > 0 && all.level(1) < 1)
        #expect(all.level(2) == 0)
        #expect(all.bucket(0, of: 4) == 4)
        #expect(all.bucket(2, of: 4) == 0)
        #expect(all.bucket(1, of: 4) >= 1)
        let tv = l.heat(grid: grid, filter: .category(.tv))
        #expect(tv.minutes[0] == 60)
        #expect(l.heat(grid: grid, filter: .category(.music)).minutes[1] == 1000)
    }

    @Test func oneHugeWeekDoesNotWashOutTheRest() {
        // the reference is a high percentile of the busy cells, not the maximum
        let busy = (0..<20).map { Double($0 == 0 ? 10_000 : 100) }
        let heat = TimeSpentHeat(minutes: busy + Array(repeating: 0, count: 10))
        #expect(heat.level(0) == 1)
        #expect(heat.level(1) == 1)
        #expect(heat.level(25) == 0)
        #expect(TimeSpentHeat(minutes: [0, 0]).level(0) == 0)
    }
}

@Suite struct TimeSpentWeekTests {
    let rome = RomeTime()

    @Test func thisWeekAgainstTheSameDaysOfThePreviousEightWeeks() {
        // Thursday 24 December 2026; the week began on Monday 21
        let now = rome.date(2026, 12, 24, 18)
        var entries = [
            TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 21), minutes: 300),
            TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 24), minutes: 60),
            TimeSpentEntry(category: .games, day: rome.date(2026, 12, 22), minutes: 120),
        ]
        // eight previous weeks: 120 min of TV on each Tuesday, 600 on each Sunday (after Thursday: full week only)
        for w in 1...8 {
            entries.append(TimeSpentEntry(category: .tv, day: rome.calendar.date(byAdding: .day, value: -7 * w + 1, to: rome.date(2026, 12, 21))!, minutes: 120))
            entries.append(TimeSpentEntry(category: .tv, day: rome.calendar.date(byAdding: .day, value: -7 * w + 6, to: rome.date(2026, 12, 21))!, minutes: 600))
        }
        // nine weeks ago: outside the average
        entries.append(TimeSpentEntry(category: .tv, day: rome.date(2026, 10, 20), minutes: 9999))
        let l = TimeSpentLedger(entries: entries, calendar: rome.calendar)
        let tv = l.week(.category(.tv), now: now)
        #expect(tv.minutes == 360)
        #expect(tv.averageWeek == 720)
        #expect(tv.averageSoFar == 120)
        #expect(tv.change == 2)
        let games = l.week(.category(.games), now: now)
        #expect(games.minutes == 120)
        #expect(games.averageWeek == 0)
        #expect(games.change == nil)
        #expect(l.week(.all, now: now).minutes == 480)
        #expect(TimeSpentFormat.change(tv) == "+200%")
        #expect(TimeSpentFormat.change(games) == "new")
        #expect(TimeSpentFormat.change(TimeSpentWeek(minutes: 0, averageWeek: 0, averageSoFar: 0)) == nil)
        #expect(TimeSpentFormat.change(TimeSpentWeek(minutes: 30, averageWeek: 100, averageSoFar: 40)) == "−25%")
        #expect(TimeSpentFormat.change(TimeSpentWeek(minutes: 40, averageWeek: 100, averageSoFar: 40)) == "±0%")
    }
}

@Suite struct TimeSpentFormatTests {
    @Test func spanOfLife() {
        let day = 1440.0
        #expect(TimeSpentFormat.span(0) == "0 min")
        #expect(TimeSpentFormat.span(42) == "42 min")
        #expect(TimeSpentFormat.span(125) == "2 h 5 min")
        #expect(TimeSpentFormat.span(180) == "3 h")
        #expect(TimeSpentFormat.span(day * 5 + 180) == "5d 3h")
        #expect(TimeSpentFormat.span(day * 5) == "5d")
        #expect(TimeSpentFormat.span(day * 70) == "2m 9d")
        #expect(TimeSpentFormat.span(day * 365.2425 + day * 61) == "1y 2m")
        #expect(TimeSpentFormat.span(day * 365.2425 * 2) == "2y")
    }

    @Test func hoursAndDays() {
        #expect(TimeSpentFormat.hours(0) == "0 h")
        #expect(TimeSpentFormat.hours(40) == "40 min")
        #expect(TimeSpentFormat.hours(90) == "1.5 h")
        #expect(TimeSpentFormat.hours(14 * 60 + 10) == "14 h")
        #expect(TimeSpentFormat.hours(1234 * 60) == "1,234 h")
        #expect(TimeSpentFormat.days(1440 * 41.26) == "41.3 days")
        #expect(TimeSpentFormat.days(1440) == "1 day")
        #expect(TimeSpentFormat.days(1440 * 120) == "120 days")
        #expect(TimeSpentFormat.amount(30, .tv) == "30 min")
        #expect(TimeSpentFormat.amount(600, .books) == "~10 h")
        #expect(TimeSpentFormat.amount(1440 * 3, .tv) == "3 days · 72 h")
        #expect(TimeSpentFormat.percent(0.0312) == "3.1%")
        #expect(TimeSpentFormat.percent(0.0004) == "0.04%")
    }
}

@Suite struct TimeLimitTests {
    let rome = RomeTime()

    @Test func everyLimitIsOffByDefault() {
        let limits = TimeLimits()
        #expect(limits.all.count == (TimeSpentCategory.allCases.count + 1) * 2)
        #expect(limits.all.allSatisfy { !$0.isOn })
        #expect(limits.active.isEmpty)
        #expect(limits.limit(.total, .day).minutes > 0)
    }

    @Test func settingALimitKeepsTheOthers() {
        var limits = TimeLimits()
        limits.set(TimeLimit(target: .category(.tv), period: .day, minutes: 90, isOn: true))
        #expect(limits.limit(.category(.tv), .day) == TimeLimit(target: .category(.tv), period: .day, minutes: 90, isOn: true))
        #expect(limits.active.map(\.id) == ["tv.day"])
        #expect(TimeLimit(target: .total, period: .week, minutes: 1, isOn: false).id == "total.week")
        let data = try! JSONFileStore.makeEncoder().encode(limits)
        #expect(try! JSONFileStore.makeDecoder().decode(TimeLimits.self, from: data) == limits)
    }

    @Test func crossingNotifiesOncePerPeriod() {
        let calendar = rome.calendar
        var limits = TimeLimits()
        limits.set(TimeLimit(target: .category(.tv), period: .day, minutes: 60, isOn: true))
        limits.set(TimeLimit(target: .total, period: .week, minutes: 120, isOn: true))
        limits.set(TimeLimit(target: .category(.music), period: .day, minutes: 10, isOn: true))
        var memory = TimeLimitMemory()

        let under = TimeSpentLedger(entries: [TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 24), minutes: 59)], calendar: calendar)
        #expect(TimeLimitCheck.crossings(limits, ledger: under, now: rome.date(2026, 12, 24, 20), memory: &memory).isEmpty)

        let over = TimeSpentLedger(entries: [
            TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 24), minutes: 61),
            TimeSpentEntry(category: .games, day: rome.date(2026, 12, 21), minutes: 70),
            TimeSpentEntry(category: .music, day: rome.date(2026, 12, 24), minutes: 5),
        ], calendar: calendar)
        let alerts = TimeLimitCheck.crossings(limits, ledger: over, now: rome.date(2026, 12, 24, 20), memory: &memory)
        #expect(alerts.map(\.limit.id).sorted() == ["total.week", "tv.day"])
        let tv = alerts.first { $0.limit.id == "tv.day" }!
        #expect(tv.used == 61)
        #expect(tv.title == "TV Shows: daily limit reached")
        #expect(tv.body == "1 h 1 min of TV Shows today, over your 1 h limit.")
        #expect(tv.identifier == "timespent.limit.tv.day.2026-12-24")
        let total = alerts.first { $0.limit.id == "total.week" }!
        #expect(total.title == "Weekly limit reached")
        #expect(total.body == "2 h 11 min this week, over your 2 h limit.")

        // same period: no second notification
        #expect(TimeLimitCheck.crossings(limits, ledger: over, now: rome.date(2026, 12, 24, 23), memory: &memory).isEmpty)

        // the next day the daily limit can fire again, the weekly one not
        let nextDay = TimeSpentLedger(entries: [
            TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 25), minutes: 80),
            TimeSpentEntry(category: .games, day: rome.date(2026, 12, 21), minutes: 70),
        ], calendar: calendar)
        let again = TimeLimitCheck.crossings(limits, ledger: nextDay, now: rome.date(2026, 12, 25, 10), memory: &memory)
        #expect(again.map(\.limit.id) == ["tv.day"])
    }

    @Test func changingTheLimitArmsItAgain() {
        var limits = TimeLimits()
        limits.set(TimeLimit(target: .category(.tv), period: .day, minutes: 60, isOn: true))
        var memory = TimeLimitMemory()
        let l = TimeSpentLedger(entries: [TimeSpentEntry(category: .tv, day: rome.date(2026, 12, 24), minutes: 100)], calendar: rome.calendar)
        let now = rome.date(2026, 12, 24, 20)
        #expect(TimeLimitCheck.crossings(limits, ledger: l, now: now, memory: &memory).count == 1)
        limits.set(TimeLimit(target: .category(.tv), period: .day, minutes: 90, isOn: true))
        #expect(TimeLimitCheck.crossings(limits, ledger: l, now: now, memory: &memory).count == 1)
        limits.set(TimeLimit(target: .category(.tv), period: .day, minutes: 120, isOn: true))
        #expect(TimeLimitCheck.crossings(limits, ledger: l, now: now, memory: &memory).isEmpty)
        // off: never
        limits.set(TimeLimit(target: .category(.tv), period: .day, minutes: 30, isOn: false))
        #expect(TimeLimitCheck.crossings(limits, ledger: l, now: now, memory: &memory).isEmpty)
    }
}

@Suite struct TimeSpentCompositionTests {
    let rome = RomeTime()

    @Test func theTimeLivedSplitsIntoSleepContentAndTheRest() {
        let birth = rome.date(2000, 1, 1)
        let now = birth.addingTimeInterval(1200 * 3600)
        let clock = LifeClock(birth: birth, calendar: rome.calendar, expectedYears: 80)
        let l = TimeSpentLedger(entries: [
            TimeSpentEntry(category: .tv, day: nil, minutes: 60 * 60),
            TimeSpentEntry(category: .books, day: nil, minutes: 12 * 60),
            TimeSpentEntry(category: .music, day: nil, minutes: 600 * 60),
        ], calendar: rome.calendar)
        let c = TimeSpentComposition.make(ledger: l, clock: clock, now: now)
        #expect(c.lived == 1200 * 60)
        #expect(c.slices.map(\.kind) == [.sleep, .category(.tv), .category(.books), .rest])
        // 7.5 hours of sleep a day
        #expect(TimeSpentComposition.sleepHoursPerDay == 7.5)
        #expect(c.slices[0].minutes == 375 * 60)
        #expect(c.slices[0].isEstimate)
        #expect(c.slices[1].share == 0.05)
        #expect(!c.slices[1].isEstimate)
        #expect(c.slices[2].isEstimate)
        #expect(c.slices[3].minutes == (1200 - 375 - 72) * 60)
        #expect(abs(c.slices.reduce(0) { $0 + $1.share } - 1) < 1e-9)
        #expect(c.content == 72 * 60)
        #expect(abs(c.contentShare - 0.06) < 1e-9)
        #expect(c.music == 600 * 60)
        #expect(c.musicShare == 0.5)
        // the bar: only sleep, content and the rest (yours); music is never a segment
        #expect(c.bar.map(\.kind) == [.sleep, .content, .yours])
        #expect(c.bar[1].minutes == 72 * 60)
        #expect(abs(c.bar[2].share - (1200 - 375 - 72) / 1200.0) < 1e-9)
        #expect(abs(c.bar.reduce(0) { $0 + $1.share } - 1) < 1e-9)
    }

    @Test func withoutContentTheBarHasNoContentSegment() {
        let birth = rome.date(2000, 1, 1)
        let clock = LifeClock(birth: birth, calendar: rome.calendar, expectedYears: 80)
        let l = TimeSpentLedger(entries: [TimeSpentEntry(category: .music, day: nil, minutes: 60)], calendar: rome.calendar)
        let c = TimeSpentComposition.make(ledger: l, clock: clock, now: birth.addingTimeInterval(240 * 3600))
        #expect(c.bar.map(\.kind) == [.sleep, .yours])
    }

    @Test func contentNeverPushesTheRestBelowZero() {
        let birth = rome.date(2000, 1, 1)
        let now = birth.addingTimeInterval(100 * 3600)
        let clock = LifeClock(birth: birth, calendar: rome.calendar, expectedYears: 80)
        let l = TimeSpentLedger(entries: [TimeSpentEntry(category: .games, day: nil, minutes: 90 * 60)], calendar: rome.calendar)
        let c = TimeSpentComposition.make(ledger: l, clock: clock, now: now)
        #expect(c.slices.last?.kind == .rest)
        #expect(c.slices.last?.minutes == 0)
        #expect(c.slices.allSatisfy { $0.minutes >= 0 })
    }
}

@Suite struct TimeSpentInsightTests {
    func composition(content share: Double) -> TimeSpentComposition {
        let lived = 1_000_000.0
        return TimeSpentComposition(lived: lived, slices: [
            .init(kind: .sleep, minutes: lived / 3, share: 1.0 / 3),
            .init(kind: .category(.tv), minutes: lived * share, share: share),
            .init(kind: .rest, minutes: lived * (2.0 / 3 - share), share: 2.0 / 3 - share),
        ], music: 0, musicShare: 0)
    }

    @Test func aQuieterWeekGetsThePositiveLine() {
        let week = TimeSpentWeek(minutes: 30, averageWeek: 600, averageSoFar: 100)
        #expect(TimeSpentInsights.line(composition(content: 0.06), week: week) == "70% less than usual this week. That time was yours.")
    }

    @Test func otherwiseWhatIsStillYours() {
        let week = TimeSpentWeek(minutes: 200, averageWeek: 600, averageSoFar: 100)
        #expect(TimeSpentInsights.line(composition(content: 0.032), week: week) == "The other 96.8% is yours.")
        // a slight dip is not celebrated
        let dip = TimeSpentWeek(minutes: 98, averageWeek: 600, averageSoFar: 100)
        #expect(TimeSpentInsights.line(composition(content: 0.031), week: dip) == "The other 96.9% is yours.")
        let none = TimeSpentWeek(minutes: 50, averageWeek: 0, averageSoFar: 0)
        #expect(TimeSpentInsights.line(composition(content: 0.031), week: none) == "The other 96.9% is yours.")
        #expect(TimeSpentInsights.line(composition(content: 0), week: dip) == nil)
    }
}
