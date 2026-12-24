import XCTest
@testable import NowfrogCore

final class WidgetWordingTests: XCTestCase {
    let rome = calendar("Europe/Rome")
    let time: (Date) -> String = { d in
        let c = calendar("Europe/Rome").dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func episode(season: Int? = 13, number: Int? = 1, name: String? = nil, subtitle: String = "",
                         airs: Date? = nil, released: Date? = nil) -> WidgetItem {
        WidgetItem(id: "s|13-1", kind: .episode, title: "Show", subtitle: subtitle, airs: airs,
                   link: ItemRoute.tvShow("s").string, season: season, episodeNumber: number, episodeName: name,
                   released: released)
    }

    func testEpisodeCodeIsShortAndUnpadded() {
        XCTAssertEqual(WidgetWording.episodeCode(season: 13, number: 1), "S13 · E1")
        XCTAssertEqual(WidgetWording.episodeCode(season: 2, number: 10), "S2 · E10")
    }

    func testNumberOnlyNamesAreNotTitles() {
        for name in ["13", "Episode 13", "episode 1", "Ep. 13", "Ep 4", "Episodio 13", "Puntata 2", "Folge 7", "#13",
                     "Chapter 3", "第13話", "TBA", "", "   "] {
            XCTAssertNil(WidgetWording.episodeTitle(name), name)
        }
        XCTAssertNil(WidgetWording.episodeTitle(nil))
        for name in ["Who Is Alive?", "The 13th Floor", "Episode Thirteen", "Woe's Hollow"] {
            XCTAssertEqual(WidgetWording.episodeTitle(name), name)
        }
    }

    func testHeadlineDropsANumberOnlyName() {
        XCTAssertEqual(WidgetWording.episodeHeadline(episode(name: "13")), "S13 · E1")
        XCTAssertEqual(WidgetWording.episodeHeadline(episode(name: "Episode 1")), "S13 · E1")
        XCTAssertEqual(WidgetWording.episodeHeadline(episode(season: 2, number: 3, name: "Who Is Alive?")),
                       "S2 · E3 · Who Is Alive?")
    }

    func testOldSnapshotsAreReadTheSameWay() {
        XCTAssertEqual(WidgetWording.episodeHeadline(episode(season: nil, number: nil, subtitle: "S13E01 · 13")), "S13 · E1")
        XCTAssertEqual(WidgetWording.episodeHeadline(episode(season: nil, number: nil, subtitle: "S02E04 · Woe's Hollow")),
                       "S2 · E4 · Woe's Hollow")
        XCTAssertEqual(WidgetWording.episodeHeadline(episode(season: nil, number: nil, subtitle: "S01E02")), "S1 · E2")
        XCTAssertEqual(WidgetWording.episodeHeadline(episode(season: nil, number: nil, subtitle: "Something else")),
                       "Something else")
        let movie = WidgetItem(id: "1", kind: .movie, title: "Heat", subtitle: "1995", link: ItemRoute.movie(1, list: nil).string)
        XCTAssertEqual(WidgetWording.episodeHeadline(movie), "1995")
    }

    func testNewOrAirTimeOnlyWhenItApplies() {
        let now = at(2026, 12, 24, 12, 0)
        // still to come today
        let later = episode(name: "13", airs: at(2026, 12, 24, 21, 0), released: at(2026, 12, 24, 21, 0))
        XCTAssertEqual(WidgetWording.episodeWhen(later, now: now, calendar: rome), .airs(at(2026, 12, 24, 21, 0)))
        XCTAssertEqual(WidgetWording.episodeLine(later, now: now, calendar: rome, time: time), "S13 · E1 · 21:00")
        // out this morning
        let out = episode(name: "Pilot", released: at(2026, 12, 24, 6, 0))
        XCTAssertEqual(WidgetWording.episodeLine(out, now: now, calendar: rome, time: time), "S13 · E1 · Pilot · New")
        // the widget clears `airs` once the time has come: still "New" that day
        XCTAssertEqual(WidgetWording.episodeWhen(episode(released: at(2026, 12, 24, 11, 0)), now: now, calendar: rome), .new)
        // not new the next day, nor for the backlog
        XCTAssertNil(WidgetWording.episodeWhen(out, now: at(2026, 12, 25, 9, 0), calendar: rome))
        XCTAssertEqual(WidgetWording.episodeLine(episode(name: "13"), now: now, calendar: rome, time: time), "S13 · E1")
    }

    func testBuilderFillsTheEpisodeFields() {
        let now = at(2026, 12, 8, 12, 0)
        let show = ShowSnapshot(id: ShowID(key: "tvmaze:1"), name: "Severance")
        let ep = Episode(season: 2, number: 3, name: "Who Is Alive?", airstamp: "2026-12-08T21:00:00+01:00")
        let tv = TodayTV.make(nextUp: [], upcoming: [TVSchedule.UpcomingItem(show: show, episode: ep,
                                                                                date: at(2026, 12, 8, 21, 0), countdown: .today)],
                              now: now, calendar: rome, limit: 3)
        let s = WidgetSnapshotBuilder.build(.init(now: now, tv: tv), calendar: rome).snapshot
        let item = try? XCTUnwrap(s.tv.first)
        XCTAssertEqual(item?.season, 2)
        XCTAssertEqual(item?.episodeNumber, 3)
        XCTAssertEqual(item?.episodeName, "Who Is Alive?")
        XCTAssertEqual(item?.released, at(2026, 12, 8, 21, 0))
        // a snapshot from before these fields still reads
        let old = #"{"id":"x","kind":"episode","title":"T","subtitle":"S01E01","link":"nowfrog://open/tvShows/x"}"#
        let decoded = try? WidgetSnapshot.decoder().decode(WidgetItem.self, from: Data(old.utf8))
        XCTAssertNotNil(decoded)
        XCTAssertNil(decoded?.season)
    }

    // MARK: Reminders

    private func reminder(_ due: Date?, hasTime: Bool = false, flagged: Bool = false) -> WidgetReminder {
        let id = UUID()
        return WidgetReminder(id: id, title: "R", due: due, hasTime: hasTime, flagged: flagged,
                              link: ItemRoute.reminder(id).string)
    }

    private func due(_ r: WidgetReminder, _ now: Date) -> String? {
        WidgetWording.reminderDue(r, now: now, calendar: rome, time: time, weekday: { _ in "Wkd" }, date: { _ in "Date" })
    }

    func testNoDateShowsNothing() {
        let now = at(2026, 12, 24, 12, 0)
        XCTAssertNil(due(reminder(nil), now))
        XCTAssertNil(due(reminder(nil, flagged: true), now), "the flag icon already says it")
    }

    func testDueTimeOrDay() {
        let now = at(2026, 12, 24, 12, 0)
        XCTAssertEqual(due(reminder(at(2026, 12, 24, 18, 30), hasTime: true), now), "18:30")
        XCTAssertEqual(due(reminder(at(2026, 12, 24, 9, 0), hasTime: true), now), "09:00", "overdue today: its time, in colour")
        XCTAssertEqual(due(reminder(at(2026, 12, 24, 0, 0)), now), "Today")
        XCTAssertEqual(due(reminder(at(2026, 12, 25, 0, 0)), now), "Tomorrow")
        XCTAssertEqual(due(reminder(at(2026, 12, 25, 8, 0), hasTime: true), now), "Tomorrow 08:00")
        XCTAssertEqual(due(reminder(at(2026, 12, 23, 0, 0)), now), "Yesterday")
        XCTAssertEqual(due(reminder(at(2026, 12, 20, 0, 0)), now), "Wkd")
        XCTAssertEqual(due(reminder(at(2026, 12, 1, 0, 0)), now), "Date")
    }
}

final class WidgetLayoutTests: XCTestCase {
    private func agenda(_ items: Int, cap: Int = 10) -> WidgetLayout.Agenda {
        WidgetLayout.Agenda(items: items, cap: cap, rowHeight: 19, rowGap: 5)
    }

