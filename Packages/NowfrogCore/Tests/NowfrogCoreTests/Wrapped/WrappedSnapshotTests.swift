import Foundation
import Testing
@testable import NowfrogCore

/// Every Wrapped is saved (Documents/Wrapped/<year>.json) and re-watched exactly as it was: re-saved on each view
/// until December 31, then frozen; a past year never comes from today's data.
@Suite struct WrappedSnapshotTests {
    let rome = RomeTime()

    func year(_ y: Int, books: Int) -> WrappedYear {
        var w = WrappedYear(year: y)
        w.books = .init(finished: books, pages: books * 100, longest: WrappedRanked(name: "B", count: 100), topAuthor: nil)
        w.music = .init(minutes: 600, plays: 10, tracks: 2, artists: 1,
                        topTrack: WrappedRanked(name: "Song", detail: "Artist", count: 8, minutes: 30),
                        topArtist: WrappedRanked(name: "Artist", count: 10, minutes: 40),
                        soundtrack: [WrappedTrack(id: "t1", title: "Song", artists: ["Artist"], album: "LP", durationSec: 210,
                                                  artworkUrl: "https://example.com/a.jpg")])
        w.months = [0, 0, 0, 0, 0, 300, 0, 0, 0, 0, 0, 300]
        return w
    }

    @Test func aSnapshotEncodesAndDecodesWithItsNumbersLinesAndTheme() throws {
        let theme = WrappedThemes.theme(forYear: 2026)
        let s = WrappedSnapshot.make(year(2026, books: 3), theme: theme, now: rome.date(2026, 12, 5, 10))
        #expect(s.themeId == "2026-impressionism")
        #expect(s.pages == [.opening, .music, .books, .busiestMonth, .closing])
        #expect(s.lines["books"]?.headline == "3 books")
        let data = try WrappedSnapshotStore.encode(s)
        let back = try WrappedSnapshotStore.decode(data)
        #expect(back == s)
        // readable JSON in Files
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"themeId\" : \"2026-impressionism\""))
        #expect(text.contains("\"version\" : 1"))
    }

    @Test func aSnapshotFromALaterVersionStillReadsWhatItKnows() throws {
        let json = """
        {"version": 9, "year": 2026, "themeId": "2026-impressionism", "firstSavedAt": "2026-12-05T10:00:00Z",
         "savedAt": "2026-12-06T10:00:00Z", "pages": ["opening", "somethingNew", "books", "closing"],
         "lines": {"books": {"eyebrow": "Books", "headline": "3 books", "detail": "d"}},
         "data": {"year": 2026, "months": [0,0,0,0,0,0,0,0,0,0,0,0],
                  "books": {"finished": 3, "pages": 300}, "newThing": {"x": 1}}}
        """
        let s = try WrappedSnapshotStore.decode(Data(json.utf8))
        #expect(s.pages == [.opening, .books, .closing])
        #expect(s.data.books?.finished == 3)
        #expect(s.data.books?.longest == nil)
    }

    @Test func theYearStaysOpenUntilDecember31AndIsFrozenFromJanuary1() {
        let cal = rome.calendar
        #expect(WrappedSnapshotPolicy.isOpen(year: 2026, now: rome.date(2026, 12, 1), calendar: cal))
        #expect(WrappedSnapshotPolicy.isOpen(year: 2026, now: rome.date(2026, 12, 31, 23, 59, 59), calendar: cal))
        #expect(!WrappedSnapshotPolicy.isOpen(year: 2026, now: rome.date(2027, 1, 1), calendar: cal))
        #expect(!WrappedSnapshotPolicy.isOpen(year: 2025, now: rome.date(2026, 12, 1), calendar: cal))
    }

    @Test func viewsInDecemberSaveAgainKeepingTheFirstDateAndTheme() throws {
        let dir = try WrappedTempDir()
        let store = WrappedSnapshotStore(directory: dir.url)
        var computed = 0
        let first = try store.open(year: 2026, now: rome.date(2026, 12, 2, 9), calendar: rome.calendar) {
            computed += 1
            return year(2026, books: 2)
        }
        #expect(first.data.books?.finished == 2)
        let second = try store.open(year: 2026, now: rome.date(2026, 12, 20, 9), calendar: rome.calendar) {
            computed += 1
            return year(2026, books: 5)
        }
        #expect(computed == 2)
        #expect(second.data.books?.finished == 5)
        #expect(second.firstSavedAt == rome.date(2026, 12, 2, 9))
        #expect(second.savedAt == rome.date(2026, 12, 20, 9))
        #expect(second.themeId == first.themeId)
        #expect(try store.load(2026) == second)
        #expect(FileManager.default.fileExists(atPath: dir.url.appendingPathComponent("2026.json").path))
    }

    @Test func aPastYearIsReadFromItsSnapshotNeverRecomputed() throws {
        let dir = try WrappedTempDir()
        let store = WrappedSnapshotStore(directory: dir.url)
        let saved = try store.open(year: 2026, now: rome.date(2026, 12, 30, 9), calendar: rome.calendar) { year(2026, books: 7) }
        var computed = false
        let later = try store.open(year: 2026, now: rome.date(2027, 3, 1, 9), calendar: rome.calendar) {
            computed = true
            return year(2026, books: 99)
        }
        #expect(!computed)
        #expect(later == saved)
        #expect(later.data.books?.finished == 7)
    }

    @Test func aPastYearWithoutSnapshotIsComputedOnceThenFrozen() throws {
        let dir = try WrappedTempDir()
        let store = WrappedSnapshotStore(directory: dir.url)
        let first = try store.open(year: 2026, now: rome.date(2027, 12, 10), calendar: rome.calendar) { year(2026, books: 4) }
        #expect(first.data.books?.finished == 4)
        let again = try store.open(year: 2026, now: rome.date(2027, 12, 11), calendar: rome.calendar) { year(2026, books: 40) }
        #expect(again.data.books?.finished == 4)
    }

    @Test func aYearWithNothingToShowIsNotSavedSoItCanStillBeMadeLater() throws {
        let dir = try WrappedTempDir()
        let store = WrappedSnapshotStore(directory: dir.url)
        let empty = try store.open(year: 2026, now: rome.date(2027, 12, 10), calendar: rome.calendar) { WrappedYear(year: 2026) }
        #expect(!empty.hasStory)
        #expect(try store.load(2026) == nil)
        let later = try store.open(year: 2026, now: rome.date(2027, 12, 11), calendar: rome.calendar) { year(2026, books: 2) }
        #expect(later.data.books?.finished == 2)
        #expect(try store.load(2026) == later)
    }

    @Test func theSnapshotKeepsItsThemeEvenWhenANewerThemeExists() throws {
        let dir = try WrappedTempDir()
        let store = WrappedSnapshotStore(directory: dir.url)
        var s = WrappedSnapshot.make(year(2026, books: 1), theme: WrappedThemes.theme(forYear: 2026), now: rome.date(2026, 12, 3))
        s.themeId = "2026-impressionism"
        try store.save(s)
        let back = try #require(try store.load(2026))
        #expect(WrappedThemes.theme(for: back).id == "2026-impressionism")
        // an id this version does not know falls back to the year's theme
        s.themeId = "2040-unknown"
        #expect(WrappedThemes.theme(for: s).id == WrappedThemes.theme(forYear: 2026).id)
    }

    @Test func theArchiveListsSavedYearsNewestFirst() throws {
        let dir = try WrappedTempDir()
        let store = WrappedSnapshotStore(directory: dir.url)
        try store.save(WrappedSnapshot.make(year(2026, books: 1), theme: WrappedThemes.theme(forYear: 2026), now: rome.date(2027, 1, 2)))
        try store.save(WrappedSnapshot.make(year(2028, books: 1), theme: WrappedThemes.theme(forYear: 2028), now: rome.date(2028, 12, 2)))
        try Data("not json".utf8).write(to: dir.url.appendingPathComponent("2027.json"))
        try Data("{}".utf8).write(to: dir.url.appendingPathComponent("notes.txt"))
        #expect(store.savedYears() == [2028, 2026])
    }
}

