import XCTest
@testable import NowfrogCore

final class WidgetSnapshotBuilderTests: XCTestCase {
    let rome = calendar("Europe/Rome")
    let home = EventCalendar(id: testCalendarID, name: "Home")
    let list = UUID()

    private func occurrences(_ events: [CalendarEvent], now: Date) -> [EventOccurrence] {
        let range = TodayAgenda.range(now: now, calendar: rome)
        return CalendarQueries.visibleOccurrences(events, calendars: [home], from: range.from, to: range.to, calendar: rome)
    }

    private func book(_ id: String, cover: String = "", page: Int = 0, pages: Int = 0) throws -> Book {
        try Book(raw: ["id": .string(id), "title": .string("B\(id)"), "status": .string("reading"), "cover": .string(cover),
                       "lastReadingPage": .int(Int64(page)), "pageCount": .int(Int64(pages))])
    }

    private func game(_ id: String, coverUrl: String = "") -> GameRecord {
        GameRecord(raw: ["id": .string(id), "title": .string("G\(id)"), "status": .string("playing"),
                         "coverUrl": .string(coverUrl), "platform": .string("Switch")])
    }

    func testEventsCoverTheWeekAndKeepTheNextOneAfter() {
        let now = at(2026, 12, 8, 12, 0)
        let events = [
            timedEvent(at(2026, 12, 8, 9, 0), 60, title: "Gym"),          // over
            timedEvent(at(2026, 12, 8, 18, 0), 30, title: "Dinner"),
            allDayEvent(EventDay(2026, 12, 8), EventDay(2026, 12, 8), title: "Birthday"),
            timedEvent(at(2026, 12, 9, 9, 0), 30, title: "Dentist"),      // tomorrow
            timedEvent(at(2026, 12, 12, 9, 0), 30, title: "Trip"),        // this week
            timedEvent(at(2026, 12, 18, 9, 0), 30, title: "Flight"),      // later
        ]
        let input = WidgetSnapshotBuilder.Input(now: now, occurrences: occurrences(events, now: now),
                                                calendarColors: [testCalendarID: "#FF0000"])
        let s = WidgetSnapshotBuilder.build(input, calendar: rome).snapshot
        XCTAssertEqual(s.events.map(\.title), ["Birthday", "Dinner", "Dentist", "Trip"])
        XCTAssertEqual(s.later?.title, "Flight")
        XCTAssertEqual(s.events.first?.colorHex, "#FF0000")
        XCTAssertTrue(s.events.allSatisfy { OpenLink(string: $0.link) != nil })
        if case .item(let r)? = OpenLink(string: s.events[1].link) {
            XCTAssertEqual(r.section, .calendar)
            XCTAssertEqual(r.contextDate, at(2026, 12, 8, 18, 0))
        } else {
            XCTFail("event link")
        }
    }

    func testRemindersDueThisWeekThenUndatedNeverCompleted() {
        let now = at(2026, 12, 8, 12, 0)
        let rs = [
            Reminder(listId: list, title: "Old", due: DueDate(date: at(2026, 12, 5, 0, 0), hasTime: false)),
            Reminder(listId: list, title: "Tomorrow", due: DueDate(date: at(2026, 12, 9, 10, 0), hasTime: true)),
            Reminder(listId: list, title: "Next week", due: DueDate(date: at(2026, 12, 15, 10, 0), hasTime: true)),
            Reminder(listId: list, title: "Done", due: DueDate(date: at(2026, 12, 8, 9, 0), hasTime: true),
                     completedAt: at(2026, 12, 8, 9, 5)),
            Reminder(listId: list, title: "Someday"),
            Reminder(listId: list, title: "Flagged someday", flagged: true),
        ]
        let s = WidgetSnapshotBuilder.build(.init(now: now, reminders: rs), calendar: rome).snapshot
        XCTAssertEqual(s.reminders.map(\.title), ["Old", "Tomorrow", "Flagged someday", "Someday"])
        XCTAssertEqual(s.reminders[0].link, ItemRoute.reminder(rs[0].id).string)
    }

