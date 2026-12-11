import XCTest
@testable import NowfrogCore

final class TodayAgendaTests: XCTestCase {
    let rome = calendar("Europe/Rome")
    let home = EventCalendar(id: testCalendarID, name: "Home")

    private func occurrences(_ events: [CalendarEvent], now: Date) -> [EventOccurrence] {
        let range = TodayAgenda.range(now: now, calendar: rome)
        return CalendarQueries.visibleOccurrences(events, calendars: [home], from: range.from, to: range.to, calendar: rome)
    }

    func testTodayKeepsWhatIsNotOverAndFindsTheNextOne() {
        let now = at(2026, 12, 8, 12, 0)
        let events = [
            timedEvent(at(2026, 12, 8, 9, 0), 60, title: "Gym"),          // over
            timedEvent(at(2026, 12, 8, 11, 30), 60, title: "Call"),       // in progress
            timedEvent(at(2026, 12, 8, 18, 0), 30, title: "Dinner"),      // later today
            allDayEvent(EventDay(2026, 12, 8), EventDay(2026, 12, 8), title: "Birthday"),
            timedEvent(at(2026, 12, 9, 9, 0), 30, title: "Dentist"),      // tomorrow
        ]
        let a = TodayAgenda.make(occurrences(events, now: now), now: now, calendar: rome)
        XCTAssertEqual(a.today.map(\.event.title), ["Birthday", "Call", "Dinner"])
        XCTAssertEqual(a.finished, 1)
        XCTAssertEqual(a.next?.event.title, "Dinner")
        XCTAssertTrue(a.nextIsToday)
    }

    func testNextFallsToALaterDayWhenTodayIsDone() {
        let now = at(2026, 12, 8, 22, 0)
        let events = [
            timedEvent(at(2026, 12, 8, 9, 0), 60, title: "Gym"),
            timedEvent(at(2026, 12, 10, 9, 0), 30, title: "Dentist"),
            allDayEvent(EventDay(2026, 12, 9), EventDay(2026, 12, 9), title: "Holiday"),
        ]
        let a = TodayAgenda.make(occurrences(events, now: now), now: now, calendar: rome)
        XCTAssertTrue(a.today.isEmpty)
        XCTAssertEqual(a.finished, 1)
        // The first thing coming: tomorrow's all-day event starts before the dentist.
        XCTAssertEqual(a.next?.event.title, "Holiday")
        XCTAssertFalse(a.nextIsToday)
        XCTAssertFalse(a.isEmpty)
    }

    func testEmpty() {
        let a = TodayAgenda.make([], now: at(2026, 12, 8), calendar: rome)
        XCTAssertTrue(a.isEmpty)
        XCTAssertNil(a.next)
    }
}

final class TodayRemindersTests: XCTestCase {
    let rome = calendar("Europe/Rome")
    let list = UUID()

    func testDueAndOverdue() {
        let now = at(2026, 12, 8, 12, 0)
        let rs = [
            Reminder(listId: list, title: "Old", due: DueDate(date: at(2026, 12, 5, 0, 0), hasTime: false)),
            Reminder(listId: list, title: "Morning", due: DueDate(date: at(2026, 12, 8, 9, 0), hasTime: true)),
            Reminder(listId: list, title: "Evening", due: DueDate(date: at(2026, 12, 8, 20, 0), hasTime: true)),
            Reminder(listId: list, title: "Tomorrow", due: DueDate(date: at(2026, 12, 9, 9, 0), hasTime: true)),
            Reminder(listId: list, title: "Done", due: DueDate(date: at(2026, 12, 8, 8, 0), hasTime: true), completedAt: now),
            Reminder(listId: list, title: "No date"),
        ]
        let s = TodayReminders.make(rs, now: now, calendar: rome, limit: 10)
        XCTAssertEqual(s.items.map(\.title), ["Old", "Morning", "Evening"])
        XCTAssertEqual(s.overdue, 2, "the past day and the passed time")
        XCTAssertEqual(s.total, 3)
        let short = TodayReminders.make(rs, now: now, calendar: rome, limit: 2)
        XCTAssertEqual(short.items.count, 2)
        XCTAssertEqual(short.total, 3)
    }

