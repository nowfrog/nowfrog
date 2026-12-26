import XCTest
@testable import NowfrogCore

/// The week of data in the snapshot, the per-day selection, the timeline plan and old files.
final class WidgetWeekTests: XCTestCase {
    let rome = calendar("Europe/Rome")
    let home = EventCalendar(id: testCalendarID, name: "Home")
    let list = UUID()

    private func occurrences(_ events: [CalendarEvent], now: Date) -> [EventOccurrence] {
        let range = TodayAgenda.range(now: now, calendar: rome)
        return CalendarQueries.visibleOccurrences(events, calendars: [home], from: range.from, to: range.to, calendar: rome)
    }

    private func upcoming(_ name: String, _ date: Date, timed: Bool = true) -> TVSchedule.UpcomingItem {
        let show = ShowSnapshot(id: ShowID(key: "tvmaze:\(name)"), name: name)
        let ep = Episode(season: 1, number: 2, name: "Ep", airstamp: timed ? ISO8601DateFormatter().string(from: date) : nil)
        return TVSchedule.UpcomingItem(show: show, episode: ep, date: date, countdown: .today)
    }

    private func build(now: Date) -> WidgetSnapshot {
        let events = [
            timedEvent(at(2026, 12, 8, 18, 0), 60, title: "Dinner"),
            timedEvent(at(2026, 12, 12, 9, 0), 30, title: "Trip"),
            timedEvent(at(2026, 12, 14, 23, 0), 30, title: "Late"),
            timedEvent(at(2026, 12, 16, 9, 0), 30, title: "Far"),
        ]
        let reminders = [
            Reminder(listId: list, title: "Sunday", due: DueDate(date: at(2026, 12, 13, 0, 0), hasTime: false)),
            Reminder(listId: list, title: "Next Tuesday", due: DueDate(date: at(2026, 12, 15, 10, 0), hasTime: true)),
            Reminder(listId: list, title: "Someday"),
        ]
        let input = WidgetSnapshotBuilder.Input(
            now: now, occurrences: occurrences(events, now: now), reminders: reminders,
            upcoming: [upcoming("Today", at(2026, 12, 8, 21, 0)), upcoming("Thursday", at(2026, 12, 10, 21, 0)),
                       upcoming("Sunday", at(2026, 12, 13, 0, 0), timed: false), upcoming("Far", at(2026, 12, 20, 21, 0))],
            counters: [TodayCounterRow(id: UUID(), name: "Water", symbol: "drop", colorHex: "#3D7BFF", today: 5, goal: 8)],
            activity: TodayActivitySummary(rows: [TodayActivityRow(section: .books, today: 4, yesterday: 2)], today: 4,
                                           yesterday: 2))
        return WidgetSnapshotBuilder.build(input, calendar: rome).snapshot
    }

    // MARK: Builder

    func testTheSnapshotCarriesTheWeek() {
        let now = at(2026, 12, 8, 12, 0)
        let s = build(now: now)
        XCTAssertEqual(s.version, 2)
        XCTAssertEqual(s.coversUntil, at(2026, 12, 15, 0, 0), "today and the next six days")
        XCTAssertEqual(s.events.map(\.title), ["Dinner", "Trip", "Late"])
        XCTAssertEqual(s.later?.title, "Far")
        XCTAssertEqual(s.reminders.map(\.title), ["Sunday", "Someday"])
        XCTAssertEqual(s.upcomingTV.map(\.title), ["Thursday", "Sunday"], "today's are in `tv`, the far one is out")
        XCTAssertEqual(s.upcomingTV.first?.airs, at(2026, 12, 10, 21, 0))
        XCTAssertNil(s.upcomingTV.last?.airs, "a day-only episode has no time")
        XCTAssertTrue(s.hasContent)
    }