/// When a Wrapped is out and which years the archive offers.
@Suite struct WrappedAvailabilityTests {
    let rome = RomeTime()

    @Test func theYearsWrappedIsOutFromDecember1() {
        let cal = rome.calendar
        #expect(WrappedAvailability.currentYear(now: rome.date(2026, 11, 30, 23, 59), calendar: cal) == nil)
        #expect(WrappedAvailability.currentYear(now: rome.date(2026, 12, 1), calendar: cal) == 2026)
        #expect(WrappedAvailability.currentYear(now: rome.date(2026, 12, 31, 23), calendar: cal) == 2026)
        #expect(WrappedAvailability.currentYear(now: rome.date(2027, 1, 1), calendar: cal) == nil)
        #expect(WrappedAvailability.isTodaySeason(now: rome.date(2026, 12, 24), calendar: cal))
        #expect(!WrappedAvailability.isTodaySeason(now: rome.date(2027, 1, 2), calendar: cal))
    }

    @Test func theArchiveHasSavedYearsPastYearsWithDataAndTheCurrentOneOnceOut() {
        let cal = rome.calendar
        let july = WrappedAvailability.archiveYears(saved: [2027], withData: [2026, 2028, 2029], now: rome.date(2029, 7, 1), calendar: cal)
        #expect(july == [2028, 2027, 2026])
        let december = WrappedAvailability.archiveYears(saved: [2027], withData: [2026, 2028, 2029], now: rome.date(2029, 12, 3), calendar: cal)
        #expect(december == [2029, 2028, 2027, 2026])
        // a saved snapshot of the current year (made in December) stays listed
        #expect(WrappedAvailability.archiveYears(saved: [2026], withData: [], now: rome.date(2027, 2, 1), calendar: cal) == [2026])
    }
}

/// The plays of a year as the Wrapped reads them from the Spotifrog library.
@Suite struct WrappedMusicPlaysTests {
    @Test func readsTheYearsFinishedPlaysWithTheirTracks() async throws {
        let lib = try await MusicLibrary.open(path: ":memory:")
        try await lib.saveTrack(Track(id: "a", title: "Song", artists: ["Artist", "Guest"], album: "LP", durationSec: 200))
        try await lib.db.transaction { db in
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES ('a', 1000, 30, 1, 0)")
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES ('a', 2000, 5, 0, 1)")
            // provisional (not finished) and outside the range
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES ('a', 3000, 0, 0, 0)")
            try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES ('a', 9000, 30, 1, 0)")
        }
        let plays = try await lib.wrappedPlays(from: 0, to: 5000)
        #expect(plays.count == 2)
        #expect(plays[0] == WrappedPlay(startedAtMs: 1000, seconds: 30, counted: true,
                                        track: WrappedTrack(id: "a", title: "Song", artists: ["Artist", "Guest"], album: "LP", durationSec: 200)))
        #expect(plays[1].counted == false)
    }
}

/// A fresh temporary directory, removed with the value.
final class WrappedTempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("nowfrog-wrapped-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