    func testUndatedComeAfterTheDatedOnesFlaggedFirstThenNewest() {
        let now = at(2026, 12, 8, 12, 0)
        let day: TimeInterval = 86400
        let base = at(2026, 12, 1, 9, 0)
        let rs = [
            Reminder(listId: list, title: "Today", due: DueDate(date: at(2026, 12, 8, 18, 0), hasTime: true)),
            Reminder(listId: list, title: "Next week", due: DueDate(date: at(2026, 12, 15, 0, 0), hasTime: false)),
            Reminder(listId: list, title: "Old idea", createdAt: base),
            Reminder(listId: list, title: "Newer idea", createdAt: base.addingTimeInterval(3 * day)),
            Reminder(listId: list, title: "Flagged old", flagged: true, createdAt: base.addingTimeInterval(-day)),
            Reminder(listId: list, title: "Flagged new", flagged: true, createdAt: base.addingTimeInterval(2 * day)),
            Reminder(listId: list, title: "Done idea", completedAt: now, createdAt: base.addingTimeInterval(5 * day)),
            Reminder(listId: list, title: "Newest idea", createdAt: base.addingTimeInterval(4 * day)),
            Reminder(listId: list, title: "Middle idea", createdAt: base.addingTimeInterval(day)),
        ]
        let s = TodayReminders.make(rs, now: now, calendar: rome, limit: 5)
        XCTAssertEqual(s.items.map(\.title), ["Today"], "dated items stay as they were")
        XCTAssertEqual(s.total, 1)
        XCTAssertEqual(s.undated.map(\.title), ["Flagged new", "Flagged old", "Newest idea", "Newer idea", "Middle idea"])
        XCTAssertEqual(s.undatedTotal, 6, "never the completed one, never one with a later date")
        XCTAssertEqual(s.more, 1)
        XCTAssertFalse(s.isEmpty)
    }

    func testOnlyUndatedStillFillsTheCard() {
        let now = at(2026, 12, 8, 12, 0)
        let s = TodayReminders.make([Reminder(listId: list, title: "Someday")], now: now, calendar: rome, limit: 5)
        XCTAssertEqual(s.total, 0)
        XCTAssertEqual(s.undated.map(\.title), ["Someday"])
        XCTAssertEqual(s.more, 0)
        XCTAssertFalse(s.isEmpty)
        XCTAssertTrue(TodayReminders.make([], now: now, calendar: rome, limit: 5).isEmpty)
    }

    func testUndatedHaveTheirOwnLimit() {
        let now = at(2026, 12, 8, 12, 0)
        let dated = (0..<7).map { Reminder(listId: list, title: "D\($0)", due: DueDate(date: at(2026, 12, 7, 9, $0), hasTime: true)) }
        let undated = (0..<8).map { Reminder(listId: list, title: "U\($0)", createdAt: Date(timeIntervalSince1970: Double($0))) }
        let s = TodayReminders.make(dated + undated, now: now, calendar: rome, limit: 5, undatedLimit: 3)
        XCTAssertEqual(s.items.count, 5)
        XCTAssertEqual(s.undated.map(\.title), ["U7", "U6", "U5"])
        XCTAssertEqual(s.more, 2 + 5)
    }
}

final class TodayCountersTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    func testRowsSkipArchivedAndCountToday() {
        let now = at(2026, 12, 8, 12, 0)
        let water = Counter(name: "Water", dailyGoal: 8, events: [
            CounterEvent(at: at(2026, 12, 8, 9, 0), delta: 1), CounterEvent(at: at(2026, 12, 8, 10, 0), delta: 2),
            CounterEvent(at: at(2026, 12, 7, 10, 0), delta: 5),
        ])
        let old = Counter(name: "Old", archived: true)
        let coffee = Counter(name: "Coffee")
        let rows = TodayCounters.rows([water, old, coffee], now: now, calendar: rome, limit: 5)
        XCTAssertEqual(rows.map(\.name), ["Water", "Coffee"])
        XCTAssertEqual(rows.map(\.today), [3, 0])
        XCTAssertEqual(rows[0].goal, 8)
        XCTAssertEqual(TodayCounters.rows([water, old, coffee], now: now, calendar: rome, limit: 1).count, 1)
    }
}

