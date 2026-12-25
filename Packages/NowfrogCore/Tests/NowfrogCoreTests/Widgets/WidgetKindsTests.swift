import XCTest
@testable import NowfrogCore

/// The snapshot fields the separate widget kinds and the "Everything" page read, their privacy rules, and the
/// Focus / Everything / list layout planning.
final class WidgetExtrasSnapshotTests: XCTestCase {
    let rome = calendar("Europe/Rome")

    private func note(_ title: String, pinned: Bool, locked: Bool) -> NotesToday.Row {
        NotesToday.Row(id: UUID(), title: title, preview: locked ? "" : "secret body", modifiedAt: at(2026, 12, 8),
                       pinned: pinned, locked: locked)
    }

    func testExtrasAreBuiltFromTodaysContent() {
        let now = at(2026, 12, 8, 12, 0)
        let c = at(2026, 12, 1)
        let drafts = [
            SocialDraft(clientId: "a", text: "later today", scheduledAt: at(2026, 12, 8, 18, 0), createdAt: c),
            SocialDraft(clientId: "b", text: "tomorrow", scheduledAt: at(2026, 12, 9, 9, 0), createdAt: c),
            SocialDraft(clientId: "c", text: "missed", scheduledAt: at(2026, 12, 7, 9, 0), createdAt: c, status: .failed),
            SocialDraft(clientId: "e", text: "published", scheduledAt: at(2026, 12, 8, 9, 0), createdAt: c, status: .published),
            SocialDraft(clientId: "f", text: "no date", createdAt: c),
        ]
        let memo = VoiceMemo(title: "Idea for the paper", recordedAt: at(2026, 12, 8, 9, 0), duration: 30)
        let presence = [TodayPresenceRow(platform: .youtube, metric: .init(key: "subscribers", label: "Subscribers"),
                                         value: 1234, delta: 12)]
        let activity = TodayActivitySummary(rows: [TodayActivityRow(section: .books, today: 3, yesterday: 1),
                                                   TodayActivityRow(section: .movies, today: 0, yesterday: 4)],
                                            today: 3, yesterday: 5)
        let input = WidgetSnapshotBuilder.Input(
            now: now,
            rssTop: [.init(id: "https://a.example/1", title: "Swift 7 is out", feed: "Swift Blog"),
                     .init(id: "x2", title: "", feed: "Feed")],
            socialDrafts: drafts,
            shop: TodayShop(listed: 2, sold: 1, soldAmount: 25, recent: []),
            presence: presence, lastMemo: memo, memoCount: 7,
            notes: [note("Pinned", pinned: true, locked: false), note("Recent", pinned: false, locked: false)],
            activity: activity)
        let s = WidgetSnapshotBuilder.build(input, calendar: rome).snapshot

        XCTAssertEqual(s.rssHeadlines.map(\.title), ["Swift 7 is out", "Untitled"])
        XCTAssertEqual(s.rssHeadlines[0].link, ItemRoute.rssArticle("https://a.example/1").string)
        // Upcoming: later today, tomorrow and the undated one; the soonest time ahead is 18:00.
        XCTAssertEqual(s.socialQueued, 3)
        XCTAssertEqual(s.socialNext, at(2026, 12, 8, 18, 0))
        XCTAssertEqual(s.shop, WidgetShop(listed: 2, sold: 1))
        XCTAssertEqual(s.presence.first?.platform, "YouTube")
        XCTAssertEqual(s.presence.first?.value, 1234)
        XCTAssertEqual(s.memos?.count, 7)
        XCTAssertEqual(s.memos?.lastTitle, "Idea for the paper")
        XCTAssertEqual(s.memos?.link, ItemRoute.voiceMemo(memo.id).string)
        XCTAssertEqual(s.notes.map(\.title), ["Pinned"], "only pinned notes")
        XCTAssertEqual(s.activity?.today, 3)
        XCTAssertEqual(s.activity?.yesterday, 5)
        XCTAssertEqual(s.activity?.top.map(\.section), ["books"], "only sections with something today")
    }

