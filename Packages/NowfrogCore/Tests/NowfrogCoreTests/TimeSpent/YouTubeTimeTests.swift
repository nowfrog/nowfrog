import Foundation
import Testing
@testable import NowfrogCore

/// YouTube & Shorts from the Google Takeout watch history: the Worker's daily totals → Time Spent.
@Suite struct TimeSpentYouTubeTests {
    let rome = RomeTime()

    static let sample = #"""
    {"version":1,"tz":"Europe/Rome","updatedAt":"2026-12-25T10:00:00.000Z","videos":3,"views":4,"pending":1,
     "capMinutes":60,
     "days":{"2026-12-20":{"seconds":3900,"shorts":300,"normal":3600,"views":3},
             "2026-12-21":{"seconds":45,"shorts":45,"normal":0,"views":1},
             "bad-day":{"seconds":10,"shorts":0,"normal":10,"views":1}}}
    """#

    @Test func theWorkerAnswerDecodesAndBecomesOneEntryPerDay() throws {
        let d = try JSONDecoder().decode(YouTubeDaily.self, from: Data(Self.sample.utf8))
        #expect(d.videos == 3)
        #expect(d.pending == 1)
        #expect(d.days["2026-12-20"] == YouTubeDaily.Day(seconds: 3900, shorts: 300, normal: 3600, views: 3))
        #expect(d.totalSeconds == 3955)
        #expect(d.shortsSeconds == 345)
        let entries = TimeSpentSources.youtube(d, calendar: rome.calendar)
        #expect(entries == [
            TimeSpentEntry(category: .videos, day: rome.date(2026, 12, 20), minutes: 65),
            TimeSpentEntry(category: .videos, day: rome.date(2026, 12, 21), minutes: 0.75),
        ])
    }

    @Test func missingFieldsDecodeAsEmpty() throws {
        let d = try JSONDecoder().decode(YouTubeDaily.self, from: Data(#"{"days":{"2026-01-01":{"seconds":60}}}"#.utf8))
        #expect(d.videos == 0)
        #expect(d.days["2026-01-01"] == YouTubeDaily.Day(seconds: 60, shorts: 0, normal: 60, views: 0))
        #expect(YouTubeDaily().days.isEmpty)
        #expect(TimeSpentSources.youtube(YouTubeDaily(), calendar: rome.calendar).isEmpty)
    }

    @Test func theStoreKeepsItInProfile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("yt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = LocalFolders(documents: root.appendingPathComponent("Documents"), support: root.appendingPathComponent("Support"))
        let store = YouTubeDailyStore(folders: folders)
        #expect(try store.load() == nil)
        let d = try JSONDecoder().decode(YouTubeDaily.self, from: Data(Self.sample.utf8))
        try store.save(d)
        #expect(try store.load() == d)
        #expect(store.fileURL.path.hasSuffix("Profile/youtube-watch-time.json"))
        #expect(YouTubeDailyStore.relativePath == "Profile/youtube-watch-time.json")
    }

    @Test func theClientAsksForTheProfileTimeZone() async throws {
        let t = MockTransport { _ in MockTransport.json(200, Self.sample) }
        let api = APIClient(baseURL: URL(string: "https://w.dev/")!, auth: .bearer("tok"), transport: t)
        let d = try await YouTubeDailyClient.fetch(api, timeZone: TimeZone(identifier: "Europe/Rome")!)
        #expect(d.views == 4)
        #expect(t.requests.first?.url.absoluteString == "https://w.dev/youtube/daily?tz=Europe/Rome")
        #expect(t.requests.first?.method == "GET")
    }

    @Test func youTubeIsAnEstimateWithItsOwnTitle() {
        #expect(TimeSpentCategory.videos.title == "YouTube & Shorts")
        #expect(TimeSpentCategory.videos.isEstimate)
        #expect(TimeSpentCategory.books.isEstimate)
        #expect(!TimeSpentCategory.tv.isEstimate)
        #expect(TimeSpentCategory.dedicated.contains(.videos))
    }
}

@Suite struct TimeSpentOverviewTests {
    let rome = RomeTime()

    @Test func oneRowPerCategoryWithDataAndTheRestMeasuringFromNow() {
        let l = TimeSpentLedger(entries: [
            TimeSpentEntry(category: .tv, day: nil, minutes: 194 * 1440),
            TimeSpentEntry(category: .movies, day: rome.date(2026, 1, 1), minutes: 69 * 1440),
            TimeSpentEntry(category: .books, day: nil, minutes: 8 * 1440),
            TimeSpentEntry(category: .videos, day: rome.date(2026, 12, 1), minutes: 97 * 1440),
            TimeSpentEntry(category: .music, day: rome.date(2026, 12, 1), minutes: 600),
        ], calendar: rome.calendar)
        let o = TimeSpentOverview(ledger: l)
        #expect(o.rows.map(\.category) == [.tv, .movies, .books, .videos])
        #expect(o.rows[0].fraction == 1)
        #expect(o.rows[3].fraction == 0.5)
        #expect(o.measuring == [.games, .rss])
        #expect(o.music == 600)
        // music is never a row
        #expect(!o.rows.contains { $0.category == .music })
        #expect(o.measuringLine == "Measuring from now: Games, RSS")
        #expect(TimeSpentOverview(ledger: TimeSpentLedger(entries: [], calendar: rome.calendar)).rows.isEmpty)
    }

    @Test func nothingToMeasureMeansNoLine() {
        let l = TimeSpentLedger(entries: TimeSpentCategory.dedicated.map {
            TimeSpentEntry(category: $0, day: nil, minutes: 10)
        }, calendar: rome.calendar)
        #expect(TimeSpentOverview(ledger: l).measuringLine == nil)
    }

    @Test func rowAmountsAreDaysWithATildeForEstimates() {
        #expect(TimeSpentFormat.rowAmount(194 * 1440, .tv) == "194 days")
        #expect(TimeSpentFormat.rowAmount(8 * 1440 + 60, .books) == "~8 days")
        #expect(TimeSpentFormat.rowAmount(2.5 * 1440, .videos) == "~2.5 days")
        #expect(TimeSpentFormat.rowAmount(1440, .games) == "1 day")
        #expect(TimeSpentFormat.rowAmount(90, .rss) == "1.5 h")
        #expect(TimeSpentFormat.rowAmount(90, .videos) == "~1.5 h")
    }

    @Test func theNotesExplainEveryEstimateOnce() {
        let l = TimeSpentLedger(entries: [
            TimeSpentEntry(category: .tv, day: rome.date(2026, 1, 1), minutes: 600),
            TimeSpentEntry(category: .tv, day: nil, minutes: 120),
        ], calendar: rome.calendar)
        let notes = TimeSpentNotes.lines(ledger: l, youtube: nil)
        #expect(notes.contains("Sleep is estimated at 7.5 hours a day."))
        #expect(notes.contains("Books are estimated at 1.5 minutes a page."))
        #expect(notes.contains("TV Shows: 2 h without a date (in the totals, not on the grid or in This week)."))
        #expect(notes.contains { $0.hasPrefix("YouTube & Shorts: an estimate from your Google Takeout watch history") && $0.contains("capped at 60 minutes") })
        #expect(notes.contains { $0.contains("Music") && $0.contains("not in the total") })
        let yt = YouTubeDaily(videos: 120, views: 200, pending: 30)
        #expect(TimeSpentNotes.lines(ledger: l, youtube: yt).contains("YouTube: 200 views of 120 videos imported; 30 durations still being looked up."))
    }
}
