import XCTest
@testable import NowfrogCore

/// Every kind of hit the global search index holds opens its own item: the id each indexer writes maps to the
/// `ItemRoute` the section's detail takes, with the presentation the section itself uses.
final class SearchRoutesTests: XCTestCase {
    private let u = UUID()

    /// One search id per kind, exactly as its indexer writes it (each indexer's own test pins the format), and the
    /// route it must open.
    private var samples: [(kind: SearchHitKind, id: String, route: ItemRoute)] {
        let s = u.uuidString
        return [
            (.book, "books:a1", .book("a1")),
            (.movie, "movies:603", .movie(603, list: nil)),
            (.tvShow, "tvShows:show:mal-21", .tvShow("mal-21")),
            (.tvEpisode, "tvShows:ep:1371:2-5", .tvEpisode(show: "1371", episode: "2-5")),
            (.game, "games:g1", .game("g1")),
            (.shopItem, "shop:42", .shopItem(42)),
            (.wardrobeItem, "wardrobe:item:\(s)", .wardrobeItem(u)),
            (.wardrobeLook, "wardrobe:look:\(s)", .wardrobeLook(u)),
            (.explorePhoto, "exploreit:p-9", .explorePhoto("p-9")),
            (.exploreTag, "exploreit:tag:sea", .exploreTag("sea")),
            (.smileMedia, "smileai:ai/a.jpg", .smileMedia("ai/a.jpg")),
            (.socialPost, "social:4", .socialPost("4")),
            (.presencePlatform, "presence:scholar", .presence("scholar")),
            (.rssArticle, "rss:https://x.org/a:b", .rssArticle("https://x.org/a:b")),
            (.rssFeed, "rss:feed:f1", .rssFeed("f1")),
            (.reminder, "reminders:\(s)", .reminder(u)),
            (.event, "calendar:\(s)", .event(u)),
            (.financeAccount, "finance:account:\(s)", .financeAccount(u)),
            (.financeHolding, "finance:holding:\(s)", .financeHolding(u)),
            (.financeTransaction, "finance:txn:\(s)", .financeTransaction(u)),
            (.subscription, "subscriptions:\(s)", .subscription(u)),
            (.voiceMemo, "voiceMemos:\(s)", .voiceMemo(u)),
            (.counter, "counters:\(s)", .counter(u)),
            (.note, "notes:\(s)", .note(u)),
            (.saved, "saved:s-1", .saved("s-1")),
        ]
    }

    func testEveryKindHasASample() {
        XCTAssertEqual(Set(samples.map(\.kind)), Set(SearchHitKind.allCases))
    }

    func testEveryHitOpensItsOwnItem() {
        for s in samples {
            let route = SearchRoutes.route(searchID: s.id)
            XCTAssertEqual(route, s.route, s.id)
            XCTAssertEqual(route?.kind, s.kind, s.id)
            XCTAssertEqual(SearchRoutes.kind(searchID: s.id), s.kind, s.id)
            XCTAssertEqual(s.kind.section, s.route.section, s.id)
            // The link survives its text form (reminders, widgets).
            XCTAssertEqual(ItemRoute(string: s.route.string)?.kind, s.kind, s.id)
        }
    }

    func testEveryIndexedSectionHasAKindAndTheJournalHasNone() {
        let withKinds = Set(SearchHitKind.allCases.map(\.section))
        for section in AppSection.allCases where !SearchIndex.neverIndexed.contains(section) && section != .music {
            XCTAssertTrue(withKinds.contains(section), "\(section) has no search hit kind")
        }
        XCTAssertFalse(withKinds.contains(.journal))
    }