    func testUndatedRemindersAreNotCrowdedOutByTheWeek() {
        let now = at(2026, 12, 8, 12, 0)
        var rs = (0..<50).map { i in
            Reminder(listId: list, title: "D\(i)", due: DueDate(date: at(2026, 12, 9, 8, 0).addingTimeInterval(Double(i) * 60), hasTime: true))
        }
        rs.append(Reminder(listId: list, title: "Someday"))
        let s = WidgetSnapshotBuilder.build(.init(now: now, reminders: rs), calendar: rome).snapshot
        XCTAssertEqual(s.reminders.count, WidgetSnapshotBuilder.maxDatedReminders + 1)
        XCTAssertEqual(s.reminders.last?.title, "Someday")
    }

    // MARK: Per-day selection

    func testEachEntryShowsItsOwnDay() {
        let now = at(2026, 12, 8, 12, 0)
        let s = build(now: now)

        let today = WidgetMoment(s, at: now, calendar: rome)
        XCTAssertEqual(today.agenda.map(\.title), ["Dinner"])
        XCTAssertEqual(today.counters.first?.today, 5)
        XCTAssertEqual(today.activity?.today, 4)

        let thursday = WidgetMoment(s, at: at(2026, 12, 10, 8, 0), calendar: rome)
        XCTAssertTrue(thursday.agenda.isEmpty)
        XCTAssertEqual(thursday.tv.first?.title, "Thursday", "the day's episode comes first")
        XCTAssertNotNil(thursday.tv.first?.airs)
        XCTAssertEqual(thursday.counters.first?.today, 0, "counters start again at midnight")
        XCTAssertNil(thursday.activity)
        XCTAssertEqual(thursday.nextEvent?.title, "Trip")

        let thursdayNight = WidgetMoment(s, at: at(2026, 12, 10, 21, 30), calendar: rome)
        XCTAssertEqual(thursdayNight.tv.first?.title, "Thursday")
        XCTAssertNil(thursdayNight.tv.first?.airs, "out now")

        let wednesday = WidgetMoment(s, at: at(2026, 12, 9, 9, 0), calendar: rome)
        XCTAssertEqual(wednesday.activity?.today, 0)
        XCTAssertEqual(wednesday.activity?.yesterday, 4, "today's count is yesterday's the next day")

        let saturday = WidgetMoment(s, at: at(2026, 12, 12, 8, 0), calendar: rome)
        XCTAssertEqual(saturday.agenda.map(\.title), ["Trip"])
        XCTAssertEqual(saturday.tomorrowReminders.map(\.title), ["Sunday"])
        XCTAssertTrue(saturday.dueReminders.isEmpty)
        XCTAssertFalse(saturday.isStale)

        let sunday = WidgetMoment(s, at: at(2026, 12, 13, 8, 0), calendar: rome)
        XCTAssertEqual(sunday.dueReminders.map(\.title), ["Sunday"])
        XCTAssertEqual(sunday.tv.first?.title, "Sunday")

        let monday = WidgetMoment(s, at: at(2026, 12, 14, 8, 0), calendar: rome)
        XCTAssertEqual(monday.agenda.map(\.title), ["Late"])
        XCTAssertEqual(monday.overdueCount, 1)

        let afterTheWeek = WidgetMoment(s, at: at(2026, 12, 15, 8, 0), calendar: rome)
        XCTAssertTrue(afterTheWeek.isStale)
        XCTAssertEqual(afterTheWeek.nextEvent?.title, "Far", "the first one after the week is still known")
    }

    // MARK: Timeline plan

