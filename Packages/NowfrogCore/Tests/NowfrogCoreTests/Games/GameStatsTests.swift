import XCTest
@testable import NowfrogCore

final class GameStatsTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }

    func day(_ s: String, hour: Int = 20) -> Date {
        var d = GameFormat.parseDay(s, calendar: cal)!
        d = cal.date(bySettingHour: hour, minute: 0, second: 0, of: d)!
        return d
    }

    func played(_ id: String, _ title: String, _ minutes: Int, _ s: String) -> ActivityEvent {
        ActivityEvent(section: .games, kind: .played, itemId: id, title: title, at: day(s), value: Decimal(minutes))
    }

    func testLibraryFigures() {
        var a = makeGame("a", "A", platform: "PC", status: .completed, rating: 9, completed: "2024-05-01", genres: ["RPG", "Indie"])
        a.addedDate = "2024-01-01"
        var b = makeGame("b", "B", platform: "PC", status: .completed, rating: 7.5, completed: "2025-02-10", genres: ["RPG"])
        b.addedDate = "2025-01-01"
        var c = makeGame("c", "C", platform: "Wii", status: .backlog, genres: ["Puzzle"])
        c.playtime = GamePlaytime(story: 12, storySides: nil, completionist: 30)
        c.addedDate = "2025-03-01"
        let d = makeGame("d", "D", platform: "Wii", status: .playing, rating: 0, hidden: true)
        let s = GameStats.library([a, b, c, d], tags: [], calendar: cal)
        XCTAssertEqual(s.counts, GameCounts(total: 3, playing: 0, completed: 2, backlog: 1))
        XCTAssertEqual(s.averageRating, 8.25)
        XCTAssertEqual(s.ratedCount, 2)
        XCTAssertEqual(s.ratingBuckets[9], 1)
        XCTAssertEqual(s.ratingBuckets[8], 1, "7.5 counts in the 8 bucket")
        XCTAssertEqual(s.platforms.map(\.name), ["PC", "Wii"])
        XCTAssertEqual(s.platforms.first?.count, 2)
        XCTAssertEqual(s.genres.first?.name, "RPG")
        XCTAssertEqual(s.completedPerYear.map(\.year), [2024, 2025])
        XCTAssertEqual(s.addedPerYear.map(\.count), [1, 2])
        XCTAssertEqual(s.backlogHours, 12)
        XCTAssertEqual(s.completionRate, 2.0 / 3.0, accuracy: 0.0001)
    }

    func testCompletedPerMonthOfAYear() {
        let a = makeGame("a", "A", status: .completed, completed: "2025-02-01")
        let b = makeGame("b", "B", status: .completed, completed: "2025-02-20")
        let c = makeGame("c", "C", status: .completed, completed: "2024-12-31")
        let m = GameStats.completedPerMonth([a, b, c], tags: [], year: 2025)
        XCTAssertEqual(m.count, 12)
        XCTAssertEqual(m[1], 2)
        XCTAssertEqual(m.reduce(0, +), 2)
    }

    func testPlayTimeTotalsAndStreaks() {
        let events = [
            played("a", "A", 30, "2027-01-10"), played("a", "A", 60, "2027-01-11"), played("b", "B", 45, "2027-01-11"),
            played("a", "A", 20, "2027-01-13"), played("b", "B", 10, "2027-01-14"), played("b", "B", 15, "2027-01-15"),
            ActivityEvent(section: .games, kind: .completed, itemId: "a", title: "A", at: day("2027-01-15"), value: nil),
        ]
        let now = day("2027-01-15", hour: 22)
        let p = GameStats.play(events, now: now, calendar: cal)
        XCTAssertEqual(p.totalMinutes, 180)
        XCTAssertEqual(p.sessions, 6)
        XCTAssertEqual(p.todayMinutes, 15)
        XCTAssertEqual(p.weekMinutes, 20 + 10 + 15 + 60 + 45, "Monday 11 Jan to Friday 15 Jan")
        XCTAssertEqual(p.currentStreak, 3)
        XCTAssertEqual(p.longestStreak, 3)
        XCTAssertEqual(p.perGame.map(\.itemId), ["a", "b"])
        XCTAssertEqual(p.perGame.first?.minutes, 110)
        let last7 = p.lastDays(7, now: now, calendar: cal)
        XCTAssertEqual(last7.map(\.minutes), [0, 30, 105, 0, 20, 10, 15])
    }

    func testStreakIsZeroWhenTheLastPlayIsOld() {
        let p = GameStats.play([played("a", "A", 30, "2027-01-01")], now: day("2027-01-15"), calendar: cal)
        XCTAssertEqual(p.currentStreak, 0)
        XCTAssertEqual(p.longestStreak, 1)
    }

    func testDurationText() {
        XCTAssertEqual(GameStats.durationText(0), "0 min")
        XCTAssertEqual(GameStats.durationText(45), "45 min")
        XCTAssertEqual(GameStats.durationText(60), "1 h")
        XCTAssertEqual(GameStats.durationText(135), "2 h 15 min")
    }
}
