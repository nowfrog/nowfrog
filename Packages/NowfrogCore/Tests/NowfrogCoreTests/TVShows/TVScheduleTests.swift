import XCTest
@testable import NowfrogCore

/// Next Up, Calendar and progress, ported from the web app with its timezone and countdown bugs fixed.
final class TVScheduleTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }()

    func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func ep(_ s: Int, _ n: Int, _ day: String?, stamp: String? = nil, name: String = "") -> Episode {
        Episode(season: s, number: n, name: name, airdate: day, airstamp: stamp)
    }

    var episodes: [Episode] {
        [ep(1, 1, "2026-01-01"), ep(1, 2, "2026-01-08"), ep(1, 3, "2026-01-15"),
         ep(2, 1, "2026-12-08", stamp: "2026-12-08T20:00:00Z", name: "Tonight"),
         ep(2, 2, "2026-12-15", stamp: "2026-12-15T20:00:00Z", name: "Next week"),
         ep(2, 3, nil)]
    }

    func keys(_ k: String...) -> Set<EpisodeKey> { Set(k.compactMap(EpisodeKey.init)) }

    func testAiredUsesTheExactTimeWhenKnownAndTheLocalDayOtherwise() {
        let now = at("2026-12-08T10:00:00Z")
        XCTAssertTrue(TVSchedule.isAired(ep(1, 1, "2026-01-01"), source: .tvmaze, now: now, calendar: cal))
        // Airs this evening: not yet.
        XCTAssertFalse(TVSchedule.isAired(episodes[3], source: .tvmaze, now: now, calendar: cal))
        XCTAssertTrue(TVSchedule.isAired(episodes[3], source: .tvmaze, now: at("2026-12-08T20:30:00Z"), calendar: cal))
        // Day only: aired from local midnight (23:30 UTC on Dec 7 is already Dec 8 in Rome).
        XCTAssertTrue(TVSchedule.isAired(ep(1, 9, "2026-12-08"), source: .tvmaze, now: at("2026-12-07T23:30:00Z"), calendar: cal))
        XCTAssertFalse(TVSchedule.isAired(ep(1, 9, "2026-12-08"), source: .tvmaze, now: at("2026-12-07T22:30:00Z"), calendar: cal))
        // No date: anime counts as aired, TVMaze (TBA) does not.
        XCTAssertFalse(TVSchedule.isAired(ep(2, 3, nil), source: .tvmaze, now: now, calendar: cal))
        XCTAssertTrue(TVSchedule.isAired(ep(1, 3, nil), source: .anilist, now: now, calendar: cal))
    }

    func testNextToWatchFollowsTheWebRules() {
        let now = at("2026-12-09T10:00:00Z")
        // After the last watched aired episode.
        XCTAssertEqual(TVSchedule.nextToWatch(episodes, watched: keys("1-1", "1-2"), source: .tvmaze, now: now, calendar: cal)?.key,
                       EpisodeKey(season: 1, number: 3))
        // A gap is caught when everything after the last watched one is done.
        XCTAssertEqual(TVSchedule.nextToWatch(episodes, watched: keys("1-2", "1-3", "2-1"), source: .tvmaze, now: now, calendar: cal)?.key,
                       EpisodeKey(season: 1, number: 1))
        XCTAssertNil(TVSchedule.nextToWatch(episodes, watched: keys("1-1", "1-2", "1-3", "2-1"), source: .tvmaze, now: now, calendar: cal))
        XCTAssertEqual(TVSchedule.leftAfterNext(episodes, watched: keys("1-1"), source: .tvmaze, now: now, calendar: cal), 2)
    }

    func testNextAiringAndCountdownInCalendarDays() {
        let now = at("2026-12-08T10:00:00Z")
        let next = TVSchedule.nextAiring(episodes, source: .tvmaze, now: now, calendar: cal)
        XCTAssertEqual(next?.key, EpisodeKey(season: 2, number: 1))
        // The web app could never say "today" (ceil of a positive fraction).
        XCTAssertEqual(TVSchedule.countdown(to: at("2026-12-08T20:00:00Z"), now: now, calendar: cal), .today)
        XCTAssertEqual(TVSchedule.countdown(to: at("2026-12-09T05:00:00Z"), now: now, calendar: cal), .tomorrow)
        XCTAssertEqual(TVSchedule.countdown(to: at("2026-12-15T20:00:00Z"), now: now, calendar: cal), .days(7))
        XCTAssertEqual(TVSchedule.Countdown.days(7).label, "in 7 days")
        XCTAssertEqual(TVSchedule.Countdown.today.short, "TODAY")
        XCTAssertEqual(TVSchedule.nextLine(episodes, source: .tvmaze, now: now, calendar: cal), "Next: S02E01: Tonight today")
    }

    func testSeasonsAndProgress() {
        let groups = TVSchedule.seasons(episodes)
        XCTAssertEqual(groups.map(\.season), [1, 2])
        XCTAssertEqual(groups[0].episodes.count, 3)
        let p = TVSchedule.progress(episodes, watched: keys("1-1", "1-2", "9-9"), source: .tvmaze,
                                    now: at("2026-12-09T10:00:00Z"), calendar: cal)
        XCTAssertEqual(p.watched, 2)
        XCTAssertEqual(p.aired, 4)
        XCTAssertEqual(p.total, 6)
        XCTAssertEqual(p.fraction, 2.0 / 6.0, accuracy: 0.0001)
    }

    func testPreviousUnwatchedForMarkAllPrevious() {
        let gap = TVSchedule.unwatchedBefore(EpisodeKey(season: 2, number: 1), in: episodes, watched: keys("1-2"))
        XCTAssertEqual(gap, [EpisodeKey(season: 1, number: 1), EpisodeKey(season: 1, number: 3)])
        XCTAssertEqual(TVSchedule.unwatchedBefore(EpisodeKey(season: 1, number: 1), in: episodes, watched: []), [])
    }

    func testNextUpAndUpcomingAcrossFollowedShows() throws {
        var doc = TVDocument()
        var a = ShowSnapshot(id: .number(1), name: "Zeta")
        a.image = ShowImage(medium: "m", original: "o")
        let b = ShowSnapshot(id: .string("al-2"), name: "alpha")
        let c = ShowSnapshot(id: .number(3), name: "Not followed")
        doc.shows = ["1": a, "al-2": b, "3": c]
        doc.followed = [.number(1), .string("al-2")]
        doc.watched = ["al-2": ["1-1": .flag]]
        let anime = [ep(1, 1, nil), ep(1, 2, nil)]
        let now = at("2026-12-09T10:00:00Z")
        let items = TVSchedule.nextUp(doc, episodes: ["1": episodes, "al-2": anime, "3": episodes], now: now, calendar: cal)
        XCTAssertEqual(items.map(\.show.name), ["alpha", "Zeta"])
        XCTAssertEqual(items[0].episode.key, EpisodeKey(season: 1, number: 2))
        XCTAssertEqual(items[1].left, 3)

        let upcoming = TVSchedule.upcoming(doc, episodes: ["1": episodes, "al-2": anime, "3": episodes], now: now, calendar: cal)
        XCTAssertEqual(upcoming.map(\.show.name), ["Zeta"])
        XCTAssertEqual(upcoming.first?.episode.key, EpisodeKey(season: 2, number: 2))
        XCTAssertEqual(upcoming.first?.countdown, .days(6))
    }
}
