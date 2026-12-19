import Foundation
import XCTest
@testable import NowfrogCore

/// The Play Time screen: weeks, months, years and all time, going back through past periods.
final class GamePlayPeriodsTests: XCTestCase {
    private typealias Period = GameStats.PlayPeriod

    private func calendar(_ zone: String = "Europe/Rome", firstWeekday: Int = 2) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        c.firstWeekday = firstWeekday
        return c
    }

    private var cal: Calendar { calendar() }

    private func played(_ id: String, _ minutes: Int, _ at: Date, title: String? = nil) -> ActivityEvent {
        ActivityEvent(section: .games, kind: .played, itemId: id, title: title ?? id.uppercased(), at: at, value: Decimal(minutes))
    }

    private func log(_ events: [ActivityEvent], _ calendar: Calendar? = nil) -> GameStats.PlayLog {
        GameStats.PlayLog(events, calendar: calendar ?? cal)
    }

    private func days(_ p: Period, _ c: Calendar) -> [String] { [wall(p.start, c), wall(p.end, c)] }

    // MARK: Periods

    func testWeeksStartOnMondayWhateverTheCalendarSays() {
        for first in [1, 2, 7] {
            let c = calendar(firstWeekday: first)
            let sunday = Period.containing(at(2026, 12, 20, 23, 59, c), .week, calendar: c)
            XCTAssertEqual(days(sunday, c), ["2026-12-14 00:00", "2026-12-21 00:00"])
            XCTAssertEqual(Period.containing(at(2026, 12, 14, 0, 0, c), .week, calendar: c), sunday, "Monday midnight")
            XCTAssertEqual(days(Period.containing(at(2026, 12, 21, 0, 0, c), .week, calendar: c), c)[0], "2026-12-21 00:00")
        }
    }

    func testMonthAndYearBoundaries() {
        let newYear = at(2026, 1, 1, 0, 0, cal)
        let before = newYear.addingTimeInterval(-1)
        XCTAssertEqual(days(.containing(newYear, .month, calendar: cal), cal), ["2026-01-01 00:00", "2026-02-01 00:00"])
        XCTAssertEqual(days(.containing(before, .month, calendar: cal), cal), ["2025-12-01 00:00", "2026-01-01 00:00"])
        XCTAssertEqual(days(.containing(newYear, .year, calendar: cal), cal), ["2026-01-01 00:00", "2027-01-01 00:00"])
        XCTAssertEqual(days(.containing(before, .year, calendar: cal), cal), ["2025-01-01 00:00", "2026-01-01 00:00"])
        XCTAssertEqual(days(.containing(before, .week, calendar: cal), cal), ["2025-12-29 00:00", "2026-01-05 00:00"],
                       "a week may span two years")
        XCTAssertFalse(Period.containing(before, .year, calendar: cal).contains(newYear), "the end is not included")
        XCTAssertTrue(Period.containing(newYear, .all, calendar: cal).contains(.distantPast))
    }

    func testDaylightSavingDaysAreWholeDays() {
        // Rome: 29 March 2026 lasts 23 hours, 25 October 2026 lasts 25.
        for (month, day, hours) in [(3, 29, 23), (10, 25, 25)] {
            let d = Period.containing(at(2026, month, day, 12, 0, cal), .day, calendar: cal)
            XCTAssertEqual(d.end.timeIntervalSince(d.start), Double(hours) * 3600)
            let s = log([played("a", 30, d.start), played("a", 20, d.end.addingTimeInterval(-60)), played("a", 7, d.end)])
                .summary(.containing(d.start, .week, calendar: cal), now: at(2027, 1, 1, 12, 0, cal))
            XCTAssertEqual(s.bars.map(\.minutes), [0, 0, 0, 0, 0, 0, 50], "Sunday is the last day of its week")
            XCTAssertEqual(s.bars.map(\.period.start), s.bars.map { cal.startOfDay(for: $0.period.start) })
        }
    }

    func testTheTimeZoneDecidesTheDay() {
        let e = played("a", 30, at(2026, 12, 31, 23, 30, cal))
        let now = at(2027, 6, 1, 12, 0, cal)
        for (zone, year) in [("Europe/Rome", 2026), ("Asia/Tokyo", 2027)] {
            let c = calendar(zone)
            let l = log([e], c)
            let s = l.summary(.containing(e.at, .year, calendar: c), now: now)
            XCTAssertEqual(c.component(.year, from: s.period.start), year, zone)
            XCTAssertEqual(s.minutes, 30, zone)
        }
    }

    // MARK: Going back and forward

    func testPreviousAndNextStopAtTheDataAndAtNow() {
        let now = at(2026, 12, 19, 18, 0, cal)
        let l = log([played("a", 30, at(2026, 9, 30, 23, 0, cal)), played("a", 30, now)])
        var p = Period.containing(now, .month, calendar: cal)
        XCTAssertNil(l.next(p, now: now))
        var seen: [String] = []
        while let before = l.previous(p) {
            XCTAssertEqual(l.next(before, now: now), p, "back and forward are the same steps")
            p = before
            seen.append(String(wall(p.start, cal).prefix(7)))
        }
        XCTAssertEqual(seen, ["2026-11", "2026-10", "2026-09"], "empty months are not skipped")
        XCTAssertNil(l.previous(.all))
        XCTAssertNil(l.next(.all, now: now))
        XCTAssertNil(l.previous(.containing(now, .year, calendar: cal)), "nothing was played before this year")
        XCTAssertNil(log([]).previous(.containing(now, .week, calendar: cal)))
    }

    func testWeeksGoBackAcrossDaylightSaving() {
        let now = at(2026, 11, 4, 12, 0, cal)
        let l = log([played("a", 30, at(2026, 3, 20, 12, 0, cal))])
        var p = Period.containing(now, .week, calendar: cal)
        var count = 0
        while let before = l.previous(p) {
            XCTAssertEqual(before.end, p.start)
            XCTAssertEqual(cal.component(.weekday, from: before.start), 2)
            p = before
            count += 1
        }
        XCTAssertEqual(wall(p.start, cal), "2026-03-16 00:00")
        XCTAssertEqual(count, 33)
    }

    func testSwitchingThePeriodStaysWhereYouAre() {
        let now = at(2026, 12, 19, 18, 0, cal)
        let l = log([played("a", 30, at(2025, 5, 14, 12, 0, cal)), played("a", 30, at(2025, 5, 2, 12, 0, cal)), played("a", 30, now)])
        let may = Period.containing(at(2025, 5, 1, 12, 0, cal), .month, calendar: cal)
        XCTAssertEqual(l.switched(may, to: .year, now: now), .containing(may.start, .year, calendar: cal))
        XCTAssertEqual(l.switched(may, to: .week, now: now), .containing(at(2025, 5, 14, 12, 0, cal), .week, calendar: cal),
                       "the latest week played in that month")
        let june = Period.containing(at(2025, 6, 10, 12, 0, cal), .month, calendar: cal)
        XCTAssertEqual(l.switched(june, to: .year, now: now), .containing(june.start, .year, calendar: cal), "an empty month too")
        XCTAssertEqual(l.switched(may, to: .all, now: now), .all)
        XCTAssertEqual(l.switched(.all, to: .month, now: now), .containing(now, .month, calendar: cal))
        XCTAssertEqual(l.switched(.containing(now, .year, calendar: cal), to: .week, now: now), .containing(now, .week, calendar: cal))
    }

    // MARK: Figures

    /// Three years of play with gaps, two games sharing days, logged out of date order.
    private func longLog() -> [ActivityEvent] {
        (0..<400).map { i in
            played(["a", "b", "c"][i % 3], 5 + (i * 37) % 170, at(2024, 1, 3, 9, 0, cal).addingTimeInterval(Double((i * 7919) % 1000) * 86_400 + Double(i) * 61))
        }
    }

    func testThePartsAddUpToTheWhole() {
        let now = at(2026, 12, 31, 23, 0, cal)
        let l = log(longLog())
        let all = l.summary(.all, now: now)
        XCTAssertEqual(all.sessions, 400)
        XCTAssertEqual(all.minutes, GameStats.play(longLog(), now: now, calendar: cal).totalMinutes)
        for kind in [GameStats.PeriodKind.week, .month, .year] {
            var p: Period? = .containing(now, kind, calendar: cal)
            var minutes = 0, sessions = 0, played = 0
            while let period = p {
                let s = l.summary(period, now: now)
                XCTAssertEqual(s.bars.map(\.minutes).reduce(0, +), s.minutes)
                XCTAssertEqual(s.games.map(\.minutes).reduce(0, +), s.minutes)
                XCTAssertEqual(s.games.map(\.sessions).reduce(0, +), s.sessions)
                XCTAssertEqual(l.sessions(in: period, now: now).count, s.sessions)
                XCTAssertEqual(l.sessions(in: period, now: now).map(GameStats.minutes).reduce(0, +), s.minutes)
                minutes += s.minutes
                sessions += s.sessions
                played += s.playedDays
                p = l.previous(period)
            }
            XCTAssertEqual([minutes, sessions, played], [all.minutes, all.sessions, all.playedDays], "\(kind)")
        }
        XCTAssertEqual(all.bars.map(\.minutes).reduce(0, +), all.minutes)
    }

    func testEveryBarIsThePeriodItOpens() {
        let now = at(2026, 12, 31, 23, 0, cal)
        let l = log(longLog())
        for period in [Period.all, .containing(now, .year, calendar: cal), .containing(now, .month, calendar: cal), .containing(now, .week, calendar: cal)] {
            for bar in l.summary(period, now: now).bars {
                XCTAssertEqual(l.summary(bar.period, now: now).minutes, bar.minutes)
            }
        }
    }

    func testBarsSuitThePeriod() {
        let now = at(2026, 12, 19, 18, 0, cal)
        let l = log([played("a", 60, at(2023, 2, 28, 12, 0, cal)), played("a", 30, at(2024, 2, 29, 12, 0, cal))])
        let feb = l.summary(.containing(at(2024, 2, 1, 12, 0, cal), .month, calendar: cal), now: now)
        XCTAssertEqual(feb.bars.count, 29)
        XCTAssertEqual(feb.bars.last?.minutes, 30)
        XCTAssertEqual(Set(feb.bars.map(\.period.kind)), [.day])
        let year = l.summary(.containing(at(2023, 7, 1, 12, 0, cal), .year, calendar: cal), now: now)
        XCTAssertEqual(year.bars.map(\.minutes), [0, 60, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Set(year.bars.map(\.period.kind)), [.month])
        let all = l.summary(.all, now: now)
        XCTAssertEqual(all.bars.map { cal.component(.year, from: $0.period.start) }, [2023, 2024, 2025, 2026], "up to this year, empty ones too")
        XCTAssertEqual(all.bars.map(\.minutes), [60, 30, 0, 0])
    }

    func testGamesAreAllRankedWithTheirLatestName() {
        let now = at(2026, 12, 19, 18, 0, cal)
        var events = (0..<12).map { played("g\($0)", 10 + $0, at(2026, 12, 1 + $0, 12, 0, cal)) }
        events.append(played("g0", 100, at(2026, 11, 2, 12, 0, cal), title: "Renamed")) // logged last, played before
        let l = log(events)
        let month = l.summary(.containing(now, .month, calendar: cal), now: now)
        XCTAssertEqual(month.games.count, 12)
        XCTAssertEqual(month.games.map(\.minutes), (10...21).reversed())
        XCTAssertEqual(month.games.last?.title, "Renamed", "one name per game in every period")
        XCTAssertEqual(l.summary(.all, now: now).games, GameStats.play(events, now: now, calendar: cal).perGame)
        XCTAssertEqual(l.summary(.all, now: now).games.first?.sessions, 2)
    }

    func testAverageIsPerDayPlayed() {
        let now = at(2026, 12, 19, 18, 0, cal)
        let l = log([played("a", 60, at(2026, 12, 15, 10, 0, cal)), played("b", 30, at(2026, 12, 15, 22, 0, cal)), played("a", 31, at(2026, 12, 17, 10, 0, cal))])
        let s = l.summary(.containing(now, .week, calendar: cal), now: now)
        XCTAssertEqual(s.playedDays, 2)
        XCTAssertEqual(s.averagePerPlayedDay, 61, "121 minutes over two days, rounded")
    }

    func testEmptyPeriods() {
        let now = at(2026, 12, 19, 18, 0, cal)
        let none = log([])
        for kind in GameStats.PeriodKind.switchable {
            let s = none.summary(.containing(now, kind, calendar: cal), now: now)
            XCTAssertEqual([s.minutes, s.sessions, s.playedDays, s.averagePerPlayedDay], [0, 0, 0, 0])
            XCTAssertTrue(s.games.isEmpty)
            XCTAssertTrue(s.bars.allSatisfy { $0.minutes == 0 })
        }
        let gap = log([played("a", 30, at(2026, 10, 1, 12, 0, cal))]).summary(.containing(now, .month, calendar: cal), now: now)
        XCTAssertEqual(gap.sessions, 0)
        XCTAssertEqual(gap.bars.count, 31)
        // Events that are not sessions do not count.
        let other = ActivityEvent(section: .games, kind: .completed, itemId: "a", title: "A", at: now, value: 5)
        XCTAssertEqual(log([other]).summary(.all, now: now).sessions, 0)
    }

    /// The tiles, the Play Time screen and games_play_time show the same figures (the Worker is tested on this fixture).
    func testPeriodsMatchTheTilesAndTheConnector() throws {
        struct Fixture: Decodable {
            struct Expected: Decodable { let totalMinutes, sessions, todayMinutes, weekMinutes, monthMinutes, yearMinutes: Int }
            let now: Date
            let lines: [JSONValue]
            let expected: Expected
        }
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let f = try JSONFileStore.makeDecoder().decode(Fixture.self, from: Data(contentsOf: root.appendingPathComponent("worker/test/fixtures/games-activity.json")))
        let file = ActivityLog(directory: try makeTempDir(self))
        try FileManager.default.createDirectory(at: file.directory, withIntermediateDirectories: true)
        try Data(try f.lines.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) + "\n" }.joined().utf8).write(to: file.url)
        let l = log(try file.read().events) // a removed and a future session are among the lines
        func minutes(_ k: GameStats.PeriodKind) -> Int { l.summary(.containing(f.now, k, calendar: cal), now: f.now).minutes }
        let x = f.expected
        XCTAssertEqual([minutes(.all), minutes(.day), minutes(.week), minutes(.month), minutes(.year)],
                       [x.totalMinutes, x.todayMinutes, x.weekMinutes, x.monthMinutes, x.yearMinutes])
        XCTAssertEqual(l.summary(.all, now: f.now).sessions, x.sessions)
    }

    // MARK: Streaks

    func testStreaksKnowTheirDays() {
        let now = at(2026, 12, 19, 18, 0, cal)
        let played = [1, 2, 3, 10, 11, 12, 17, 18].map { played("a", 30, at(2026, 12, $0, 12, 0, cal)) }
        let p = GameStats.play(played, now: now, calendar: cal)
        XCTAssertEqual(p.currentStreak, 2)
        XCTAssertEqual(p.currentStreakPeriod.map { days($0, cal) }, ["2026-12-17 00:00", "2026-12-19 00:00"])
        XCTAssertEqual(p.longestStreak, 3)
        XCTAssertEqual(p.longestStreakPeriod.map { days($0, cal) }, ["2026-12-10 00:00", "2026-12-13 00:00"], "the latest of equal ones")
        XCTAssertEqual(log(played).sessions(in: try! unwrapped(p.longestStreakPeriod), now: now).count, 3)
        let none = GameStats.play([], now: now, calendar: cal)
        XCTAssertNil(none.currentStreakPeriod)
        XCTAssertNil(none.longestStreakPeriod)
    }

    // MARK: Every session

    func testEverySessionByMonthNewestFirst() {
        let now = at(2026, 12, 31, 23, 0, cal)
        let l = log(longLog())
        XCTAssertEqual(l.sessions.map(\.at), l.sessions.map(\.at).sorted(by: >))
        let months = l.months(in: .all, now: now)
        XCTAssertEqual(months.flatMap(\.sessions), l.sessions)
        XCTAssertEqual(Set(months.map(\.id)).count, months.count)
        let year = Period.containing(now, .year, calendar: cal)
        XCTAssertEqual(l.months(in: year, now: now).map(\.minutes).reduce(0, +), l.summary(year, now: now).minutes)
    }
}

