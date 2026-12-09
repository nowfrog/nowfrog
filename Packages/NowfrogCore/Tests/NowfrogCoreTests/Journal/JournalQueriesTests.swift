import XCTest
@testable import NowfrogCore

final class JournalQueriesTests: XCTestCase {
    let cal = calendar()

    func entry(_ date: Date, _ title: String = "", text: String = "x", tags: [String] = [], place: String? = nil,
               bookmarked: Bool = false, attachments: [JournalAttachment] = [], mood: JournalMood? = nil) -> JournalEntry {
        JournalEntry(id: UUID(), date: date, createdAt: date, updatedAt: date, title: title, text: text, mood: mood,
                     tags: tags, bookmarked: bookmarked, location: place.map { JournalLocation(name: $0) },
                     attachments: attachments)
    }

    func testSearchFoldsAccentsAndNeedsEveryWord() {
        let a = entry(at(2026, 12, 1), "Città vecchia", text: "Gelato with Marta", tags: ["summer"])
        let b = entry(at(2026, 12, 2), "Work", text: "Long meeting", place: "Messina")
        let c = entry(at(2026, 12, 3), "Swim", text: "Cold sea", tags: ["sea"])
        let all = [a, b, c]
        XCTAssertEqual(JournalQuery.search(all, "citta marta").map(\.id), [a.id])
        XCTAssertEqual(JournalQuery.search(all, "MESSINA").map(\.id), [b.id])
        XCTAssertEqual(JournalQuery.search(all, "sea").map(\.id), [c.id])
        XCTAssertEqual(JournalQuery.search(all, "  ").count, 3, "an empty query keeps everything")
        XCTAssertTrue(JournalQuery.search(all, "citta meeting").isEmpty)
    }

    func testFilters() {
        let photo = JournalAttachment(kind: .photo, fileName: "photo-1.jpg")
        let audio = JournalAttachment(kind: .audio, fileName: "audio-1.m4a")
        let a = entry(at(2026, 12, 1), bookmarked: true)
        let b = entry(at(2026, 12, 2), attachments: [photo])
        let c = entry(at(2026, 12, 3), tags: ["Sea"], place: "Lido", attachments: [audio])
        let all = [a, b, c]
        XCTAssertEqual(JournalQuery.filter(all, .bookmarked).map(\.id), [a.id])
        XCTAssertEqual(JournalQuery.filter(all, .photos).map(\.id), [b.id])
        XCTAssertEqual(JournalQuery.filter(all, .audio).map(\.id), [c.id])
        XCTAssertEqual(JournalQuery.filter(all, .places).map(\.id), [c.id])
        XCTAssertEqual(JournalQuery.filter(all, .tag("sea")).map(\.id), [c.id])
        XCTAssertEqual(JournalQuery.filter(all, .all).count, 3)
        XCTAssertEqual(JournalQuery.allTags(all + [entry(Date(), tags: ["art", "sea"])]), ["art", "Sea"])
    }

    func testSortedNewestFirstAndGroupedByMonth() {
        let a = entry(at(2026, 11, 30, 23)), b = entry(at(2026, 12, 1, 0, 30)), c = entry(at(2026, 12, 9))
        let groups = JournalQuery.byMonth([a, c, b], calendar: cal)
        XCTAssertEqual(groups.map(\.entries.count), [2, 1])
        XCTAssertEqual(groups.first?.entries.map(\.id), [c.id, b.id])
        XCTAssertEqual(wall(groups[0].month), "2026-12-01 00:00")
        XCTAssertEqual(wall(groups[1].month), "2026-11-01 00:00")
    }

    func testCalendarDaysInMonthUseTheLocalDay() {
        let entries = [entry(at(2026, 12, 1, 0, 30)), entry(at(2026, 12, 1, 22)), entry(at(2026, 12, 31, 23, 59)),
                       entry(at(2026, 11, 30, 23, 59)), entry(at(2027, 1, 1, 0, 0))]
        let days = JournalQuery.days(entries, inMonthOf: at(2026, 12, 15), calendar: cal)
        XCTAssertEqual(days, [1: 2, 31: 1])
        XCTAssertEqual(JournalQuery.entries(entries, on: at(2026, 12, 1, 9), calendar: cal).count, 2)
    }

    func testInsightsStreaksAndTotals() {
        let now = at(2026, 12, 9, 10)
        let entries = [
            entry(at(2026, 12, 9, 8), text: "one two three"),
            entry(at(2026, 12, 8, 23), text: "four"),
            entry(at(2026, 12, 8, 7), text: "five six"),
            entry(at(2026, 12, 7, 12), text: "seven"),
            // gap on the 6th
            entry(at(2026, 12, 1), text: "a"), entry(at(2026, 12, 2), text: "b"), entry(at(2026, 12, 3), text: "c"),
            entry(at(2026, 12, 4), text: "d"), entry(at(2026, 12, 5), text: "e"),
            entry(at(2025, 6, 1), text: "last year words here"),
        ]
        let i = JournalInsights.make(entries, now: now, calendar: cal)
        XCTAssertEqual(i.currentStreak, 3)
        XCTAssertEqual(i.longestStreak, 5)
        XCTAssertEqual(i.entriesThisYear, 9)
        XCTAssertEqual(i.daysThisYear, 8)
        XCTAssertEqual(i.wordsThisYear, 12)
        XCTAssertEqual(i.totalEntries, 10)
    }

    func testCurrentStreakSurvivesUntilTheDayEnds() {
        let entries = [entry(at(2026, 12, 8)), entry(at(2026, 12, 7))]
        XCTAssertEqual(JournalInsights.make(entries, now: at(2026, 12, 9, 23), calendar: cal).currentStreak, 2,
                       "nothing written yet today: yesterday's streak still counts")
        XCTAssertEqual(JournalInsights.make(entries, now: at(2026, 12, 10, 1), calendar: cal).currentStreak, 0)
        XCTAssertEqual(JournalInsights.make([], now: Date(), calendar: cal), JournalInsights())
    }

    func testMoodScale() {
        XCTAssertEqual(JournalMood.allCases.count, 7)
        XCTAssertEqual(JournalMood.veryUnpleasant.score, 1)
        XCTAssertEqual(JournalMood.veryPleasant.score, 7)
        XCTAssertEqual(JournalMood(rawValue: "slightly-pleasant"), .slightlyPleasant)
        let avg = JournalInsights.make([entry(at(2026, 12, 1), mood: .pleasant), entry(at(2026, 12, 2), mood: .neutral),
                                        entry(at(2026, 12, 3))], now: at(2026, 12, 9), calendar: cal).averageMood
        XCTAssertEqual(avg, 5)
    }
}