final class TodayPickTests: XCTestCase {
    func testDeterministicInRangeAndChangesWithTheDay() {
        XCTAssertNil(TodayPick.index(count: 0, day: "2026-12-08", salt: "movies"))
        XCTAssertEqual(TodayPick.index(count: 1, day: "2026-12-08", salt: "movies"), 0)
        let a = TodayPick.index(count: 50, day: "2026-12-08", salt: "movies")
        XCTAssertEqual(a, TodayPick.index(count: 50, day: "2026-12-08", salt: "movies"))
        var seen = Set<Int>()
        for d in 1...28 {
            let i = TodayPick.index(count: 50, day: String(format: "2026-02-%02d", d), salt: "movies")!
            XCTAssertTrue((0..<50).contains(i))
            seen.insert(i)
        }
        XCTAssertGreaterThan(seen.count, 10, "a different pick most days")
    }
}

final class TodayLibraryTests: XCTestCase {
    private func book(_ id: String, _ status: String, updated: Int64?, page: Int = 0, pages: Int = 0) throws -> Book {
        var raw: [String: JSONValue] = ["id": .string(id), "title": .string("B\(id)"), "status": .string(status),
                                        "lastReadingPage": .int(Int64(page)), "pageCount": .int(Int64(pages))]
        if let updated { raw["updatedAt"] = .int(updated) }
        return try Book(raw: raw)
    }

    func testReadingBooksMostRecentFirst() throws {
        let books = [try book("1", "reading", updated: 1_000), try book("2", "read", updated: 9_000),
                     try book("3", "reading", updated: 5_000, page: 50, pages: 200), try book("4", "reading", updated: nil)]
        let r = TodayBooks.reading(books)
        XCTAssertEqual(r.map(\.id), ["3", "1", "4"])
        XCTAssertEqual(r.first?.progress ?? 0, 0.25, accuracy: 0.001)
    }

    func testPlayingGamesMostRecentFirst() {
        func g(_ id: String, _ status: String, ts: Int64, hidden: Bool = false) -> GameRecord {
            GameRecord(raw: ["id": .string(id), "title": .string("G\(id)"), "status": .string(status), "_ts": .int(ts),
                             "hidden": .bool(hidden)])
        }
        let games = [g("a", "playing", ts: 1), g("b", "completed", ts: 9), g("c", "playing", ts: 5), g("d", "playing", ts: 7, hidden: true)]
        XCTAssertEqual(TodayGames.playing(games).map(\.id), ["c", "a"])
    }
}

final class TodayTVTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    private func show(_ key: String) -> ShowSnapshot { ShowSnapshot(id: ShowID(key: key), name: key) }

    func testAiringTodayFirstThenNextUp() {
        let now = at(2026, 12, 8, 12, 0)
        let later = Episode(season: 1, number: 2, airstamp: "2026-12-08T21:00:00+01:00")
        let tomorrow = Episode(season: 2, number: 1, airstamp: "2026-12-09T21:00:00+01:00")
        let thisMorning = Episode(season: 3, number: 4, airstamp: "2026-12-08T06:00:00+01:00")
        let old = Episode(season: 1, number: 1, airdate: "2026-01-01")
        let upcoming = [
            TVSchedule.UpcomingItem(show: show("tvmaze:1"), episode: later, date: at(2026, 12, 8, 21, 0), countdown: .today),
            TVSchedule.UpcomingItem(show: show("tvmaze:2"), episode: tomorrow, date: at(2026, 12, 9, 21, 0), countdown: .tomorrow),
        ]
        let nextUp = [
            TVSchedule.NextUpItem(show: show("tvmaze:3"), episode: thisMorning, left: 0),
            TVSchedule.NextUpItem(show: show("tvmaze:4"), episode: old, left: 3),
        ]
        let s = TodayTV.make(nextUp: nextUp, upcoming: upcoming, now: now, calendar: rome, limit: 5)
        XCTAssertEqual(s.airingToday.map(\.show.name), ["tvmaze:3", "tvmaze:1"])
        XCTAssertEqual(s.airingToday.map(\.aired), [true, false])
        XCTAssertEqual(s.nextUp.map(\.show.name), ["tvmaze:4"], "shows already in Airing today are not repeated")
        XCTAssertFalse(s.isEmpty)
    }
}