/// The lists behind the numbers of the Stats page: each holds as many games as the number says.
final class GameStatsSelectionTests: XCTestCase {
    private let cal = calendar()

    private lazy var games: [GameRecord] = {
        var a = makeGame("a", "A", platform: "PC", status: .completed, rating: 9, completed: "2024-05-01", genres: ["RPG", "Indie"])
        a.favorite = true
        var b = makeGame("b", "B", platform: "PC", status: .completed, rating: 8.5, completed: "2025-02-10", genres: ["RPG", "RPG"])
        b.saveFile = "b.zip"
        var c = makeGame("c", "C", platform: "Wii", status: .backlog, genres: ["Puzzle"])
        c.playtime = GamePlaytime(story: 12, storySides: nil, completionist: 30)
        var d = makeGame("d", "D", platform: "", status: .backlog)
        d.playtime = GamePlaytime(story: 40, storySides: nil, completionist: nil)
        var e = makeGame("e", "E", platform: "Wii", status: .completed, rating: 0.5, completed: "2025", genres: ["Indie"])
        e.saveFile = "e.zip"
        let f = makeGame("f", "F", platform: "Wii", status: .completed, rating: 10, completed: "", genres: ["Indie"])
        let g = makeGame("g", "G", platform: "Wii", status: .playing, rating: 3, completed: "2025-02-11") // replaying
        let h = makeGame("h", "H", platform: "PC", status: .completed, rating: 9, completed: "2025-02-10", hidden: true, genres: ["RPG"])
        let i = makeGame("i", "I", platform: "PC", status: .backlog, rating: 9, tags: ["Secret"], genres: ["RPG"])
        let j = makeGame("j", "J", platform: "PC", status: .backlog)
        return [a, b, c, d, e, f, g, h, i, j]
    }()
    private let tags = [GameTag(id: "1", label: "Secret", hidden: true, ts: 1)]

