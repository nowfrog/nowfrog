import XCTest
@testable import NowfrogCore

final class AssistantMatchTests: XCTestCase {
    func testFoldsCaseAccentsAndPunctuation() {
        XCTAssertEqual(AssistantMatch.fold("  Amélie: Le Fabuleux—Destin! "), "amelie le fabuleux destin")
        XCTAssertEqual(AssistantMatch.fold("Spider-Man"), "spider man")
    }

    func testRanksExactThenPrefixThenWordsThenContains() {
        let names = ["The Office (US)", "Office Space", "The Office", "Back Office Stories", "Offices"]
        XCTAssertEqual(AssistantMatch.rank("the office", names, name: { $0 }),
                       ["The Office", "The Office (US)", "Office Space", "Back Office Stories"])
        XCTAssertEqual(AssistantMatch.rank("office", names, name: { $0 }),
                       ["The Office", "Office Space", "The Office (US)", "Offices", "Back Office Stories"])
    }

    func testAllWordsInAnyOrderMatch() {
        XCTAssertEqual(AssistantMatch.rank("rings lord", ["The Lord of the Rings", "Rings"], name: { $0 }),
                       ["The Lord of the Rings"])
    }

    func testLeadingArticleIsOptional() {
        XCTAssertEqual(AssistantMatch.rank("Bear", ["The Bear", "Bearing"], name: { $0 }), ["The Bear", "Bearing"])
    }

    func testEmptyQueryMatchesNothing() {
        XCTAssertEqual(AssistantMatch.rank("  ", ["A"], name: { $0 }), [])
    }

    func testBestPicksTheTopOnlyWhenUnambiguous() {
        XCTAssertEqual(AssistantMatch.best("dune", ["Dune", "Dune Messiah"], name: { $0 }), "Dune")
        XCTAssertNil(AssistantMatch.best("dune", ["Dune", "DUNE"], name: { $0 }))
        XCTAssertEqual(AssistantMatch.best("messiah", ["Dune", "Dune Messiah"], name: { $0 }), "Dune Messiah")
    }
}

final class AssistantFormatTests: XCTestCase {
    func testNumbersAreGroupedAndTrimmed() {
        XCTAssertEqual(AssistantFormat.number(1234567), "1,234,567")
        XCTAssertEqual(AssistantFormat.number(12.5), "12.5")
        XCTAssertEqual(AssistantFormat.number(-1200), "-1,200")
        XCTAssertEqual(AssistantFormat.number(0), "0")
    }

    func testMoney() {
        XCTAssertEqual(AssistantFormat.money(Decimal(string: "1234.5")!, currency: "EUR"), "€1,234.50")
        XCTAssertEqual(AssistantFormat.money(Decimal(string: "-12")!, currency: "USD"), "-$12.00")
        XCTAssertEqual(AssistantFormat.money(Decimal(string: "7.256")!, currency: "CHF"), "7.26 CHF")
    }

    func testTimeAndDay() {
        let rome = calendar("Europe/Rome")
        XCTAssertEqual(AssistantFormat.time(at(2026, 12, 10, 9, 5, rome), calendar: rome), "9:05")
        let now = at(2026, 12, 10, 12, 0, rome)
        XCTAssertEqual(AssistantFormat.day(at(2026, 12, 10, 20, 0, rome), now: now, calendar: rome), "today")
        XCTAssertEqual(AssistantFormat.day(at(2026, 12, 11, 8, 0, rome), now: now, calendar: rome), "tomorrow")
        XCTAssertEqual(AssistantFormat.day(at(2026, 12, 18, 8, 0, rome), now: now, calendar: rome), "Friday 18 December")
    }

    func testListJoinsWithAnd() {
        XCTAssertEqual(AssistantFormat.list([]), "")
        XCTAssertEqual(AssistantFormat.list(["a"]), "a")
        XCTAssertEqual(AssistantFormat.list(["a", "b"]), "a and b")
        XCTAssertEqual(AssistantFormat.list(["a", "b", "c"]), "a, b and c")
    }
}