    func testCoversAndImageJobs() throws {
        let now = at(2026, 12, 8, 12, 0)
        let show = ShowSnapshot(id: ShowID(key: "tvmaze:1"), name: "Severance")
        var showWithImage = show
        showWithImage.image = ShowImage(medium: "https://img/medium.jpg", original: "https://img/original.jpg")
        let ep = Episode(season: 2, number: 3, name: "Who Is Alive?", airstamp: "2026-12-08T21:00:00+01:00")
        let tv = TodayTV.make(nextUp: [], upcoming: [TVSchedule.UpcomingItem(show: showWithImage, episode: ep,
                                                                                date: at(2026, 12, 8, 21, 0), countdown: .today)],
                              now: now, calendar: rome, limit: 3)
        let movie = Movie(id: 949, title: "Heat", releaseDate: "1995-12-15", posterPath: "/p.jpg", backdropPath: "/b.jpg")
        let input = WidgetSnapshotBuilder.Input(now: now, tv: tv, moviePick: movie, moviePickList: "watchlist",
                                                books: [try book("1", cover: "c1.jpg", page: 50, pages: 200), try book("2")],
                                                games: [game("g1", coverUrl: "https://images.igdb.com/x.jpg"), game("g2")])
        let (s, jobs) = WidgetSnapshotBuilder.build(input, calendar: rome)

        XCTAssertEqual(s.tv.first?.title, "Severance")
        XCTAssertEqual(s.tv.first?.subtitle, "S02E03 · Who Is Alive?")
        XCTAssertEqual(s.tv.first?.airs, at(2026, 12, 8, 21, 0))
        XCTAssertEqual(s.movie?.subtitle, "1995")
        XCTAssertEqual(s.movie?.link, ItemRoute.movie(949, list: "watchlist").string)
        XCTAssertEqual(s.books.first?.progress ?? 0, 0.25, accuracy: 0.001)
        // no cover at all: no image file, the widget draws the title
        XCTAssertNil(s.books[1].image)
        XCTAssertNil(s.games[1].image)
        XCTAssertNotNil(s.games[0].image)

        XCTAssertEqual(Set(jobs.map(\.name)), s.imageNames)
        XCTAssertEqual(jobs.count, Set(jobs.map(\.name)).count, "one job per file")
        XCTAssertTrue(jobs.contains { $0.source == .moviePoster("/p.jpg") && !$0.backdrop })
        XCTAssertTrue(jobs.contains { $0.source == .movieBackdrop("/b.jpg") && $0.backdrop })
        XCTAssertTrue(jobs.contains { $0.source == .url("https://img/medium.jpg") })
        XCTAssertTrue(jobs.contains { $0.source == .book(id: "1") })
        XCTAssertTrue(jobs.contains { $0.source == .game(id: "g1") })
        XCTAssertTrue(s.imageNames.allSatisfy { $0.hasSuffix(".jpg") && !$0.contains("/") })
    }

    func testImageNamesAreStableAndChangeWithTheSource() {
        let a = WidgetImages.name(kind: .book, id: "1", source: "x")
        XCTAssertEqual(a, WidgetImages.name(kind: .book, id: "1", source: "x"))
        XCTAssertNotEqual(a, WidgetImages.name(kind: .book, id: "1", source: "y"))
        XCTAssertNotEqual(a, WidgetImages.name(kind: .book, id: "1", source: "x", backdrop: true))
        XCTAssertNotEqual(a, WidgetImages.name(kind: .game, id: "1", source: "x"))
    }

    func testStaleImages() {
        var s = WidgetSnapshot.empty(Date(timeIntervalSince1970: 0))
        s.books = [WidgetItem(id: "1", kind: .book, title: "B", image: "book-1.jpg", link: ItemRoute.book("1").string)]
        XCTAssertEqual(WidgetImages.stale(existing: ["book-1.jpg", "book-2.jpg", "notes.txt"], snapshot: s), ["book-2.jpg"])
    }