    func testThePlanHasEveryMidnightOfTheWeek() {
        let now = at(2026, 12, 8, 12, 0)
        let plan = WidgetTimeline.plan(build(now: now), now: now, calendar: rome)
        let midnights = (9...15).map { at(2026, 12, $0, 0, 0) }
        for m in midnights { XCTAssertTrue(plan.dates.contains(m), "\(m)") }
        XCTAssertEqual(plan.dates.first, now)
        XCTAssertTrue(plan.dates.contains(at(2026, 12, 12, 9, 0)), "an event starting")
        XCTAssertTrue(plan.dates.contains(at(2026, 12, 10, 21, 0)), "an episode coming out")
        XCTAssertEqual(plan.dates, plan.dates.sorted())
        XCTAssertEqual(Set(plan.dates).count, plan.dates.count)
        XCTAssertNil(plan.reloadAt)
        XCTAssertFalse(plan.beyondCoverage)
        XCTAssertLessThanOrEqual(plan.dates.last!, at(2026, 12, 15, 0, 0))
    }

    func testALimitKeepsTheMidnightsAndReloadsAtTheFirstChangeLeftOut() {
        let now = at(2026, 12, 8, 12, 0)
        let plan = WidgetTimeline.plan(build(now: now), now: now, calendar: rome, limit: 9)
        XCTAssertEqual(plan.dates.count, 9)
        XCTAssertEqual(plan.dates.filter { rome.startOfDay(for: $0) == $0 }.count, 7, "all seven midnights")
        XCTAssertEqual(plan.dates.dropFirst().first, at(2026, 12, 8, 18, 0), "the earliest change fits")
        XCTAssertEqual(plan.reloadAt, at(2026, 12, 8, 19, 0), "the dinner's end was left out")
    }

    func testPastTheWeekThereIsOnlyNow() {
        let s = build(now: at(2026, 12, 8, 12, 0))
        let late = at(2026, 12, 16, 10, 0)
        let plan = WidgetTimeline.plan(s, now: late, calendar: rome)
        XCTAssertEqual(plan.dates, [late])
        XCTAssertTrue(plan.beyondCoverage)
    }

    func testAVersionOneFileCoversTwoDays() throws {
        let now = at(2026, 12, 8, 12, 0)
        let old = try versionOne(build(now: now))
        XCTAssertNil(old.coversUntil)
        XCTAssertEqual(old.coverageEnd(calendar: rome), at(2026, 12, 10, 0, 0))
        let plan = WidgetTimeline.plan(old, now: now, calendar: rome)
        XCTAssertEqual(plan.dates.filter { rome.startOfDay(for: $0) == $0 }, [at(2026, 12, 9, 0, 0), at(2026, 12, 10, 0, 0)])
    }

    // MARK: Decoding old versions

    /// The snapshot as a version 1 app wrote it: no version 2 keys, `version: 1`.
    private func versionOne(_ s: WidgetSnapshot) throws -> WidgetSnapshot {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: s.encoded()) as? [String: Any])
        json["version"] = 1
        json.removeValue(forKey: "coversUntil")
        json.removeValue(forKey: "upcomingTV")
        let data = try JSONSerialization.data(withJSONObject: json)
        return try XCTUnwrap(WidgetSnapshot.decode(data))
    }

    func testVersionOneFilesStillRead() throws {
        let now = at(2026, 12, 8, 12, 0)
        let s = build(now: now)
        let old = try versionOne(s)
        XCTAssertEqual(old.version, 1)
        XCTAssertEqual(old.events, s.events)
        XCTAssertEqual(old.reminders, s.reminders)
        XCTAssertTrue(old.upcomingTV.isEmpty)
        // the oldest files: only the first fields
        let minimal = Data(#"{"version":1,"generatedAt":1796734800}"#.utf8)
        let m = try XCTUnwrap(WidgetSnapshot.decode(minimal))
        XCTAssertFalse(m.hasContent)
        XCTAssertTrue(m.events.isEmpty)
    }

    func testVersionTwoRoundTripsAndANewerOneDoesNot() throws {
        let s = build(now: at(2026, 12, 8, 12, 0))
        XCTAssertEqual(WidgetSnapshot.decode(try s.encoded()), s)
        var newer = s
        newer.version = WidgetSnapshot.currentVersion + 1
        XCTAssertNil(WidgetSnapshot.decode(try newer.encoded()))
    }

    func testPrivacyStillAppliesToTheWeek() {
        var s = build(now: at(2026, 12, 8, 12, 0))
        s.upcomingTV.append(WidgetItem(id: "x", kind: .episode, title: "Leak", link: ItemRoute(section: .journal, id: "1").string))
        s.upcomingTV.append(WidgetItem(id: "y", kind: .book, title: "Wrong kind", link: ItemRoute.tvShow("s").string))
        let clean = WidgetPrivacy.sanitized(s)
        XCTAssertFalse(clean.upcomingTV.contains { $0.title == "Leak" || $0.title == "Wrong kind" })
        XCTAssertEqual(clean.upcomingTV.count, 2)
    }

    func testOldSidecarsStillRead() throws {
        let side = WidgetSidecar(generatedAt: at(2026, 12, 8, 12, 0), remindersDone: 2)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: side.encoded()) as? [String: Any])
        json.removeValue(forKey: "lastPlayed")
        let read = try XCTUnwrap(WidgetSidecar.decode(JSONSerialization.data(withJSONObject: json)))
        XCTAssertNil(read.lastPlayed)
        XCTAssertEqual(read.remindersDone, 2)
    }
}