final class AssistantSpeechTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    // MARK: Books

    func testReadingOneBook() {
        let b = AssistantSpeech.ReadingBook(title: "Dune", author: "Frank Herbert", page: 120, pages: 412)
        XCTAssertEqual(AssistantSpeech.reading([b]), "You're reading Dune by Frank Herbert, page 120 of 412 (29%).")
    }

    func testReadingSeveralBooksAndNone() {
        let a = AssistantSpeech.ReadingBook(title: "Dune", author: "", page: 0, pages: 0)
        let b = AssistantSpeech.ReadingBook(title: "Emma", author: "Jane Austen", page: 50, pages: 0)
        XCTAssertEqual(AssistantSpeech.reading([a, b]), "You're reading 2 books: Dune and Emma by Jane Austen (page 50).")
        XCTAssertEqual(AssistantSpeech.reading([]), "You're not reading anything right now.")
    }

    func testBookProgressConfirmation() {
        XCTAssertEqual(AssistantSpeech.bookProgress(title: "Dune", page: 200, pages: 400), "Dune: page 200 of 400 (50%).")
        XCTAssertEqual(AssistantSpeech.bookProgress(title: "Dune", page: 20, pages: 0), "Dune: page 20.")
    }

    // MARK: TV

    func testNextEpisodeAiredWithMoreLeft() {
        let s = AssistantSpeech.nextEpisode(show: "Severance",
                                            next: .init(season: 2, number: 3, name: "Who Is Alive?", airDate: nil),
                                            left: 4, upcoming: nil, now: at(2026, 12, 10), calendar: rome)
        XCTAssertEqual(s, "Next for Severance: season 2, episode 3, “Who Is Alive?”. 4 more aired after it.")
    }

    func testNextEpisodeUpToDateWithUpcoming() {
        let up = AssistantSpeech.EpisodeInfo(season: 3, number: 1, name: "", airDate: at(2026, 12, 11, 21, 0, rome))
        let s = AssistantSpeech.nextEpisode(show: "Severance", next: nil, left: 0, upcoming: up,
                                            now: at(2026, 12, 10), calendar: rome)
        XCTAssertEqual(s, "You're up to date with Severance. Season 3, episode 1 airs tomorrow.")
    }

    func testNextEpisodeNothingKnown() {
        XCTAssertEqual(AssistantSpeech.nextEpisode(show: "Lost", next: nil, left: 0, upcoming: nil, now: at(2026, 12, 10), calendar: rome),
                       "You're up to date with Lost. No new episode is announced.")
        XCTAssertEqual(AssistantSpeech.nextEpisode(show: "Lost", next: .init(season: 1, number: 1, name: "", airDate: nil), left: 1,
                                                   upcoming: nil, now: at(2026, 12, 10), calendar: rome),
                       "Next for Lost: season 1, episode 1. 1 more aired after it.")
    }

    func testEpisodeMarked() {
        XCTAssertEqual(AssistantSpeech.episodeMarked(show: "Lost", season: 1, number: 2, nextLeft: 3),
                       "Marked Lost season 1, episode 2 as watched. 3 left to watch.")
        XCTAssertEqual(AssistantSpeech.episodeMarked(show: "Lost", season: 1, number: 2, nextLeft: 0),
                       "Marked Lost season 1, episode 2 as watched. You're up to date.")
    }

    // MARK: Presence

    func testPresenceHeadlineWithWeekChange() {
        let r = PresenceReading(platform: .youtube, status: .ok, metrics: ["subscribers": 1234, "views": 56789, "videos": 42])
        XCTAssertEqual(AssistantSpeech.presence(.youtube, reading: r, weekChange: 12),
                       "YouTube: 1,234 subscribers (+12 this week), 56,789 views, 42 videos.")
    }

    func testPresenceScholarKeepsTheFirstThreeMetricsAndNegativeChange() {
        let r = PresenceReading(platform: .scholar, status: .ok,
                                metrics: ["citations": 980, "publications": 31, "hIndex": 14, "i10Index": 20])
        XCTAssertEqual(AssistantSpeech.presence(.scholar, reading: r, weekChange: -2),
                       "Google Scholar: 980 citations (-2 this week), 31 papers, 14 h-index.")
    }

    func testPresenceMissing() {
        XCTAssertEqual(AssistantSpeech.presence(.instagram, reading: nil, weekChange: nil),
                       "No Instagram numbers yet. Add your profile in Social › Presence.")
        XCTAssertEqual(AssistantSpeech.presence(.instagram, reading: PresenceReading(platform: .instagram, status: .ok,
                                                                                    metrics: ["followers": 500]), weekChange: 0),
                       "Instagram: 500 followers.")
    }

    // MARK: Shop

    func testShopSales() {
        XCTAssertEqual(AssistantSpeech.shopSales(count: 3, revenue: Decimal(string: "120.5")!),
                       "3 FrogShop sales this month, for €120.50.")
        XCTAssertEqual(AssistantSpeech.shopSales(count: 1, revenue: 0), "1 FrogShop sale this month.")
        XCTAssertEqual(AssistantSpeech.shopSales(count: 0, revenue: 0), "No FrogShop sales this month yet.")
    }

    // MARK: Agenda

    func testAgendaWithEventsAndReminders() {
        let now = at(2026, 12, 10, 8, 0, rome)
        let events = [timedEvent(at(2026, 12, 10, 9, 0, rome), 60, title: "Dentist"),
                      allDayEvent(EventDay(2026, 12, 10), EventDay(2026, 12, 10), title: "Holiday")]
        let range = TodayAgenda.range(now: now, calendar: rome)
        let occ = CalendarQueries.visibleOccurrences(events, calendars: [EventCalendar(id: testCalendarID, name: "Home")],
                                                     from: range.from, to: range.to, calendar: rome)
        let agenda = TodayAgenda.make(occ, now: now, calendar: rome)
        let list = UUID()
        let reminders = TodayReminders(items: [Reminder(listId: list, title: "Call mum", due: DueDate(date: at(2026, 12, 10, 18, 0, rome), hasTime: true)),
                                               Reminder(listId: list, title: "Pay rent", due: DueDate(date: at(2026, 12, 9, 0, 0, rome), hasTime: false))],
                                       overdue: 1, total: 2)
        XCTAssertEqual(AssistantSpeech.agenda(agenda, reminders: reminders, now: now, calendar: rome),
                       "Today: Holiday all day and Dentist at 9:00. Reminders: Call mum at 18:00 and Pay rent (overdue).")
    }

    func testAgendaEmptyMentionsTheNextEvent() {
        let now = at(2026, 12, 10, 8, 0, rome)
        let events = [timedEvent(at(2026, 12, 12, 10, 0, rome), 60, title: "Lunch")]
        let range = TodayAgenda.range(now: now, calendar: rome)
        let occ = CalendarQueries.visibleOccurrences(events, calendars: [EventCalendar(id: testCalendarID, name: "Home")],
                                                     from: range.from, to: range.to, calendar: rome)
        let agenda = TodayAgenda.make(occ, now: now, calendar: rome)
        XCTAssertEqual(AssistantSpeech.agenda(agenda, reminders: TodayReminders(items: [], overdue: 0, total: 0), now: now, calendar: rome),
                       "Nothing on today. Next: Lunch on Saturday 12 December at 10:00.")
    }

    func testAgendaMoreRemindersThanListed() {
        let now = at(2026, 12, 10, 8, 0, rome)
        let agenda = TodayAgenda.make([], now: now, calendar: rome)
        let list = UUID()
        let r = TodayReminders(items: [Reminder(listId: list, title: "A")], overdue: 0, total: 4)
        XCTAssertEqual(AssistantSpeech.agenda(agenda, reminders: r, now: now, calendar: rome),
                       "No events today. Reminders: A and 3 more.")
    }

    // MARK: Activity

    func testActivity() {
        XCTAssertEqual(AssistantSpeech.activity(total: 12, sections: [("Music", 5), ("Books", 4), ("Counters", 2), ("RSS", 1)]),
                       "12 things recorded today: 5 in Music, 4 in Books, 2 in Counters and 1 more.")
        XCTAssertEqual(AssistantSpeech.activity(total: 1, sections: [("Books", 1)]), "1 thing recorded today: 1 in Books.")
        XCTAssertEqual(AssistantSpeech.activity(total: 0, sections: []), "Nothing recorded yet today.")
    }

    // MARK: Queue

    func testQueue() {
        let now = at(2026, 12, 10, 8, 0, rome)
        XCTAssertEqual(AssistantSpeech.queue(upcoming: 5, overdue: 1, next: ("nowfrog IG", at(2026, 12, 10, 18, 30, rome)), now: now, calendar: rome),
                       "5 posts waiting in the Queue, 1 overdue. Next: nowfrog IG today at 18:30.")
        XCTAssertEqual(AssistantSpeech.queue(upcoming: 1, overdue: 0, next: ("X", nil), now: now, calendar: rome),
                       "1 post waiting in the Queue. Next: X, at Buffer's next free slot.")
        XCTAssertEqual(AssistantSpeech.queue(upcoming: 0, overdue: 0, next: nil, now: now, calendar: rome), "The Queue is empty.")
    }

    // MARK: Finance

    func testFinanceCountsOnlyWhenAmountsAreOff() {
        let s = FinanceMonthSummary(spent: 1234, income: 2000, byCategory: [], missingRates: [])
        XCTAssertEqual(AssistantSpeech.finance(month: s, expenses: 23, incomes: 2, amounts: false),
                       "This month: 23 expenses and 2 incomes. Amounts stay private: turn on “Allow Siri & Claude to read amounts” in Finance settings to hear them.")
        XCTAssertEqual(AssistantSpeech.finance(month: s, expenses: 23, incomes: 2, amounts: true),
                       "This month: spent €1,234.00 in 23 expenses, received €2,000.00 in 2 incomes.")
    }

    func testTransactionLogged() {
        XCTAssertEqual(AssistantSpeech.transactionLogged(kind: AssistantTransactionKind.expense, amount: 12, currency: "EUR", account: "Revolut", payee: "Bar", amounts: true),
                       "Expense of €12.00 at Bar logged in Revolut.")
        XCTAssertEqual(AssistantSpeech.transactionLogged(kind: AssistantTransactionKind.income, amount: 12, currency: "EUR", account: "Bank", payee: "", amounts: false),
                       "Income logged in Bank.")
    }

    func testFinanceSettingDefaultsOffAndDecodesOldFiles() throws {
        XCTAssertFalse(FinanceSettings().assistantAmounts)
        let old = try JSONDecoder().decode(FinanceSettings.self, from: Data(#"{"incomeAmountsInNotifications":true}"#.utf8))
        XCTAssertFalse(old.assistantAmounts)
        var on = FinanceSettings()
        on.assistantAmounts = true
        let back = try JSONDecoder().decode(FinanceSettings.self, from: JSONEncoder().encode(on))
        XCTAssertTrue(back.assistantAmounts)
    }
}

final class AssistantRoutesTests: XCTestCase {
    func testSearchIDsBecomeItemRoutes() {
        XCTAssertEqual(AssistantRoutes.route(searchID: "books:abc"), .book("abc"))
        XCTAssertEqual(AssistantRoutes.route(searchID: "movies:603"), .movie(603, list: nil))
        XCTAssertEqual(AssistantRoutes.route(searchID: "tvShows:show:1371"), .tvShow("1371"))
        XCTAssertEqual(AssistantRoutes.route(searchID: "tvShows:ep:1371:1-2"), .tvEpisode(show: "1371", episode: "1-2"))
        XCTAssertEqual(AssistantRoutes.route(searchID: "games:g1"), .game("g1"))
        XCTAssertEqual(AssistantRoutes.route(searchID: "shop:42"), .shopItem(42))
        XCTAssertEqual(AssistantRoutes.route(searchID: "rss:https://x.org/a"), .rssArticle("https://x.org/a"))
        XCTAssertEqual(AssistantRoutes.route(searchID: "social:d-1"), .socialPost("d-1"))
        let id = UUID()
        XCTAssertEqual(AssistantRoutes.route(searchID: "voiceMemos:\(id.uuidString)"), .voiceMemo(id))
    }

    func testFeedsAndWardrobeOpenTheirItem() {
        XCTAssertEqual(AssistantRoutes.route(searchID: "rss:feed:f1"), .rssFeed("f1"))
        let id = UUID()
        XCTAssertEqual(AssistantRoutes.route(searchID: "wardrobe:item:\(id.uuidString)"), .wardrobeItem(id))
        XCTAssertEqual(AssistantRoutes.section(searchID: "wardrobe:item:x"), .wardrobe)
        XCTAssertNil(AssistantRoutes.route(searchID: "wardrobe:item:x"))
    }

    func testDiaryAndFinanceAreNeverExposed() {
        XCTAssertNil(AssistantRoutes.route(searchID: "journal:1"))
        XCTAssertNil(AssistantRoutes.route(searchID: "exploreit:1"))
        XCTAssertNil(AssistantRoutes.route(searchID: "smileai:1"))
        XCTAssertNil(AssistantRoutes.route(searchID: "finance:txn:1"))
        XCTAssertNil(AssistantRoutes.section(searchID: "journal:1"))
        XCTAssertNil(AssistantRoutes.section(searchID: "finance:account:1"))
        XCTAssertFalse(AssistantRoutes.exposes(.journal))
        XCTAssertFalse(AssistantRoutes.exposes(.exploreit))
        XCTAssertFalse(AssistantRoutes.exposes(.smileai))
        XCTAssertFalse(AssistantRoutes.exposes(.finance))
        XCTAssertTrue(AssistantRoutes.exposes(.books))
    }
}