    func testCountersKeepUpToSix() {
        let now = at(2026, 12, 8, 12, 0)
        let rows = (0..<8).map { i in
            TodayCounterRow(id: UUID(), name: "C\(i)", symbol: "drop", colorHex: "#00FF00", today: i, goal: nil)
        }
        let s = WidgetSnapshotBuilder.build(.init(now: now, counters: rows), calendar: rome).snapshot
        XCTAssertEqual(s.counters.count, 6)
        XCTAssertEqual(s.counters.map(\.today), [0, 1, 2, 3, 4, 5])
    }

    // MARK: Privacy

    func testLockedNotesNeverReachTheSnapshotNotEvenTheirTitle() throws {
        let now = at(2026, 12, 8, 12, 0)
        let input = WidgetSnapshotBuilder.Input(now: now, notes: [note("Bank PINs", pinned: true, locked: true),
                                                                  note("Groceries", pinned: true, locked: false)])
        let s = WidgetSnapshotBuilder.build(input, calendar: rome).snapshot
        XCTAssertEqual(s.notes.map(\.title), ["Groceries"])
        let json = String(decoding: try s.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("Bank PINs"))
        XCTAssertFalse(json.contains("secret body"), "no note text at all")
    }

    func testHiddenTodayCardsKeepMemosAndNotesOff() {
        let now = at(2026, 12, 8, 12, 0)
        let memo = VoiceMemo(title: "Memo", recordedAt: now, duration: 3)
        var input = WidgetSnapshotBuilder.Input(now: now, lastMemo: memo, memoCount: 1,
                                                notes: [note("Pinned", pinned: true, locked: false)])
        input.hiddenCards = [.voiceMemos, .notes]
        let s = WidgetSnapshotBuilder.build(input, calendar: rome).snapshot
        XCTAssertNil(s.memos)
        XCTAssertTrue(s.notes.isEmpty)
        input.hiddenCards = []
        let shown = WidgetSnapshotBuilder.build(input, calendar: rome).snapshot
        XCTAssertNotNil(shown.memos)
        XCTAssertEqual(shown.notes.count, 1)
    }

    func testNoMoneyFromTheShopOrSubscriptions() throws {
        let now = at(2026, 12, 8, 12, 0)
        let sub = SubscriptionItem(name: "Netflix", amount: Decimal(string: "17.99")!, currency: "EUR",
                                   startDate: at(2026, 1, 10), nextRenewal: at(2026, 12, 10))
        let renewals = [UpcomingRenewal(subscription: sub, date: at(2026, 12, 10), daysAway: 2)]
        let input = WidgetSnapshotBuilder.Input(now: now, renewals: renewals,
                                                shop: TodayShop(listed: 1, sold: 2, soldAmount: 987.65, recent: []))
        let s = WidgetSnapshotBuilder.build(input, calendar: rome).snapshot
        XCTAssertEqual(s.renewals.map(\.name), ["Netflix"])
        let json = String(decoding: try s.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("17.99"))
        XCTAssertFalse(json.contains("987"))
        XCTAssertFalse(json.contains("EUR"))
        XCTAssertFalse(json.lowercased().contains("amount"))
    }

