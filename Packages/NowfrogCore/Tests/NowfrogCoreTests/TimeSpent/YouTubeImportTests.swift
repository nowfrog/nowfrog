import Foundation
import Testing
@testable import NowfrogCore

/// The Today row for the Google Takeout imports (the PC's scheduled task → the Worker's import record).
@Suite struct YouTubeImportCardTests {
    static let sample = #"""
    {"lastImportAt":"2026-12-25T09:00:30.000Z","newViews":412,"imports":3,"views":52000,"pending":0,
     "historyUpdatedAt":"2026-12-25T09:05:00.000Z"}
    """#
    let importedAt = Date(timeIntervalSince1970: 1_798_189_230) // 2026-12-25T09:00:30Z

    func status() throws -> YouTubeImportStatus {
        try JSONDecoder().decode(YouTubeImportStatus.self, from: Data(Self.sample.utf8))
    }

    @Test func theWorkerAnswerDecodesLeniently() throws {
        let s = try status()
        #expect(s == YouTubeImportStatus(lastImportAt: "2026-12-25T09:00:30.000Z", newViews: 412, imports: 3, views: 52000,
                                         pending: 0, historyUpdatedAt: "2026-12-25T09:05:00.000Z"))
        #expect(YouTubeImportCard.date(s.lastImportAt!) == importedAt)
        let empty = try JSONDecoder().decode(YouTubeImportStatus.self, from: Data(#"{"lastImportAt":null}"#.utf8))
        #expect(empty == YouTubeImportStatus())
    }

    @Test func newViewsShowOnceUntilSeen() throws {
        let s = try status()
        let now = importedAt.addingTimeInterval(3600)
        var seen = YouTubeImportSeen()
        let card = try #require(YouTubeImportCard.make(s, seen: seen, now: now))
        #expect(card == .imported(views: 412, pending: 0, key: "2026-12-25T09:00:30.000Z"))
        #expect(card.line == "New YouTube data imported · 412 views · Time Spent updated")
        seen.dismiss(card)
        #expect(YouTubeImportCard.make(s, seen: seen, now: now) == nil)
        // the next import shows again
        var next = s
        next.lastImportAt = "2027-02-25T09:00:00Z"
        next.newViews = 1
        next.pending = 3
        let again = try #require(YouTubeImportCard.make(next, seen: seen, now: now.addingTimeInterval(62 * 86_400)))
        #expect(again.line == "New YouTube data imported · 1 view · Time Spent updated · 3 durations still being looked up")
    }

    @Test func groupedCounts() {
        #expect(YouTubeImportCard.imported(views: 12_345, pending: 0, key: "k").detail == "12,345 views · Time Spent updated")
    }

    @Test func nothingWithoutAnImportOrAStatus() {
        #expect(YouTubeImportCard.make(nil, seen: YouTubeImportSeen(), now: Date()) == nil)
        #expect(YouTubeImportCard.make(YouTubeImportStatus(), seen: YouTubeImportSeen(), now: Date()) == nil)
        // an import with nothing new is not a card
        let quiet = YouTubeImportStatus(lastImportAt: "2026-12-25T09:00:30Z", newViews: 0)
        #expect(YouTubeImportCard.make(quiet, seen: YouTubeImportSeen(), now: importedAt) == nil)
    }

    @Test func afterSeventyDaysAGentleReminderUntilTheNextImport() throws {
        let s = try status()
        var seen = YouTubeImportSeen(seenImport: s.lastImportAt)
        #expect(YouTubeImportCard.make(s, seen: seen, now: importedAt.addingTimeInterval(70 * 86_400)) == nil)
        let late = importedAt.addingTimeInterval(71 * 86_400)
        let card = try #require(YouTubeImportCard.make(s, seen: seen, now: late))
        #expect(card == .stale(days: 71, key: "2026-12-25T09:00:30.000Z"))
        #expect(card.line == "No new YouTube export yet · Check that Google Takeout's 2-month export is still on.")
        seen.dismiss(card)
        #expect(YouTubeImportCard.make(s, seen: seen, now: late.addingTimeInterval(30 * 86_400)) == nil)
        // a new import, then 70 more days without one: it comes back
        var next = s
        next.lastImportAt = "2027-03-10T09:00:00Z"
        seen.seenImport = next.lastImportAt
        let back = try #require(YouTubeImportCard.make(next, seen: seen, now: importedAt.addingTimeInterval(200 * 86_400)))
        if case .stale(_, let key) = back { #expect(key == "2027-03-10T09:00:00Z") } else { Issue.record("expected stale") }
    }

    @Test func historyImportedBeforeTheRecordCountsForTheReminder() throws {
        let old = YouTubeImportStatus(views: 900, historyUpdatedAt: "2026-09-01T00:00:00Z")
        let now = try #require(YouTubeImportCard.date("2026-12-25T00:00:00Z"))
        if case .stale(let days, _) = try #require(YouTubeImportCard.make(old, seen: YouTubeImportSeen(), now: now)) {
            #expect(days == 115)
        } else { Issue.record("expected stale") }
    }

    @Test func theClientAsksTheImportStatus() async throws {
        let t = MockTransport { _ in MockTransport.json(200, Self.sample) }
        let api = APIClient(baseURL: URL(string: "https://w.dev/")!, auth: .bearer("tok"), transport: t)
        let s = try await YouTubeImportStatusClient.fetch(api)
        #expect(s.newViews == 412)
        #expect(t.requests.first?.url.absoluteString == "https://w.dev/youtube/import-status")
        #expect(t.requests.first?.method == "GET")
    }
}