    func testPresentationMatchesWhatEachSectionDoes() {
        let sheets: Set<SearchHitKind> = [.book, .reminder, .subscription, .event, .financeHolding, .financeTransaction]
        let fullScreen: Set<SearchHitKind> = [.smileMedia]
        for s in samples {
            let expected: ItemPresentation = sheets.contains(s.kind) ? .sheet : fullScreen.contains(s.kind) ? .fullScreen : .push
            XCTAssertEqual(s.route.presentation, expected, s.id)
            XCTAssertEqual(s.route.opensAsSheet, expected == .sheet, s.id)
        }
    }

    func testJournalHitsNeverRoute() {
        XCTAssertNil(SearchRoutes.route(searchID: "journal:\(u.uuidString)"))
        XCTAssertNil(SearchRoutes.kind(searchID: "journal:entry"))
        XCTAssertNil(ItemRoute(searchID: "journal:e1"))
        XCTAssertNil(ItemRoute(string: "nowfrog://open/journal/e1")?.kind)
    }

    func testJournalHitsNeverExist() async {
        let index = SearchIndex()
        await index.replace(section: .journal, items: [SearchItem(id: "journal:e1", section: .journal, title: "Secret frog")])
        await index.upsert(SearchItem(id: "journal:e2", section: .journal, title: "Secret frog two"))
        let all = await index.search("secret")
        XCTAssertTrue(all.isEmpty)
        let scoped = await index.search("secret", sections: [.journal])
        XCTAssertTrue(scoped.isEmpty)
    }

    func testMalformedHitsDoNotRoute() {
        for id in ["", "books", "books:", "planets:1", "movies:abc", "shop:x", "tvShows:show:", "tvShows:ep:1371",
                   "tvShows:other:1", "rss:feed:", "wardrobe:item:not-a-uuid", "wardrobe:sock:\(u.uuidString)",
                   "exploreit:tag:", "reminders:nope", "calendar:nope", "presence:myspace", "finance:txn:x",
                   "finance:other:\(u.uuidString)", "counters:", "music:track:1"] {
            XCTAssertNil(SearchRoutes.route(searchID: id), id)
        }
    }

    func testRoutesFromTheRealIndexers() {
        let jeansID = UUID()
        let look = WardrobeLook(name: "Friday", pieces: [LookPiece(itemId: jeansID, x: 0.5, y: 0.5, scale: 0.5, z: 0)])
        let jeans = WardrobeItem(id: jeansID, name: "Jeans", category: .bottoms)
        let wardrobe = WardrobeSearch.items(WardrobeSnapshot(items: [jeans], looks: [look], wears: []))
        XCTAssertEqual(wardrobe.map { SearchRoutes.route(searchID: $0.id) }, [.wardrobeItem(jeansID), .wardrobeLook(look.id)])

        var doc = TVDocument()
        doc.shows = ["7": ShowSnapshot(id: .number(7), name: "Seven")]
        let tv = TVSearchItems.items(doc, episodes: ["7": [Episode(season: 3, number: 4, name: "Four")]])
        XCTAssertEqual(Set(tv.compactMap { SearchRoutes.route(searchID: $0.id) }),
                       [.tvShow("7"), .tvEpisode(show: "7", episode: "3-4")])

        let life = LifeSearch.reminders(RemindersSnapshot(lists: [], reminders: [Reminder(id: u, listId: UUID(), title: "Call")]))
        XCTAssertEqual(life.map { SearchRoutes.route(searchID: $0.id) }, [.reminder(u)])

        for item in PresenceSearch.items() {
            XCTAssertEqual(SearchRoutes.route(searchID: item.id)?.kind, .presencePlatform, item.id)
        }
    }

    func testAssistantRoutesKeepTheDiaryAndFinanceOut() {
        for s in samples {
            let exposed = AssistantRoutes.exposes(s.kind.section)
            XCTAssertEqual(AssistantRoutes.route(searchID: s.id), exposed ? s.route : nil, s.id)
        }
    }
}