/// What a widget falls back to when the app's file can't be used.
final class WidgetFallbackTests: XCTestCase {
    private func snapshot(_ t: TimeInterval, content: Bool = true) throws -> Data {
        var s = WidgetSnapshot.empty(Date(timeIntervalSince1970: t))
        if content { s.rssUnread = 3 }
        return try s.encoded()
    }

    private func resolve(_ live: WidgetFileRead, _ cache: WidgetFileRead) -> WidgetResolved<WidgetSnapshot> {
        WidgetFallback.resolve(live: live, cache: cache, codec: WidgetFallback.snapshot)
    }

    func testAGoodLiveFileWinsAndIsKept() throws {
        let live = try snapshot(2000)
        let r = resolve(.data(live), .data(try snapshot(1000)))
        XCTAssertEqual(r.origin, .live)
        XCTAssertEqual(r.value?.generatedAt, Date(timeIntervalSince1970: 2000))
        XCTAssertEqual(r.cacheUpdate, live)
        XCTAssertNil(r.problem)
        XCTAssertNil(resolve(.data(live), .data(live)).cacheUpdate, "the copy is already that file")
    }

    func testLockedOrMissingFallsBackToTheCopy() throws {
        for live in [WidgetFileRead.unreadable("locked"), .missing, .data(Data("{".utf8))] {
            let r = resolve(live, .data(try snapshot(1000)))
            XCTAssertEqual(r.origin, .cache, "\(live)")
            XCTAssertEqual(r.value?.rssUnread, 3)
            XCTAssertNil(r.cacheUpdate, "nothing bad is ever cached")
            XCTAssertNotNil(r.problem)
        }
    }

    func testAnEmptyLiveFileNeverReplacesGoodData() throws {
        let r = resolve(.data(try snapshot(2000, content: false)), .data(try snapshot(1000)))
        XCTAssertEqual(r.origin, .cache)
        XCTAssertEqual(r.value?.rssUnread, 3)
        XCTAssertNil(r.cacheUpdate)
    }

    func testAnEmptyLiveFileIsShownWhenThereIsNothingBetter() throws {
        let r = resolve(.data(try snapshot(2000, content: false)), .missing)
        XCTAssertEqual(r.origin, .live)
        XCTAssertNotNil(r.value)
        XCTAssertNil(r.cacheUpdate, "an empty file is not worth keeping")
    }

    func testAnOlderLiveFileDoesNotWinOverANewerCopy() throws {
        let r = resolve(.data(try snapshot(1000)), .data(try snapshot(2000)))
        XCTAssertEqual(r.origin, .cache)
        XCTAssertEqual(r.value?.generatedAt, Date(timeIntervalSince1970: 2000))
    }