    func testMusicWeeklyWhenFreshElseRecent() {
        let now = at(2026, 12, 8, 12, 0)
        let weekly = TodayMusicSnapshot.Weekly(id: "weekly", title: "Weekly Discoveries", subtitle: "New for you", count: 30,
                                               periodKey: "w", artworks: ["https://a/1.jpg", "https://a/2.jpg"])
        let recent = [TodayMusicSnapshot.Item(Track(id: "t1", title: "Song", artists: ["Band"], durationSec: 200,
                                                    artworkUrl: "https://a/t1.jpg"))]
        let music = TodayMusicSnapshot(recent: recent, weekly: weekly, updatedAt: now)

        let fresh = WidgetSnapshotBuilder.build(.init(now: now, music: music, weeklyIsFresh: true), calendar: rome).snapshot
        XCTAssertEqual(fresh.music?.title, "Weekly Discoveries")
        XCTAssertEqual(fresh.music?.subtitle, "30 songs")
        XCTAssertEqual(fresh.music?.items.count, 2)
        XCTAssertEqual(fresh.music?.link, "nowfrog://open/music")

        let old = WidgetSnapshotBuilder.build(.init(now: now, music: music, weeklyIsFresh: false), calendar: rome).snapshot
        XCTAssertEqual(old.music?.title, "Recently played")
        XCTAssertEqual(old.music?.subtitle, "Song · Band")
    }

    func testFooterCounts() {
        let now = at(2026, 12, 8, 12, 0)
        let c = at(2026, 12, 1)
        let social = TodaySocial.make([
            SocialDraft(clientId: "a", text: "later today", scheduledAt: at(2026, 12, 8, 18, 0), createdAt: c),
            SocialDraft(clientId: "c", text: "missed", scheduledAt: at(2026, 12, 7, 9, 0), createdAt: c, status: .failed),
        ], now: now, calendar: rome)
        let s = WidgetSnapshotBuilder.build(.init(now: now, rssUnread: 12, social: social), calendar: rome).snapshot
        XCTAssertEqual(s.rssUnread, 12)
        XCTAssertEqual(s.socialPending, 2)
    }
}

