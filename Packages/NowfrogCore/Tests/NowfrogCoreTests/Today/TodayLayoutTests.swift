import Foundation
import Testing
@testable import NowfrogCore

/// Today draws last time's layout at once (placeholders where data is still loading), then settles.
@Suite struct TodayLayoutTests {
    let order = TodayCard.defaultOrder

    @Test func settledShowsOnlyTheCardsWithSomethingToShowWrappedFirst() {
        let memory = TodayLayoutMemory(cards: [.lifeClock, .calendar, .books], heights: [.calendar: 180])
        let slots = TodayLayout.slots(visible: [.lifeClock, .tvShows, .wrapped], order: order, hidden: [], memory: memory, settled: true)
        #expect(slots == [.card(.wrapped), .card(.lifeClock), .card(.tvShows)])
    }

    @Test func whileLoadingLastTimesCardsHoldTheirPlaceAndHeight() {
        let memory = TodayLayoutMemory(cards: [.lifeClock, .calendar, .reminders, .books], heights: [.calendar: 180, .books: 96])
        let slots = TodayLayout.slots(visible: [.lifeClock, .reminders, .tvShows], order: order, hidden: [], memory: memory, settled: false)
        #expect(slots == [
            .card(.lifeClock),
            .placeholder(.calendar, height: 180),
            .card(.reminders),
            .card(.tvShows),
            .placeholder(.books, height: 96),
        ])
        #expect(slots.map(\.id) == ["lifeClock", "calendar", "reminders", "tvShows", "books"])
        #expect(slots[1].isPlaceholder && !slots[0].isPlaceholder)
    }

    @Test func aCardWithNoRememberedHeightGetsTheDefaultAndHiddenCardsNeverWait() {
        let memory = TodayLayoutMemory(cards: [.lifeClock, .games, .rss], heights: [:])
        let slots = TodayLayout.slots(visible: [.lifeClock], order: order, hidden: [.rss], memory: memory, settled: false)
        #expect(slots == [.card(.lifeClock), .placeholder(.games, height: TodayLayout.placeholderHeight)])
    }

    @Test func theOwnersOrderWinsOverLastTimesOrder() {
        let memory = TodayLayoutMemory(cards: [.books, .calendar], heights: [:])
        let mine: [TodayCard] = [.calendar, .books, .lifeClock]
        let slots = TodayLayout.slots(visible: [.lifeClock], order: mine, hidden: [], memory: memory, settled: false)
        #expect(slots.map(\.card) == [.calendar, .books, .lifeClock])
    }

    @Test func newCardsCascadeInFortyMillisecondsApart() {
        let delays = TodayLayout.entrance(previous: [.lifeClock, .calendar], current: [.lifeClock, .reminders, .calendar, .books])
        #expect(delays.count == 2)
        #expect(delays[.reminders] == 0)
        #expect(abs((delays[.books] ?? 0) - 0.04) < 1e-9)
        #expect(delays[.calendar] == nil, "already on screen")
        #expect(TodayLayout.entrance(previous: [.lifeClock], current: [.lifeClock]).isEmpty)
    }

    @Test func loadingSettlesWhenNothingIsMissingWhenQuietOrAfterTheLongestWait() {
        #expect(TodayLayout.isSettled(elapsed: 0, sinceChange: 0, waiting: 0))
        #expect(!TodayLayout.isSettled(elapsed: 0.5, sinceChange: 0.5, waiting: 2))
        #expect(TodayLayout.isSettled(elapsed: 2, sinceChange: TodayLayout.quietSeconds, waiting: 2))
        #expect(!TodayLayout.isSettled(elapsed: 3, sinceChange: 0.3, waiting: 1), "data is still arriving")
        #expect(TodayLayout.isSettled(elapsed: TodayLayout.longestWait, sinceChange: 0.1, waiting: 1))
    }

    @Test func theMemoryKeepsOnlyCardIdsAndHeights() throws {
        var m = TodayLayoutMemory()
        m.remember(cards: [.lifeClock, .calendar])
        let first = m.setHeight(180.4, for: .calendar)
        let tiny = m.setHeight(180.6, for: .calendar)
        let bigger = m.setHeight(220, for: .calendar)
        let empty = m.setHeight(0, for: .books)
        #expect(first)
        #expect(!tiny, "under a point: no change")
        #expect(bigger)
        #expect(!empty, "an empty measure is not kept")
        #expect(m.height(.calendar) == 220)

        let data = try JSONEncoder().encode(m)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("calendar") && json.contains("220"))
        #expect(try JSONDecoder().decode(TodayLayoutMemory.self, from: data) == m)

        // tolerant: a card this version does not know is dropped
        let old = #"{"cards":["lifeClock","journal","books"],"heights":{"books":90,"journal":40}}"#
        let decoded = try JSONDecoder().decode(TodayLayoutMemory.self, from: Data(old.utf8))
        #expect(decoded.cards == [.lifeClock, .books])
        #expect(decoded.height(.books) == 90)
        #expect(decoded.heights.count == 1)
    }

    @Test func rememberingDropsDuplicatesAndKeepsOrder() {
        var m = TodayLayoutMemory()
        m.remember(cards: [.calendar, .lifeClock, .calendar])
        #expect(m.cards == [.calendar, .lifeClock])
    }
}