    func testNothingReadableMeansTheNeutralState() {
        let r = resolve(.unreadable("locked"), .data(Data("garbage".utf8)))
        XCTAssertEqual(r.origin, .none)
        XCTAssertNil(r.value)
        XCTAssertEqual(resolve(.missing, .missing).origin, .none)
    }

    func testAnEmptyCopyIsStillBetterThanNothing() throws {
        let r = resolve(.unreadable("locked"), .data(try snapshot(1000, content: false)))
        XCTAssertEqual(r.origin, .cache)
    }

    func testTheSidecarFollowsTheSameOrder() throws {
        let good = try WidgetSidecar(generatedAt: Date(timeIntervalSince1970: 1000), remindersDone: 1).encoded()
        let empty = try WidgetSidecar(generatedAt: Date(timeIntervalSince1970: 2000)).encoded()
        let r = WidgetFallback.resolve(live: .data(empty), cache: .data(good), codec: WidgetFallback.sidecar)
        XCTAssertEqual(r.origin, .cache)
        XCTAssertEqual(r.value?.remindersDone, 1)
    }
}

final class WidgetDiagnosticsAndSizingTests: XCTestCase {
    func testTheLogKeepsTheNewestLines() {
        var log = ""
        for i in 0..<10 { log = WidgetDiagnostics.appending("line \(i)", to: log, maxLines: 3) }
        XCTAssertEqual(WidgetDiagnostics.lines(log), ["line 9", "line 8", "line 7"])
        let line = WidgetDiagnostics.line("bad\nfile", source: "today", at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(line, "1970-01-01T00:00:00Z [today] bad file")
    }

    func testTheLogFileIsAppended() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("widget-log-\(UUID().uuidString)/diagnostics.log")
        WidgetDiagnostics.append("one", source: "a", to: url)
        WidgetDiagnostics.append("two", source: "b", to: url)
        let lines = WidgetDiagnostics.lines(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasSuffix("[b] two"))
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func testPicturesDecodeAtTheirDrawnSize() {
        // a 240×360 poster filling a 100 pt square at 3×: the short side must reach 300 px, the file has 360 at most
        XCTAssertEqual(WidgetImageSizing.fillMaxPixel(image: 240, 360, frame: 100, 100, scale: 3), 360)
        // a 900×506 backdrop in a 60 pt square at 2×: 120 px on the short side, about 214 on the long one
        XCTAssertEqual(WidgetImageSizing.fillMaxPixel(image: 900, 506, frame: 60, 60, scale: 2), 224)
        // never more than the file, never more than the cap
        XCTAssertEqual(WidgetImageSizing.fillMaxPixel(image: 4000, 3000, frame: 400, 400, scale: 3), WidgetImageSizing.maxPixels)
        XCTAssertEqual(WidgetImageSizing.fillMaxPixel(image: 300, 300, frame: 0, 0, scale: 3), 300)
        XCTAssertEqual(WidgetImageSizing.cost(maxPixel: 100), 40_000)
    }
}

final class WidgetReloadPlanTests: XCTestCase {
    let installed: Set<String> = ["com.nowfrog.widgets.today", "com.nowfrog.widgets.agenda", "com.nowfrog.widgets.frog",
                                  "com.nowfrog.widgets.nowPlaying", "com.nowfrog.widgets.music.playlists",
                                  "com.nowfrog.widgets.music.lock"]