final class LifeSearchTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_765_000_000)

    func testReminders() {
        let list = ReminderList(name: "Errands")
        let open = Reminder(listId: list.id, title: "Buy milk", notes: "Oat", due: DueDate(date: t0, hasTime: false),
                            subtasks: [Subtask(title: "Check fridge")])
        let done = Reminder(listId: list.id, title: "Old", completedAt: t0)
        let items = LifeSearch.reminders(RemindersSnapshot(lists: [list], reminders: [open, done]))
        XCTAssertEqual(items.map(\.id), ["reminders:\(open.id.uuidString)", "reminders:\(done.id.uuidString)"])
        XCTAssertTrue(items.allSatisfy { $0.section == .reminders })
        XCTAssertEqual(items[0].title, "Buy milk")
        XCTAssertEqual(items[0].subtitle, "Errands")
        XCTAssertTrue(items[0].body.contains("Oat") && items[0].body.contains("Check fridge"))
        XCTAssertEqual(items[0].date, t0)
        XCTAssertEqual(items[1].subtitle, "Errands · Completed")
    }

    func testCounters() {
        let c = Counter(name: "Coffee", archived: true)
        let items = LifeSearch.counters([c])
        XCTAssertEqual(items.map(\.id), ["counters:\(c.id.uuidString)"])
        XCTAssertEqual(items[0].title, "Coffee")
        XCTAssertEqual(items[0].subtitle, "Counter · Archived")
    }

    func testSubscriptionsCarryNoAmounts() {
        let s = SubscriptionItem(name: "Netflix", amount: 17.99, cycle: .monthly, startDate: t0, nextRenewal: t0,
                                 category: "Streaming", notes: "Family plan")
        let items = LifeSearch.subscriptions([s])
        XCTAssertEqual(items.map(\.id), ["subscriptions:\(s.id.uuidString)"])
        XCTAssertEqual(items[0].subtitle, "Streaming · monthly")
        XCTAssertEqual(items[0].body, "Family plan")
        XCTAssertFalse((items[0].subtitle + items[0].body).contains("17"))
    }

    func testEvents() {
        let cal = EventCalendar(name: "Home")
        let e = CalendarEvent(calendarId: cal.id, title: "Dentist", location: "Via Roma", notes: "Bring card",
                              time: .timed(start: t0, end: t0.addingTimeInterval(3600), timeZone: "Europe/Rome"))
        let items = LifeSearch.events(CalendarSnapshot(calendars: [cal], events: [e]))
        XCTAssertEqual(items.map(\.id), ["calendar:\(e.id.uuidString)"])
        XCTAssertEqual(items[0].title, "Dentist")
        XCTAssertEqual(items[0].subtitle, "Home · Via Roma")
        XCTAssertEqual(items[0].body, "Bring card")
        XCTAssertEqual(items[0].date, t0)
    }

    func testPresencePlatforms() {
        let items = PresenceSearch.items()
        XCTAssertEqual(items.map(\.id), PresencePlatform.allCases.map { "presence:\($0.rawValue)" })
        XCTAssertEqual(items.first { $0.id == "presence:scholar" }?.title, "Google Scholar")
    }

    func testRepresentativeOccurrenceIsTheNextOneElseTheLast() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Rome")!
        let id = UUID()
        let weekly = CalendarEvent(calendarId: id, title: "Yoga",
                                   time: .timed(start: t0, end: t0.addingTimeInterval(3600), timeZone: "Europe/Rome"),
                                   recurrence: EventRecurrence(unit: .week))
        let now = t0.addingTimeInterval(10 * 86_400)
        let next = CalendarQueries.representativeOccurrence(of: weekly, now: now, calendar: cal)
        XCTAssertEqual(next?.start, t0.addingTimeInterval(14 * 86_400))

        let once = CalendarEvent(calendarId: id, title: "Past",
                                 time: .timed(start: t0, end: t0.addingTimeInterval(3600), timeZone: "Europe/Rome"))
        XCTAssertEqual(CalendarQueries.representativeOccurrence(of: once, now: now, calendar: cal)?.start, t0)
    }
}