final class TodaySocialTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    func testScheduledTodayAndOverdue() {
        let now = at(2026, 12, 8, 12, 0)
        let c = at(2026, 12, 1)
        let drafts = [
            SocialDraft(clientId: "a", text: "later today", scheduledAt: at(2026, 12, 8, 18, 0), createdAt: c),
            SocialDraft(clientId: "b", text: "tomorrow", scheduledAt: at(2026, 12, 9, 9, 0), createdAt: c),
            SocialDraft(clientId: "c", text: "missed", scheduledAt: at(2026, 12, 7, 9, 0), createdAt: c, status: .failed),
            SocialDraft(clientId: "d", text: "in buffer today", scheduledAt: at(2026, 12, 8, 15, 0), createdAt: c, status: .queued),
            SocialDraft(clientId: "e", text: "published", scheduledAt: at(2026, 12, 8, 9, 0), createdAt: c, status: .published),
            SocialDraft(clientId: "f", text: "no date", createdAt: c),
        ]
        let s = TodaySocial.make(drafts, now: now, calendar: rome)
        XCTAssertEqual(s.scheduledToday.map(\.text), ["in buffer today", "later today"])
        XCTAssertEqual(s.overdue.map(\.text), ["missed"])
        XCTAssertFalse(s.isEmpty)
    }
}

final class TodayShopTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    func testRecentListedAndSold() {
        let now = at(2026, 12, 8, 12, 0)
        func e(_ kind: ActivityKind, _ title: String, _ at: Date, _ value: Decimal? = nil) -> ActivityEvent {
            ActivityEvent(section: .shop, kind: kind, itemId: title, title: title, at: at, value: value)
        }
        let events = [
            e(.created, "Lamp", at(2026, 12, 7, 10, 0)),
            e(.sold, "Chair", at(2026, 12, 8, 9, 0), 25),
            e(.sold, "Table", at(2026, 12, 3, 9, 0), 40),
            e(.created, "Ancient", at(2026, 10, 1, 9, 0)),
            e(.priceChanged, "Lamp", at(2026, 12, 8, 9, 0), 10),
            ActivityEvent(section: .books, kind: .created, itemId: "x", title: "Book", at: now, value: nil),
        ]
        let s = TodayShop.make(events, now: now, calendar: rome, days: 7)
        XCTAssertEqual(s.listed, 1)
        XCTAssertEqual(s.sold, 2)
        XCTAssertEqual(s.soldAmount, 65)
        XCTAssertEqual(s.recent.map(\.title), ["Chair", "Lamp", "Table"])
    }
}

final class TodayPresenceTests: XCTestCase {
    func testHeadlineAndDayDelta() {
        let snaps = [
            PresenceSnapshot(date: "2026-12-07", takenAt: at(2026, 12, 7, 6, 0), readings: [
                PresenceReading(platform: .youtube, status: .ok, metrics: ["subscribers": 100, "views": 5000]),
                PresenceReading(platform: .scopus, status: .ok, metrics: ["citations": 40]),
            ]),
            PresenceSnapshot(date: "2026-12-08", takenAt: at(2026, 12, 8, 6, 0), readings: [
                PresenceReading(platform: .youtube, status: .ok, metrics: ["subscribers": 104, "views": 5100]),
                PresenceReading(platform: .scopus, status: .unavailable, metrics: [:], error: "x"),
            ]),
        ]
        let rows = TodayPresence.rows(snaps)
        let yt = rows.first { $0.platform == .youtube }
        XCTAssertEqual(yt?.metric.key, "subscribers")
        XCTAssertEqual(yt?.value, 104)
        XCTAssertEqual(yt?.delta, 4)
        let sc = rows.first { $0.platform == .scopus }
        XCTAssertEqual(sc?.value, 40, "the last good reading")
        XCTAssertNil(rows.first { $0.platform == .tiktok })
        XCTAssertEqual(TodayPresence.latestDay(snaps), "2026-12-08")
        XCTAssertTrue(TodayPresence.rows([]).isEmpty)
    }
}