    func testOnlyTheKindsReadingAChangedFileReload() {
        XCTAssertEqual(WidgetReloadPlan.kinds(installed: installed, changed: [.snapshot]),
                       ["com.nowfrog.widgets.today", "com.nowfrog.widgets.agenda", "com.nowfrog.widgets.frog",
                        "com.nowfrog.widgets.nowPlaying"])
        XCTAssertEqual(WidgetReloadPlan.kinds(installed: installed, changed: [.sidecar]),
                       ["com.nowfrog.widgets.frog", "com.nowfrog.widgets.nowPlaying", "com.nowfrog.widgets.music.playlists",
                        "com.nowfrog.widgets.music.lock"])
        XCTAssertEqual(WidgetReloadPlan.kinds(installed: installed, changed: [.sidecar], musicStateOnly: true),
                       ["com.nowfrog.widgets.nowPlaying", "com.nowfrog.widgets.music.lock"])
        XCTAssertEqual(WidgetReloadPlan.kinds(installed: installed, changed: [.snapshot, .sidecar]), installed)
        XCTAssertTrue(WidgetReloadPlan.kinds(installed: installed, changed: []).isEmpty)
    }
}

final class WidgetLastPlayedTests: XCTestCase {
    private let track = Track(id: "t1", title: "Teardrop", artists: ["Massive Attack"], durationSec: 330,
                              artworkUrl: "https://img/t1.jpg")

    func testTheLastTrackGoesIntoTheSidecarWithItsPicture() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let input = WidgetSidecarBuilder.Input(
            now: now, lastPlayed: .init(track: track, source: "liked", position: 42, at: now))
        let (side, jobs) = WidgetSidecarBuilder.build(input, calendar: calendar())
        let lp = try? XCTUnwrap(side.lastPlayed)
        XCTAssertEqual(lp?.trackId, "t1")
        XCTAssertEqual(lp?.artist, "Massive Attack")
        XCTAssertEqual(lp?.position, 42)
        XCTAssertEqual(lp?.source, "liked")
        XCTAssertEqual(lp?.duration, 330)
        XCTAssertNotNil(lp?.image)
        XCTAssertTrue(jobs.contains { $0.name == lp?.image })
        XCTAssertTrue(side.hasContent)
    }

    func testOnlyAllowedSourcesSurvive() {
        let shelf = WidgetMusicShelf(liked: nil, playlists: [WidgetMusicCollection(id: "playlist:7", kind: .playlist, title: "P",
                                                                                      subtitle: "", link: WidgetMusicSource.playlist(7).link)],
                                     recents: [], mixes: [], stats: nil)
        XCTAssertEqual(WidgetLastPlayed.playableSource("playlist:7", shelf: shelf), .playlist(7))
        XCTAssertNil(WidgetLastPlayed.playableSource("playlist:8", shelf: shelf), "not in the library")
        XCTAssertNil(WidgetLastPlayed.playableSource("album:abc", shelf: shelf), "an album needs the app open")
        XCTAssertNil(WidgetLastPlayed.playableSource("last-playlist", shelf: shelf))
        XCTAssertNil(WidgetLastPlayed.playableSource("javascript:x", shelf: shelf))
        XCTAssertEqual(WidgetLastPlayed.playableSource("liked", shelf: nil), .liked)
        XCTAssertNil(WidgetLastPlayed.playableSource("playlist:7", shelf: nil))
        XCTAssertEqual(WidgetSidecarBuilder.Input.LastPlayed.source(type: "playlist", id: "7"), "playlist:7")
        XCTAssertNil(WidgetSidecarBuilder.Input.LastPlayed.source(type: "search", id: nil))

        var side = WidgetSidecar(generatedAt: Date(), musicShelf: shelf,
                                 lastPlayed: WidgetLastPlayed(trackId: "t", title: "T", artist: "A", source: "album:abc",
                                                              position: -3, playedAt: Date()))
        side = WidgetSidecarPrivacy.sanitized(side)
        XCTAssertNil(side.lastPlayed?.source)
        XCTAssertEqual(side.lastPlayed?.position, 0)
        side.lastPlayed?.link = ItemRoute(section: .journal, id: "1").string
        XCTAssertNil(WidgetSidecarPrivacy.sanitized(side).lastPlayed, "a private link never reaches a widget")
    }
}