    func testDiaryPhotosAndFinanceNeverAppearInTheActivityOrLinks() {
        let now = at(2026, 12, 8, 12, 0)
        let activity = TodayActivitySummary(rows: [TodayActivityRow(section: .finance, today: 4, yesterday: 0),
                                                   TodayActivityRow(section: .journal, today: 2, yesterday: 0),
                                                   TodayActivityRow(section: .games, today: 1, yesterday: 0)],
                                            today: 7, yesterday: 0)
        let s = WidgetSnapshotBuilder.build(.init(now: now, activity: activity), calendar: rome).snapshot
        XCTAssertEqual(s.activity?.top.map(\.section), ["games"])

        // A snapshot written by someone else is cleaned on reading.
        var bad = WidgetSnapshot.empty(now)
        bad.rssHeadlines = [WidgetHeadline(id: "1", title: "ok", feed: "f", link: ItemRoute.rssArticle("1").string),
                            WidgetHeadline(id: "2", title: "acct", feed: "f",
                                           link: ItemRoute.financeAccount(UUID()).string)]
        bad.notes = [WidgetNote(id: UUID(), title: "diary", link: ItemRoute(section: .journal, id: "x").string)]
        bad.memos = WidgetMemos(count: 1, lastTitle: "photo", lastDate: now, link: ItemRoute.explorePhoto("p").string)
        bad.presence = [WidgetMetric(id: "y", platform: "YouTube", label: "Subs", value: 1, delta: nil,
                                     link: ItemRoute.book("b").string)]
        bad.activity = WidgetActivity(today: 3, yesterday: 0, top: [.init(section: "photos", today: 1),
                                                                    .init(section: "finance", today: 1),
                                                                    .init(section: "books", today: 1)])
        let clean = WidgetPrivacy.sanitized(bad)
        XCTAssertEqual(clean.rssHeadlines.map(\.title), ["ok"])
        XCTAssertTrue(clean.notes.isEmpty)
        XCTAssertNil(clean.memos)
        XCTAssertTrue(clean.presence.isEmpty, "a metric must link to Presence")
        XCTAssertEqual(clean.activity?.top.map(\.section), ["books"])
    }

    // MARK: Coding

    func testASnapshotFromBeforeTheExtrasStillReads() throws {
        let old = #"{"books":[],"counters":[],"events":[],"games":[],"generatedAt":1765190000,"reminders":[],"#
            + #""renewals":[],"rssUnread":4,"socialPending":1,"tv":[],"version":1}"#
        let s = try XCTUnwrap(WidgetSnapshot.decode(Data(old.utf8)))
        XCTAssertEqual(s.rssUnread, 4)
        XCTAssertTrue(s.rssHeadlines.isEmpty)
        XCTAssertEqual(s.socialQueued, 0)
        XCTAssertNil(s.shop)
        XCTAssertTrue(s.notes.isEmpty)
    }

    func testExtrasRoundTrip() throws {
        let now = at(2026, 12, 8, 12, 0)
        var s = WidgetSnapshot.empty(now)
        s.rssHeadlines = [WidgetHeadline(id: "1", title: "t", feed: "f", link: ItemRoute.rssArticle("1").string)]
        s.socialQueued = 2
        s.socialNext = at(2026, 12, 8, 18, 0)
        s.shop = WidgetShop(listed: 1, sold: 0)
        s.memos = WidgetMemos(count: 2, lastTitle: "m", lastDate: now, link: ItemRoute.voiceMemo(UUID()).string)
        s.notes = [WidgetNote(id: UUID(), title: "n", link: ItemRoute.note(UUID()).string)]
        s.activity = WidgetActivity(today: 1, yesterday: 2, top: [.init(section: "books", today: 1)])
        let back = try XCTUnwrap(WidgetSnapshot.decode(try s.encoded()))
        XCTAssertEqual(back, s)
    }

    // MARK: Moment

    func testMomentHasTomorrowCountersAndOnlyAFutureSocialTime() {
        let now = at(2026, 12, 8, 12, 0)
        let link = ItemRoute.event(UUID(), start: now).string
        func ev(_ title: String, _ start: Date, _ minutes: Double, allDay: Bool = false) -> WidgetEvent {
            WidgetEvent(id: title, title: title, start: start, end: start.addingTimeInterval(minutes * 60), isAllDay: allDay,
                        colorHex: nil, link: link)
        }
        var s = WidgetSnapshot.empty(now)
        s.events = [ev("Dinner", at(2026, 12, 8, 20, 0), 60), ev("Late", at(2026, 12, 8, 23, 30), 60),
                    ev("Holiday", at(2026, 12, 9), 24 * 60, allDay: true), ev("Dentist", at(2026, 12, 9, 9, 0), 30)]
        s.counters = [WidgetCounter(id: UUID(), name: "Coffee", symbol: "cup.and.saucer", colorHex: "#FFFFFF", today: 2,
                                    goal: 4, link: ItemRoute.counter(UUID()).string)]
        s.socialNext = at(2026, 12, 8, 13, 0)
        s.socialQueued = 1
        let m = WidgetMoment(s, at: now, calendar: rome)
        XCTAssertEqual(m.agenda.map(\.title), ["Dinner", "Late"])
        XCTAssertEqual(m.tomorrow.map(\.title), ["Holiday", "Dentist"], "the late event started today: not tomorrow's")
        XCTAssertEqual(m.counters.count, 1)
        XCTAssertEqual(m.socialNext, at(2026, 12, 8, 13, 0))
        let later = WidgetMoment(s, at: at(2026, 12, 8, 14, 0), calendar: rome)
        XCTAssertNil(later.socialNext, "a time that passed is not 'next'")
        XCTAssertTrue(m.showing(WidgetSections(agenda: false)).tomorrow.isEmpty)
    }
}