final class TodayActivityTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    func testCountsTodayAndYesterdayPerSectionWithoutDiary() {
        let now = at(2026, 12, 8, 12, 0)
        func e(_ s: AppSection, _ at: Date) -> ActivityEvent {
            ActivityEvent(section: s, kind: .created, itemId: "1", title: "t", at: at, value: nil)
        }
        let events = [
            e(.counters, at(2026, 12, 8, 9, 0)), e(.counters, at(2026, 12, 8, 10, 0)), e(.counters, at(2026, 12, 7, 10, 0)),
            e(.tvShows, at(2026, 12, 7, 22, 0)),
            e(.books, at(2026, 12, 8, 0, 30)),
            e(.books, at(2026, 12, 5, 9, 0)),
            e(.journal, at(2026, 12, 8, 9, 0)),
            e(.smileai, at(2026, 12, 8, 9, 0)),
            e(.exploreit, at(2026, 12, 7, 9, 0)),
        ]
        let s = TodayActivity.summary(events, now: now, calendar: rome)
        XCTAssertEqual(s.rows.map(\.section), [.counters, .books, .tvShows])
        XCTAssertEqual(s.rows.map(\.today), [2, 1, 0])
        XCTAssertEqual(s.rows.map(\.yesterday), [1, 0, 1])
        XCTAssertEqual(s.today, 3)
        XCTAssertEqual(s.yesterday, 2)
        XCTAssertFalse(s.rows.contains { TodayPrivacy.excluded.contains($0.section) })
    }

    func testRecentWindowDropsOldAndDiaryEvents() {
        let now = at(2026, 12, 8, 12, 0)
        let events = [
            ActivityEvent(section: .shop, kind: .created, itemId: "1", title: "old", at: at(2026, 11, 1), value: nil),
            ActivityEvent(section: .shop, kind: .created, itemId: "2", title: "new", at: at(2026, 12, 2), value: nil),
            ActivityEvent(section: .journal, kind: .created, itemId: "3", title: "secret", at: now, value: nil),
        ]
        XCTAssertEqual(TodayActivity.recent(events, now: now, calendar: rome, days: 7).map(\.title), ["new"])
    }
}

final class TodayMusicTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    func testWeeklyFreshOnlyInItsWeek() {
        // 2026-12-07 is a Monday.
        let weekly = TodayMusicSnapshot.Weekly(id: "weekly", title: "Weekly", subtitle: "30 songs", count: 30,
                                               periodKey: "2026-12-07", artworks: [])
        XCTAssertTrue(weekly.isFresh(now: at(2026, 12, 8), calendar: rome))
        XCTAssertTrue(weekly.isFresh(now: at(2026, 12, 13, 23, 0), calendar: rome))
        XCTAssertFalse(weekly.isFresh(now: at(2026, 12, 14, 1, 0), calendar: rome))
    }

    func testSnapshotFromTracks() throws {
        let tracks = [Track(id: "a", title: "Song", artists: ["Artist", "Feat"], durationSec: 200, artworkUrl: "https://x/a.jpg"),
                      Track(id: "b", title: "Other", artists: [], durationSec: 100)]
        let s = TodayMusicSnapshot(recent: tracks.map(TodayMusicSnapshot.Item.init), weekly: nil, updatedAt: at(2026, 12, 8))
        XCTAssertEqual(s.recent.map(\.artist), ["Artist, Feat", ""])
        XCTAssertFalse(s.isEmpty)
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(TodayMusicSnapshot.self, from: data), s)
        XCTAssertTrue(TodayMusicSnapshot(recent: [], weekly: nil, updatedAt: .distantPast).isEmpty)
    }
}