    private func count(_ s: GameStats.Selection) -> Int { GameStats.games(games, tags: tags, in: s).count }

    func testEveryNumberHasItsGames() {
        let lib = GameStats.library(games, tags: tags, calendar: cal)
        XCTAssertEqual(count(.all), lib.counts.total)
        XCTAssertEqual(count(.status(.completed)), lib.counts.completed)
        XCTAssertEqual(count(.status(.playing)), lib.counts.playing)
        XCTAssertEqual(count(.status(.backlog)), lib.counts.backlog)
        XCTAssertEqual(count(.rated), lib.ratedCount)
        XCTAssertEqual(count(.unrated), lib.counts.total - lib.ratedCount)
        for (bucket, n) in lib.ratingBuckets.enumerated().dropFirst() { XCTAssertEqual(count(.rating(bucket)), n, "rating \(bucket)") }
        XCTAssertEqual(lib.ratingBuckets.reduce(0, +), lib.ratedCount)
        XCTAssertEqual(count(.favorites), lib.favorites)
        XCTAssertEqual(count(.withSaves), lib.withSaves)
        for p in lib.platforms { XCTAssertEqual(count(.platform(p.name)), p.count, p.name) }
        XCTAssertEqual(count(.noPlatform), lib.noPlatform)
        XCTAssertEqual(lib.platforms.map(\.count).reduce(0, +) + lib.noPlatform, lib.counts.total)
        for g in lib.genres { XCTAssertEqual(count(.genre(g.name)), g.count, g.name) }
        XCTAssertEqual(count(.noGenre), lib.noGenre)
        for y in lib.completedPerYear {
            XCTAssertEqual(count(.completedYear(y.year)), y.count, "\(y.year)")
            let months = GameStats.completedPerMonth(games, tags: tags, year: y.year)
            for (i, n) in months.enumerated() { XCTAssertEqual(count(.completedMonth(year: y.year, month: i + 1)), n, "\(y.year)-\(i + 1)") }
        }
        XCTAssertEqual(count(.completedUndated), lib.completedUndated)
        XCTAssertEqual(lib.completedPerYear.map(\.count).reduce(0, +) + lib.completedUndated, lib.counts.completed)
    }