final class WidgetKindLayoutTests: XCTestCase {
    let row = WidgetLayout.Agenda(items: 20, cap: 14, rowHeight: 19, rowGap: 5)

    // MARK: Focus

    func testFocusGivesTheListTheRoomAndKeepsUpNextSmaller() {
        let plan = WidgetLayout.focus(height: 520, header: 44, gap: 10, agenda: row, upNext: (strip: 44, line: 16),
                                      footer: 14)
        XCTAssertEqual(plan.agendaRows, 14, "about 14 rows on the 4×6 page")
        XCTAssertEqual(plan.upNextHeight, 44)
        XCTAssertTrue(plan.showsFooter)
        XCTAssertLessThan(plan.upNextHeight, row.height(plan.agendaRows))
        XCTAssertLessThanOrEqual(plan.used, 520)
    }

    func testFocusShortListGetsTheOneLineUpNext() {
        let short = WidgetLayout.Agenda(items: 1, cap: 14, rowHeight: 19, rowGap: 5)
        let plan = WidgetLayout.focus(height: 520, header: 44, gap: 10, agenda: short, upNext: (strip: 44, line: 16),
                                      footer: 14)
        XCTAssertEqual(plan.agendaRows, 1)
        XCTAssertEqual(plan.upNextHeight, 16, "never taller than the list")
        let tiny = WidgetLayout.focus(height: 520, header: 44, gap: 10, agenda: short, upNext: (strip: 44, line: 22),
                                      footer: 14)
        XCTAssertEqual(tiny.upNextHeight, 0)
    }

    func testFocusOnATightPageDropsTheFooterThenShrinksUpNext() {
        // header 44 + gap; minimum 3 rows = 67; strip 44 + gap; footer 14 + gap
        let plan = WidgetLayout.focus(height: 44 + 10 + 67 + 54 + 5, header: 44, gap: 10, agenda: row,
                                      upNext: (strip: 44, line: 16), footer: 14)
        XCTAssertFalse(plan.showsFooter)
        XCTAssertEqual(plan.upNextHeight, 44)
        let tighter = WidgetLayout.focus(height: 44 + 10 + 67 + 20, header: 44, gap: 10, agenda: row,
                                         upNext: (strip: 44, line: 16), footer: 14)
        XCTAssertFalse(tighter.showsFooter)
        XCTAssertEqual(tighter.upNextHeight, 0)
        XCTAssertGreaterThanOrEqual(tighter.agendaRows, 3)
        XCTAssertLessThanOrEqual(tighter.used, 44 + 10 + 67 + 20)
    }

    func testSplitSharesRowsBetweenEventsRemindersAndTomorrow() {
        XCTAssertTrue(WidgetLayout.split(events: 10, reminders: 10, tomorrow: 5, limit: 14) == (7, 7, 0))
        XCTAssertTrue(WidgetLayout.split(events: 2, reminders: 10, tomorrow: 5, limit: 14) == (2, 10, 2))
        XCTAssertTrue(WidgetLayout.split(events: 10, reminders: 2, tomorrow: 5, limit: 14) == (10, 2, 2))
        XCTAssertTrue(WidgetLayout.split(events: 0, reminders: 0, tomorrow: 3, limit: 14) == (0, 0, 3))
        XCTAssertTrue(WidgetLayout.split(events: 5, reminders: 0, tomorrow: 0, limit: 3) == (3, 0, 0))
    }

    // MARK: Lists