final class WidgetPrivacyTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    func testRenewalsCarryNameAndDateButNeverTheAmount() throws {
        let now = at(2026, 12, 8, 12, 0)
        let sub = SubscriptionItem(name: "Netflix", amount: Decimal(string: "17.99")!, currency: "CHF",
                                   startDate: at(2026, 1, 10), nextRenewal: at(2026, 12, 10))
        let renewal = UpcomingRenewal(subscription: sub, date: at(2026, 12, 10), daysAway: 2)
        let s = WidgetSnapshotBuilder.build(.init(now: now, renewals: [renewal]), calendar: rome).snapshot
        XCTAssertEqual(s.renewals.map(\.name), ["Netflix"])
        XCTAssertEqual(s.renewals.first?.date, at(2026, 12, 10))
        let json = String(decoding: try s.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("17.99"))
        XCTAssertFalse(json.contains("17,99"))
        XCTAssertFalse(json.contains("CHF"))
        XCTAssertFalse(json.lowercased().contains("amount"))
    }

    func testLinksToPrivateSectionsAreNotAllowed() {
        XCTAssertTrue(WidgetPrivacy.isAllowed(link: ItemRoute.book("1").string))
        XCTAssertTrue(WidgetPrivacy.isAllowed(link: "nowfrog://open/music"))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: ItemRoute.financeAccount(UUID()).string))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: ItemRoute.explorePhoto("p").string))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: ItemRoute.smileMedia("k").string))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: "nowfrog://open/journal"))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: "nowfrog://open/photos"))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: "nowfrog://open/atlas"))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: "nowfrog://open/finance"))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: "https://example.com"))
        XCTAssertFalse(WidgetPrivacy.isAllowed(link: ""))
        for section in [AppSection.journal, .exploreit, .smileai, .photos, .atlas, .finance] {
            XCTAssertTrue(WidgetPrivacy.excluded.contains(section))
        }
    }

    func testSanitizeDropsPrivateAndMismatchedEntries() {
        var s = WidgetSnapshot.empty(at(2026, 12, 8))
        let id = UUID()
        s.reminders = [
            WidgetReminder(id: id, title: "ok", due: nil, hasTime: false, flagged: false, link: ItemRoute.reminder(id).string),
            WidgetReminder(id: UUID(), title: "finance", due: nil, hasTime: false, flagged: false,
                           link: ItemRoute.financeHolding(UUID()).string),
        ]
        s.books = [
            WidgetItem(id: "1", kind: .book, title: "ok", link: ItemRoute.book("1").string),
            WidgetItem(id: "p", kind: .book, title: "photo", link: ItemRoute.explorePhoto("p").string),
            WidgetItem(id: "g", kind: .game, title: "wrong shelf", link: ItemRoute.game("g").string),
        ]
        s.movie = WidgetItem(id: "j", kind: .movie, title: "diary", link: "nowfrog://open/journal")
        s.music = WidgetMusic(title: "x", subtitle: "", isWeekly: false, items: [], link: "nowfrog://open/photos")
        s.events = [WidgetEvent(id: "e", title: "smile", start: at(2026, 12, 8), end: at(2026, 12, 8, 13), isAllDay: false,
                                colorHex: nil, link: ItemRoute.smileMedia("k").string)]
        let clean = WidgetPrivacy.sanitized(s)
        XCTAssertEqual(clean.reminders.map(\.title), ["ok"])
        XCTAssertEqual(clean.books.map(\.title), ["ok"])
        XCTAssertNil(clean.movie)
        XCTAssertNil(clean.music)
        XCTAssertTrue(clean.events.isEmpty)
    }

    func testReadingASnapshotSanitizesItToo() throws {
        var s = WidgetSnapshot.empty(at(2026, 12, 8))
        s.games = [WidgetItem(id: "x", kind: .game, title: "Finance", link: ItemRoute.financeAccount(UUID()).string)]
        let data = try WidgetSnapshot.encoder().encode(s)
        XCTAssertEqual(WidgetSnapshot.decode(data)?.games, [])
    }

    func testSnapshotHasNoPrivateFieldsAtAll() throws {
        // A full snapshot: nothing about the Diary, Photos, money or locked notes is even representable (pinned notes
        // carry a title and a link only: `WidgetExtrasSnapshotTests`).
        let now = at(2026, 12, 8, 12, 0)
        let sub = SubscriptionItem(name: "Music", amount: 10, startDate: at(2026, 1, 1), nextRenewal: at(2026, 12, 9))
        let s = WidgetSnapshotBuilder.build(.init(now: now, renewals: [UpcomingRenewal(subscription: sub, date: at(2026, 12, 9), daysAway: 1)],
                                                  rssUnread: 3), calendar: rome).snapshot
        let json = String(decoding: try s.encoded(), as: UTF8.self).lowercased()
        for word in ["journal", "diary", "photo", "finance", "amount", "currency", "balance", "locked", "preview"] {
            XCTAssertFalse(json.contains("\"\(word)"), word)
        }
    }
}

final class WidgetSnapshotCodingTests: XCTestCase {
    func testRoundTrip() throws {
        var s = WidgetSnapshot.empty(Date(timeIntervalSince1970: 1_800_000_000))
        let id = UUID()
        s.reminders = [WidgetReminder(id: id, title: "Call", due: Date(timeIntervalSince1970: 1_800_003_600), hasTime: true,
                                      flagged: true, link: ItemRoute.reminder(id).string)]
        s.books = [WidgetItem(id: "1", kind: .book, title: "Dune", subtitle: "Herbert", progress: 0.4, image: "book-a.jpg",
                              link: ItemRoute.book("1").string)]
        s.rssUnread = 4
        XCTAssertEqual(WidgetSnapshot.decode(try s.encoded()), s)
    }

