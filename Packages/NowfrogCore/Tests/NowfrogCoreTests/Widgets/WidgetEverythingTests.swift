import Foundation
import Testing
@testable import NowfrogCore

/// The Everything page (extra-large portrait): at most four blocks under the date, whole blocks dropping in the
/// approved order (summary, music, then the agenda's third row) instead of type shrinking; three cover slots that
/// close up when one is empty; the meta, music and summary lines.
@Suite struct WidgetEverythingTests {
    let covers = (caption: 60.0, minimum: 90.0, maximum: 138.0)

    private func plan(_ height: Double, items: Int = 5, covers: (caption: Double, minimum: Double, maximum: Double)? = nil,
                      music: Double? = 20, summary: Double? = 18) -> WidgetLayout.EverythingPlan {
        WidgetLayout.everything(height: height, header: 48, gap: 12, agendaItems: items, rowHeight: 20, rowGap: 5,
                                covers: covers, music: music, summary: summary)
    }

    @Test func aRoomyPageShowsEveryBlockAndAtMostFour() {
        let p = plan(490, covers: covers)
        #expect(p.agendaRows == 3)
        #expect(p.coverHeight == 138)
        #expect(p.showsMusic && p.showsSummary)
        #expect(p.blockCount == 4)
        #expect(p.used <= 490)
    }

    @Test func theAgendaNeverListsMoreThanThreeRowsAndKeepsOneForAllClear() {
        #expect(plan(2000, items: 12, covers: covers).agendaRows == 3)
        #expect(plan(2000, items: 2, covers: covers).agendaRows == 2)
        #expect(plan(2000, items: 0, covers: covers).agendaRows == 1)
    }

    @Test func whenShortTheSummaryGoesFirstThenMusicThenTheThirdRow() {
        // header 48 + 12 + agenda 70 + covers (12 + 60 + 90) = 292; music and summary 32 and 30 more
        let full = plan(354, covers: covers)
        #expect(full.showsSummary && full.showsMusic && full.agendaRows == 3)
        let noSummary = plan(353, covers: covers)
        #expect(!noSummary.showsSummary && noSummary.showsMusic && noSummary.agendaRows == 3)
        let noMusic = plan(320, covers: covers)
        #expect(!noMusic.showsSummary && !noMusic.showsMusic && noMusic.agendaRows == 3)
        let twoRows = plan(280, covers: covers)
        #expect(!twoRows.showsSummary && !twoRows.showsMusic && twoRows.agendaRows == 2)
        // never fewer than two rows, the covers never below their minimum: the rest is clipped
        let tiny = plan(150, covers: covers)
        #expect(tiny.agendaRows == 2 && tiny.coverHeight == 90)
    }

    @Test func theCoversTakeTheRoomLeftUpToTheirShape() {
        let roomy = plan(2000, covers: covers)
        #expect(roomy.coverHeight == 138)
        let between = plan(340, covers: covers, music: nil, summary: nil)
        // 340 - (48 + 12 + 70) - 12 - 60 = 138 → capped at 138; one point less gives 137
        #expect(between.coverHeight == 138)
        #expect(plan(339, covers: covers, music: nil, summary: nil).coverHeight == 137)
        #expect(plan(490).coverHeight == 0)
        #expect(plan(490).blockCount == 3)
    }

    @Test func emptySlotsLeaveNoHole() {
        #expect(WidgetLayout.coverSlots(watch: true, read: true, play: true) == [.watch, .read, .play])
        #expect(WidgetLayout.coverSlots(watch: true, read: false, play: true) == [.watch, .play])
        #expect(WidgetLayout.coverSlots(watch: false, read: true, play: false) == [.read])
        #expect(WidgetLayout.coverSlots(watch: false, read: false, play: false).isEmpty)
        let three = WidgetLayout.slotWidth(count: 3, width: 298, gap: 10)
        let two = WidgetLayout.slotWidth(count: 2, width: 298, gap: 10)
        #expect(three == 92 && two == 144)
        #expect(WidgetLayout.slotWidth(count: 1, width: 298, gap: 10) == 298)
        #expect(WidgetLayout.slotWidth(count: 0, width: 298, gap: 10) == 0)
        #expect(3 * three + 2 * 10 <= 298)
    }

    @Test func eachCoverHasOneMetaLine() {
        let ep = WidgetItem(id: "t", kind: .episode, title: "The Lord of the Rings: The Rings of Power",
                            subtitle: "S02E08 · Shadow and Flame", link: "nowfrog://open/tv/1", season: 2, episodeNumber: 8,
                            episodeName: "Shadow and Flame")
        #expect(WidgetWording.coverMeta(ep) == "S2 · E8")
        let legacy = WidgetItem(id: "t", kind: .episode, title: "Severance", subtitle: "S02E04 · Woe's Hollow",
                                link: "nowfrog://open/tv/1")
        #expect(WidgetWording.coverMeta(legacy) == "S2 · E4")
        let book = WidgetItem(id: "b", kind: .book, title: "Dune", subtitle: "Frank Herbert", progress: 0.416,
                              link: "nowfrog://open/books/b")
        #expect(WidgetWording.coverMeta(book) == "42%")
        let unread = WidgetItem(id: "b", kind: .book, title: "Dune", subtitle: "Frank Herbert", link: "nowfrog://open/books/b")
        #expect(WidgetWording.coverMeta(unread) == "Frank Herbert")
        let game = WidgetItem(id: "g", kind: .game, title: "Xenoblade Chronicles 2: Torna – The Golden Country",
                              subtitle: "Switch", link: "nowfrog://open/games/g")
        #expect(WidgetWording.coverMeta(game) == "Switch")
    }

    @Test func musicAndSummaryLines() {
        #expect(WidgetWording.musicLine(title: "Teardrop", artist: "Massive Attack") == "♪ Teardrop — Massive Attack")
        #expect(WidgetWording.musicLine(title: "Weekly Discoveries", artist: " ") == "♪ Weekly Discoveries")
        let parts = WidgetWording.summaryParts(rssUnread: 3, socialQueued: 2, renewals: 1, notes: 0, memos: 4,
                                               shopListed: 2, presence: 1)
        #expect(parts == ["3 RSS", "2 queued", "1 renewal", "4 memos", "2 in shop", "1 profile"])
        #expect(WidgetWording.summaryParts(rssUnread: 0, socialQueued: 0, renewals: 0, notes: 0, memos: 0, shopListed: 0,
                                           presence: 0).isEmpty)
        // counts only: nothing that looks like money
        for p in parts { #expect(!p.contains("€") && !p.contains("$") && !p.contains(".")) }
    }

    @Test func theSummaryComesFromTheMomentWithoutAmounts() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var s = WidgetSnapshot.empty(now)
        s.rssUnread = 12
        s.socialQueued = 3
        s.shop = WidgetShop(listed: 4, sold: 2)
        s.notes = [WidgetNote(id: UUID(), title: "Gift ideas", link: "nowfrog://open/notes")]
        let m = WidgetMoment(s, at: now, calendar: Calendar(identifier: .gregorian))
        #expect(WidgetWording.summaryParts(m) == ["12 RSS", "3 queued", "1 note", "4 in shop"])
    }

    @Test func aTallPageSpreadsItsBlocks() {
        var plan = WidgetLayout.EverythingPlan(agendaRows: 3, coverHeight: 150, showsMusic: true, showsSummary: true)
        plan.used = 430
        #expect(plan.extraGap(height: 510, maximum: 24) == 20)
        #expect(plan.extraGap(height: 700, maximum: 24) == 24)
        #expect(plan.extraGap(height: 400, maximum: 24) == 0)
    }
}