    func testTheExpectedFigures() {
        let lib = GameStats.library(games, tags: tags, calendar: cal)
        XCTAssertEqual(lib.counts, GameCounts(total: 8, playing: 1, completed: 4, backlog: 3))
        XCTAssertEqual(lib.genres.first { $0.name == "RPG" }?.count, 2, "a genre listed twice in one game is one game")
        XCTAssertEqual(lib.completedPerYear.map(\.count), [1, 2])
        XCTAssertEqual(GameStats.completedPerMonth(games, tags: tags, year: 2025).reduce(0, +), 1, "a bare year has no month")
        XCTAssertEqual([lib.noPlatform, lib.noGenre, lib.completedUndated], [1, 3, 1])
        XCTAssertEqual([lib.favorites, lib.withSaves], [1, 2])
        XCTAssertEqual(lib.ratingBuckets[1], 1)
        XCTAssertEqual(lib.ratingBuckets[9], 2)
    }

    func testBacklogHoursAreThoseOfTheListedGames() {
        let lib = GameStats.library(games, tags: tags, calendar: cal)
        let listed = GameStats.games(games, tags: tags, in: .backlogHours)
        XCTAssertEqual(listed.map(\.id), ["d", "c"], "longest first; a game without a time adds no hours")
        XCTAssertEqual(listed.compactMap { $0.playtime?.story }.reduce(0, +), lib.backlogHours)
    }

    func testListsAreInAUsefulOrder() {
        XCTAssertEqual(GameStats.games(games, tags: tags, in: .rated).map(\.id), ["f", "a", "b", "g", "e"])
        XCTAssertEqual(GameStats.games(games, tags: tags, in: .completedYear(2025)).map(\.id), ["b", "e"])
        XCTAssertEqual(GameStats.games(games, tags: tags, in: .platform("PC")).map(\.title), ["A", "B", "J"])
    }
}
