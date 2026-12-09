import XCTest
@testable import NowfrogCore

/// The Journal's hard privacy rules, checked where the core can check them.
final class JournalPrivacyTests: XCTestCase {
    let cal = calendar()

    // MARK: Lock

    func testLockedUntilAuthenticatedAfterOpening() {
        var lock = JournalLock()
        XCTAssertFalse(lock.isUnlocked)
        lock.opened(at: at(2026, 12, 9, 10))
        XCTAssertFalse(lock.isUnlocked)
        lock.authenticated(at: at(2026, 12, 9, 10, 1))
        XCTAssertTrue(lock.isUnlocked)
    }

    func testTheDiaryUnlockJustBeforeOpeningCounts() {
        var lock = JournalLock()
        let t = at(2026, 12, 9, 10)
        lock.authenticated(at: t) // the Diary tab's gate
        lock.opened(at: t.addingTimeInterval(1)) // the Journal appears right after
        XCTAssertTrue(lock.isUnlocked, "one Face ID prompt, not two")
    }

    func testEveryOpeningNeedsAFreshAuthentication() {
        var lock = JournalLock()
        let t = at(2026, 12, 9, 10)
        lock.opened(at: t)
        lock.authenticated(at: t.addingTimeInterval(2))
        lock.closed()
        XCTAssertFalse(lock.isUnlocked)
        lock.opened(at: t.addingTimeInterval(60))
        XCTAssertFalse(lock.isUnlocked, "leaving the Journal and coming back asks again")
    }

    func testAnOldUnlockDoesNotOpenTheJournal() {
        var lock = JournalLock()
        let t = at(2026, 12, 9, 10)
        lock.authenticated(at: t) // unlocked the Diary for ExploreIT
        lock.opened(at: t.addingTimeInterval(300)) // switched to the Journal five minutes later
        XCTAssertFalse(lock.isUnlocked)
    }

    func testBackgroundLocksEvenWhileOpen() {
        var lock = JournalLock()
        let t = at(2026, 12, 9, 10)
        lock.opened(at: t)
        lock.authenticated(at: t)
        lock.backgrounded()
        XCTAssertFalse(lock.isUnlocked)
        XCTAssertNotNil(lock.openedAt, "still on screen: unlocking again shows it")
        lock.authenticated(at: t.addingTimeInterval(600))
        XCTAssertTrue(lock.isUnlocked)
    }

    // MARK: Never outside the Journal

    func testSearchIndexRefusesJournalItems() async {
        let idx = SearchIndex()
        await idx.replace(section: .journal, items: [SearchItem(id: "journal:1", section: .journal, title: "Secret harbour")])
        await idx.upsert(SearchItem(id: "journal:2", section: .journal, title: "Secret swim"))
        await idx.upsert(SearchItem(id: "books:1", section: .books, title: "Secret garden"))
        let r = await idx.search("secret")
        XCTAssertEqual(r.map(\.section), [.books])
        XCTAssertTrue(SearchIndex.neverIndexed.contains(.journal))
    }

    func testTodayNeverShowsTheJournal() {
        XCTAssertFalse(TodayPrivacy.isAllowed(.journal))
    }

    func testReminderNotificationsCarryNoContent() {
        var s = JournalSettings()
        s.reminderEnabled = true
        s.reminderHour = 21
        s.reminderMinute = 30
        let plan = JournalReminder.plan(s, now: at(2026, 12, 9, 22), calendar: cal, days: 3)
        XCTAssertEqual(plan.map { wall($0.at) }, ["2026-12-10 21:30", "2026-12-11 21:30", "2026-12-12 21:30"])
        XCTAssertTrue(plan.allSatisfy { $0.id.hasPrefix(JournalReminder.prefix) })
        XCTAssertEqual(Set(plan.map(\.title)), [JournalReminder.title])
        XCTAssertEqual(Set(plan.map(\.body)), [JournalReminder.body])
        let today = JournalReminder.plan(s, now: at(2026, 12, 9, 8), calendar: cal, days: 1)
        XCTAssertEqual(today.map { wall($0.at) }, ["2026-12-09 21:30"])
        s.reminderEnabled = false
        XCTAssertTrue(JournalReminder.plan(s, now: Date(), calendar: cal).isEmpty)
    }

    func testSuggestionsReadOtherSectionsButNeverTheDiary() {
        let day = at(2026, 12, 9, 20)
        func ev(_ s: AppSection, _ k: ActivityKind, _ title: String, _ when: Date = at(2026, 12, 9, 15), _ v: Decimal? = nil) -> ActivityEvent {
            ActivityEvent(section: s, kind: k, itemId: title, title: title, at: when, value: v)
        }
        let events = [
            ev(.tvShows, .watched, "Severance S2E1"), ev(.tvShows, .watched, "Severance S2E1"),
            ev(.books, .read, "Dune", at(2026, 12, 9, 22), 30),
            ev(.games, .played, "Hades", at(2026, 12, 8, 15)),
            ev(.counters, .counted, "Coffee", at(2026, 12, 9, 8), 1), ev(.counters, .counted, "Coffee", at(2026, 12, 9, 9), 1),
            ev(.exploreit, .created, "private photo"), ev(.smileai, .created, "private"),
            ev(.reminders, .edited, "Buy milk"),
        ]
        let s = JournalSuggestions.make(events, day: day, calendar: cal)
        XCTAssertEqual(s.map(\.text), ["Coffee ×2", "Watched Severance S2E1", "Read Dune"])
    }
}