    func testANewerFormatOrGarbageReadsAsNil() throws {
        var s = WidgetSnapshot.empty(Date(timeIntervalSince1970: 0))
        s.version = WidgetSnapshot.currentVersion + 1
        XCTAssertNil(WidgetSnapshot.decode(try WidgetSnapshot.encoder().encode(s)))
        XCTAssertNil(WidgetSnapshot.decode(Data("{".utf8)))
    }
}

final class WidgetTimelineTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    private func snapshot(now: Date) -> WidgetSnapshot {
        var s = WidgetSnapshot.empty(now)
        let link = ItemRoute.event(UUID(), start: now).string
        s.events = [
            WidgetEvent(id: "a", title: "Holiday", start: at(2026, 12, 8, 0, 0), end: at(2026, 12, 9, 0, 0), isAllDay: true,
                        colorHex: nil, link: link),
            WidgetEvent(id: "b", title: "Dinner", start: at(2026, 12, 8, 20, 0), end: at(2026, 12, 8, 21, 0), isAllDay: false,
                        colorHex: nil, link: link),
            WidgetEvent(id: "c", title: "Dentist", start: at(2026, 12, 9, 9, 0), end: at(2026, 12, 9, 9, 30), isAllDay: false,
                        colorHex: nil, link: link),
        ]
        let r1 = UUID(), r2 = UUID(), r3 = UUID()
        s.reminders = [
            WidgetReminder(id: r1, title: "Pay", due: at(2026, 12, 8, 15, 0), hasTime: true, flagged: false,
                           link: ItemRoute.reminder(r1).string),
            WidgetReminder(id: r2, title: "Bins", due: at(2026, 12, 9, 0, 0), hasTime: false, flagged: false,
                           link: ItemRoute.reminder(r2).string),
            WidgetReminder(id: r3, title: "Someday", due: nil, hasTime: false, flagged: false,
                           link: ItemRoute.reminder(r3).string),
        ]
        s.tv = [WidgetItem(id: "s|1-1", kind: .episode, title: "Show", airs: at(2026, 12, 8, 22, 0),
                           link: ItemRoute.tvShow("s").string)]
        return s
    }

    func testEntriesAtEveryKnownChange() {
        let now = at(2026, 12, 8, 12, 0)
        let dates = WidgetTimeline.entryDates(snapshot(now: now), now: now, calendar: rome)
        XCTAssertEqual(dates, [
            now,
            at(2026, 12, 8, 15, 0),   // reminder becomes overdue
            at(2026, 12, 8, 20, 0), at(2026, 12, 8, 21, 0),
            at(2026, 12, 8, 22, 0),   // episode out
            at(2026, 12, 9, 0, 0),    // midnight (also the holiday's end)
            at(2026, 12, 9, 9, 0), at(2026, 12, 9, 9, 30),
            at(2026, 12, 10, 0, 0),
        ])
        XCTAssertEqual(WidgetTimeline.entryDates(snapshot(now: now), now: now, calendar: rome, limit: 3).count, 3)
    }

    func testMomentRollsOverAtMidnight() {
        let now = at(2026, 12, 8, 12, 0)
        let s = snapshot(now: now)
        let noon = WidgetMoment(s, at: now, calendar: rome)
        XCTAssertEqual(noon.agenda.map(\.title), ["Holiday", "Dinner"])
        XCTAssertEqual(noon.nextEvent?.title, "Dinner")
        XCTAssertEqual(noon.dueReminders.map(\.title), ["Pay"])
        XCTAssertEqual(noon.undatedReminders.map(\.title), ["Someday"])
        XCTAssertEqual(noon.overdueCount, 0)
        XCTAssertNotNil(noon.tv.first?.airs)
        if case .reminder(let r)? = noon.next(calendar: rome) { XCTAssertEqual(r.title, "Pay") } else { XCTFail("next") }

        let evening = WidgetMoment(s, at: at(2026, 12, 8, 22, 0), calendar: rome)
        XCTAssertEqual(evening.agenda.map(\.title), ["Holiday"])
        XCTAssertEqual(evening.overdueCount, 1)
        XCTAssertNil(evening.tv.first?.airs, "out now")

        let tomorrow = WidgetMoment(s, at: at(2026, 12, 9, 0, 0), calendar: rome)
        XCTAssertEqual(tomorrow.agenda.map(\.title), ["Dentist"])
        XCTAssertEqual(tomorrow.dueReminders.map(\.title), ["Pay", "Bins"])
        XCTAssertEqual(tomorrow.overdueCount, 1)
        XCTAssertFalse(tomorrow.isStale)
        XCTAssertTrue(WidgetMoment(s, at: at(2026, 12, 11, 9, 0), calendar: rome).isStale)
    }

    func testCheckedOffRemindersLeaveAtOnce() {
        let now = at(2026, 12, 8, 12, 0)
        let s = snapshot(now: now)
        let m = WidgetMoment(s, at: now, calendar: rome, completed: [s.reminders[0].id, s.reminders[2].id])
        XCTAssertTrue(m.dueReminders.isEmpty)
        XCTAssertTrue(m.undatedReminders.isEmpty)
    }

    func testSectionsAndCoverRow() {
        let now = at(2026, 12, 8, 12, 0)
        var s = snapshot(now: now)
        s.movie = WidgetItem(id: "1", kind: .movie, title: "Heat", link: ItemRoute.movie(1, list: nil).string)
        s.books = [WidgetItem(id: "b", kind: .book, title: "Dune", link: ItemRoute.book("b").string)]
        s.games = [WidgetItem(id: "g", kind: .game, title: "Zelda", link: ItemRoute.game("g").string)]
        s.rssUnread = 5
        let m = WidgetMoment(s, at: now, calendar: rome)
        XCTAssertEqual(m.coverRow(4).map(\.title), ["Show", "Heat", "Dune", "Zelda"])
        XCTAssertEqual(m.hero?.title, "Show")

        let only = m.showing(WidgetSections(agenda: false, reminders: true, watch: false, read: true, play: false,
                                            listen: false, footer: false))
        XCTAssertTrue(only.agenda.isEmpty)
        XCTAssertNil(only.nextEvent)
        XCTAssertEqual(only.dueReminders.count, 1)
        XCTAssertEqual(only.coverRow(4).map(\.title), ["Dune"])
        XCTAssertEqual(only.rssUnread, 0)
        XCTAssertEqual(only.hero?.title, "Dune")
    }
}