    private let hero = (compact: 90.0, full: 150.0, minimum: 64.0)

    func testMagazineFitsAndGivesTheAgendaRoom() {
        // An iPhone 4×6 page: about 338×550, 16 pt padding.
        let p = WidgetLayout.magazine(height: 518, header: 48, gap: 10, agenda: agenda(12), hero: hero,
                                      shelfRows: [88, 88], footer: 14)
        XCTAssertLessThanOrEqual(p.used, 518)
        XCTAssertTrue((90...100).contains(p.heroHeight), "a compact banner while the list is long: \(p.heroHeight)")
        XCTAssertEqual(p.shelfRows, 2)
        XCTAssertTrue(p.showsFooter)
        XCTAssertGreaterThanOrEqual(p.agendaRows, 5)
    }

    func testAnEmptyAgendaLetsTheHeroGrowBack() {
        let p = WidgetLayout.magazine(height: 518, header: 48, gap: 10, agenda: agenda(0), hero: hero,
                                      shelfRows: [88, 88], footer: 14)
        XCTAssertEqual(p.agendaRows, 1)
        XCTAssertEqual(p.heroHeight, 150)
        XCTAssertLessThanOrEqual(p.used, 518)
    }

    func testShortOfSpaceTheFooterThenShelvesThenHeroGive() {
        let tight = WidgetLayout.magazine(height: 330, header: 48, gap: 10, agenda: agenda(8), hero: hero,
                                          shelfRows: [88, 88], footer: 14)
        XCTAssertLessThanOrEqual(tight.used, 330)
        XCTAssertGreaterThanOrEqual(tight.agendaRows, 3)
        XCTAssertFalse(tight.showsFooter)
        XCTAssertEqual(tight.shelfRows, 1)

        let tiny = WidgetLayout.magazine(height: 160, header: 48, gap: 10, agenda: agenda(8), hero: hero,
                                         shelfRows: [88, 88], footer: 14)
        XCTAssertEqual(tiny.shelfRows, 0)
        XCTAssertEqual(tiny.heroHeight, 0)
        XCTAssertGreaterThanOrEqual(tiny.agendaRows, 1)
    }