    func testListKeepsTheHeaderAndDropsTheFooterFirst() {
        let rows = WidgetLayout.Agenda(items: 12, cap: 12, rowHeight: 19, rowGap: 6)
        let roomy = WidgetLayout.list(height: 326, header: 40, gap: 10, rows: rows, footer: 14)
        XCTAssertTrue(roomy.showsFooter)
        XCTAssertLessThanOrEqual(roomy.used, 326)
        let small = WidgetLayout.list(height: 130, header: 40, gap: 8, rows: rows, footer: 14)
        XCTAssertFalse(small.showsFooter)
        XCTAssertGreaterThanOrEqual(small.agendaRows, 1)
        XCTAssertLessThanOrEqual(small.used, 130)
    }

    // MARK: Dashboard

    private func block(_ id: String, _ h: Double, _ p: Int, half: Bool = true) -> WidgetLayout.Block {
        WidgetLayout.Block(id: id, height: h, priority: p, halfWidth: half)
    }

    func testPackPairsHalfBlocksInOrder() {
        let rows = WidgetLayout.pack([block("a", 50, 1), block("b", 40, 1), block("c", 30, 1, half: false),
                                      block("d", 20, 1), block("e", 20, 1, half: false), block("f", 10, 1)])
        XCTAssertEqual(rows.map { $0.map(\.id) }, [["a", "b"], ["c"], ["d"], ["e"], ["f"]])
        XCTAssertEqual(WidgetLayout.stackHeight([block("a", 50, 1), block("b", 40, 1)], gap: 8), 58)
    }

    func testDashboardKeepsEverythingWhenItFitsAndGrowsTheAgenda() {
        let agenda = WidgetLayout.Agenda(items: 6, cap: 5, rowHeight: 15, rowGap: 3)
        let blocks = [block("watch", 52, 90), block("read", 52, 85), block("counters", 46, 70, half: false)]
        let plan = WidgetLayout.dashboard(height: 520, header: 40, gap: 8, agenda: agenda, blocks: blocks, footer: 12)
        XCTAssertEqual(plan.rows, [["watch", "read"], ["counters"]])
        XCTAssertEqual(plan.agendaRows, 5)
        XCTAssertTrue(plan.showsFooter)
        XCTAssertLessThanOrEqual(plan.used, 520)
    }

    func testDashboardDropsTheFooterThenTheLowestPriorityBlocks() {
        let agenda = WidgetLayout.Agenda(items: 6, cap: 5, rowHeight: 15, rowGap: 3)
        let blocks = [block("watch", 52, 90), block("read", 52, 85), block("counters", 46, 70, half: false),
                      block("rss", 42, 60), block("renewals", 42, 65), block("shop", 29, 40), block("activity", 29, 30)]
        // header 48 + agenda (3 rows) 59 + watch/read 60 + counters 54 = 221: room for one more row at most
        let plan = WidgetLayout.dashboard(height: 230 + 50, header: 40, gap: 8, agenda: agenda, blocks: blocks, footer: 12)
        XCTAssertFalse(plan.showsFooter)
        XCTAssertEqual(plan.blocks, ["watch", "read", "counters", "rss", "renewals"])
        XCTAssertLessThanOrEqual(plan.used, 280)
        XCTAssertGreaterThanOrEqual(plan.agendaRows, 3)

        let tiny = WidgetLayout.dashboard(height: 120, header: 40, gap: 8, agenda: agenda, blocks: blocks, footer: 12)
        XCTAssertTrue(tiny.blocks.isEmpty, "the header and the agenda's minimum come first")
        XCTAssertEqual(tiny.agendaRows, 3)
    }

    func testDashboardWithoutAnAgenda() {
        let plan = WidgetLayout.dashboard(height: 100, header: 30, gap: 8, agenda: nil,
                                          blocks: [block("a", 40, 2, half: false), block("b", 40, 1, half: false)],
                                          footer: nil)
        XCTAssertEqual(plan.blocks, ["a"])
        XCTAssertEqual(plan.agendaRows, 0)
        XCTAssertLessThanOrEqual(plan.used, 100)
    }
}