final class WidgetCompletionQueueTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("widget-queue-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testEnqueueThenApplyInOrder() throws {
        let q = WidgetCompletionQueue(directory: dir)
        XCTAssertTrue(q.pending().isEmpty, "no folder yet")
        let a = UUID(), b = UUID()
        try q.enqueue(b, at: Date(timeIntervalSince1970: 2_000))
        try q.enqueue(a, at: Date(timeIntervalSince1970: 1_000))
        let p = q.pending()
        XCTAssertEqual(p.map(\.completion.id), [a, b])
        XCTAssertEqual(q.pendingIDs(), [a, b])
        q.remove(p[0].url)
        XCTAssertEqual(q.pending().map(\.completion.id), [b])
    }

    func testTheSameReminderTwiceIsTwoFilesAndHarmless() throws {
        let q = WidgetCompletionQueue(directory: dir)
        let a = UUID()
        try q.enqueue(a, at: Date(timeIntervalSince1970: 1_000))
        try q.enqueue(a, at: Date(timeIntervalSince1970: 1_001))
        XCTAssertEqual(q.pending().count, 2)
        XCTAssertEqual(q.pendingIDs(), [a])
    }

    func testUnreadableFilesAreSkippedAndCleaned() throws {
        let q = WidgetCompletionQueue(directory: dir)
        try q.enqueue(UUID(), at: Date(timeIntervalSince1970: 1_000))
        try Data("{".utf8).write(to: dir.appendingPathComponent("0-broken.json"))
        XCTAssertEqual(q.pending().count, 1)
        q.removeUnreadable()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    }
}