    func testEveryHeightFitsWithAtLeastThreeRows() {
        var last = 0
        for h in stride(from: 160.0, through: 900, by: 10) {
            let p = WidgetLayout.magazine(height: h, header: 48, gap: 10, agenda: agenda(20, cap: 12), hero: hero,
                                          shelfRows: [88, 88], footer: 14)
            XCTAssertGreaterThanOrEqual(p.agendaRows, 3, "\(h)")
            XCTAssertLessThanOrEqual(p.used, h + 0.001, "\(h)")
            XCTAssertTrue(p.heroHeight == 0 || p.heroHeight >= 64, "\(h)")
            last = p.agendaRows
        }
        XCTAssertEqual(last, 12)
    }

    func testLargePutsTheAgendaFirstThenShrinksTheCovers() {
        // 338×354 minus 14 pt padding
        let busy = WidgetLayout.large(height: 326, header: 42, gap: 10, agenda: agenda(9, cap: 6),
                                      cover: (full: 125, minimum: 60), bottom: 36)
        XCTAssertEqual(busy.agendaRows, 6)
        XCTAssertLessThanOrEqual(busy.used, 326)
        XCTAssertTrue(busy.coverHeight == 0 || busy.coverHeight >= 60)

        let quiet = WidgetLayout.large(height: 326, header: 42, gap: 10, agenda: agenda(2, cap: 6),
                                       cover: (full: 125, minimum: 60), bottom: 36)
        XCTAssertEqual(quiet.agendaRows, 2)
        XCTAssertEqual(quiet.coverHeight, 125)
        XCTAssertTrue(quiet.showsFooter)
        XCTAssertLessThanOrEqual(quiet.used, 326)
    }
}
