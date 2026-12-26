import Foundation
import Testing
@testable import NowfrogCore

/// A Drive with Takeout zips in memory: lists them newest first and serves byte ranges (remembered).
actor FakeTakeoutDrive: TakeoutDrive {
    var files: [(zip: TakeoutZip, data: Data)]
    private(set) var ranges: [String: [Range<Int>]] = [:]
    private(set) var listings = 0

    init(_ files: [(TakeoutZip, Data)]) {
        self.files = files.map { (zip: $0.0, data: $0.1) }
    }

    func add(_ zip: TakeoutZip, _ data: Data) { files.append((zip, data)) }

    func takeoutZips() async throws -> [TakeoutZip] {
        listings += 1
        return files.map(\.zip).sorted { ($0.createdTime ?? "") > ($1.createdTime ?? "") }
    }

    func range(fileID: String, offset: Int64, length: Int) async throws -> Data {
        guard let f = files.first(where: { $0.zip.id == fileID }) else { throw GoogleDriveError.notFound(fileID) }
        let r = Int(offset)..<(Int(offset) + length)
        ranges[fileID, default: []].append(r)
        return f.data.subdata(in: r)
    }
}

/// The Worker's /youtube/history and /youtube/fill, deduping like the real one.
final class FakeYouTubeWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var store: Set<String> = []
    private(set) var posted: [[[Any]]] = []
    private(set) var fills = 0
    private var pending = 0

    var transport: MockTransport {
        MockTransport { [self] req in
            lock.withLock {
                if req.url.path.hasSuffix("/youtube/history") {
                    let body = (try? JSONSerialization.jsonObject(with: req.body ?? Data())) as? [String: Any]
                    let entries = body?["entries"] as? [[Any]] ?? []
                    posted.append(entries)
                    let before = store.count
                    for e in entries { store.insert("\(e[0])|\(e[1])") }
                    pending = store.count
                    return MockTransport.json(200, #"{"added":\#(store.count - before),"views":\#(store.count),"pending":\#(pending)}"#)
                }
                if req.url.path.hasSuffix("/youtube/fill") {
                    fills += 1
                    let looked = min(pending, 2)
                    pending -= looked
                    return MockTransport.json(200, #"{"looked":\#(looked),"pending":\#(pending)}"#)
                }
                return MockTransport.json(404, "{}")
            }
        }
    }

    var views: Int { lock.withLock { store.count } }
}

@Suite struct YouTubeTakeoutImporterTests {
    static func history(_ extra: [String] = []) -> Data {
        var items = [
            #"{"header":"YouTube","titleUrl":"https://www.youtube.com/watch?v=FAKEvid0001","time":"2026-12-20T10:00:00Z","products":["YouTube"]}"#,
            #"{"header":"YouTube","titleUrl":"https://www.youtube.com/shorts/FAKEshort01","time":"2026-12-20T10:05:00Z"}"#,
            #"{"header":"YouTube","titleUrl":"https://www.youtube.com/watch?v=FAKEadvert1","time":"2026-12-20T10:06:00Z","details":[{"name":"From Google Ads"}]}"#,
            #"{"header":"YouTube Music","titleUrl":"https://music.youtube.com/watch?v=FAKEsong001","time":"2026-12-20T10:07:00Z"}"#,
            #"{"header":"YouTube","titleUrl":"https://www.youtube.com/watch?v=FAKEvid0002","time":"2026-12-21T20:00:00Z"}"#,
        ]
        items += extra
        return Data(("[" + items.joined(separator: ",") + "]").utf8)
    }

    static func takeout(_ history: Data?, photo: Int = 100_000, zip64: Bool = false) -> Data {
        var m = [ZipFixture.stored("Takeout/Google Foto/IMG_0001.jpg", Data(repeating: 1, count: photo))]
        if let history { m.append(ZipFixture.fakeDeflated("Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json", history)) }
        return ZipFixture.make(m, zip64: zip64).zip
    }

    static func zip(_ id: String, _ name: String, _ data: Data, _ created: String, owned: Bool = true) -> (TakeoutZip, Data) {
        (TakeoutZip(id: id, name: name, size: Int64(data.count), createdTime: created, ownedByMe: owned), data)
    }

    let t0 = Date(timeIntervalSince1970: 1_798_189_230)

    @Test func exportKeysGroupTheParts() {
        #expect(TakeoutZip(id: "a", name: "takeout-20261201T101530Z-001.zip", size: 1, ownedByMe: true).exportKey == "20261201T101530Z")
        #expect(TakeoutZip(id: "b", name: "takeout-20261201T101530Z-3-002.zip", size: 1, ownedByMe: true).exportKey == "20261201T101530Z")
        #expect(TakeoutZip(id: "c", name: "takeout-mine.zip", size: 1, createdTime: "2026-12-01T10:00:00Z", ownedByMe: true).exportKey == "2026-12-01T10:00:00Z")
        #expect(TakeoutZip(id: "a", name: "takeout-20261201T101530Z-001.zip", size: 1, ownedByMe: true).exportDate
                == YouTubeImportCard.date("2026-12-01T10:15:30Z"))
    }

    @Test func anInvalidStampFailsClosed() {
        let bogus = TakeoutZip(id: "x", name: "takeout-99999999T999999Z-001.zip", size: 10,
                               createdTime: "2026-12-01T00:00:00Z", ownedByMe: true)
        #expect(bogus.exportDate == nil)
        // the key never takes the bogus stamp: the check and the selection read the same value
        #expect(bogus.exportKey == "2026-12-01T00:00:00Z")
        #expect(YouTubeTakeoutImporter.eligible([bogus], now: t0).isEmpty)
        #expect(YouTubeTakeoutImporter.plan([bogus], state: YouTubeTakeoutState(), now: t0) == nil)
        // a rolled-over date is not a real one either
        #expect(TakeoutZip(id: "y", name: "takeout-20260231T000000Z-001.zip", size: 10, ownedByMe: true).exportDate == nil)
        // a real stamp wins over the creation time, for both
        let real = TakeoutZip(id: "z", name: "takeout-20261201T101530Z-001.zip", size: 10, createdTime: "2026-12-02T00:00:00Z", ownedByMe: true)
        #expect(real.exportKey == "20261201T101530Z")
        #expect(real.exportDate == YouTubeImportCard.date("2026-12-01T10:15:30Z"))
    }

    @Test func onlyAndreasOwnPastExportsAreEligible() {
        let now = t0 // 2026-12-25
        let zips = [
            TakeoutZip(id: "mine", name: "takeout-20261201T000000Z-001.zip", size: 10, ownedByMe: true),
            TakeoutZip(id: "shared", name: "takeout-20261220T000000Z-001.zip", size: 10, ownedByMe: false),
            TakeoutZip(id: "future", name: "takeout-20270601T000000Z-001.zip", size: 10, ownedByMe: true),
            TakeoutZip(id: "futureCreated", name: "takeout-mine.zip", size: 10, createdTime: "2027-06-01T00:00:00Z", ownedByMe: true),
            TakeoutZip(id: "undated", name: "takeout-mine.zip", size: 10, ownedByMe: true),
            TakeoutZip(id: "empty", name: "takeout-20261202T000000Z-001.zip", size: 0, ownedByMe: true),
            TakeoutZip(id: "notTakeout", name: "my-takeout-20261201T000000Z.zip", size: 10, ownedByMe: true),
        ]
        #expect(YouTubeTakeoutImporter.eligible(zips, now: now).map(\.id) == ["mine"])
        // a newer export shared by someone else or dated in the future never wins over Andrea's own
        #expect(YouTubeTakeoutImporter.plan(zips, state: YouTubeTakeoutState(), now: now)?.export == "20261201T000000Z")
    }

    @Test func theDriveQueryAsksOnlyForOwnedTakeoutZipsAndDropsTheRest() async throws {
        let t = MockTransport { req in
            if req.headers["Range"] != nil {
                #expect(req.headers["Range"] == "bytes=10-19")
                #expect(req.url.absoluteString.hasSuffix("/files/abc?alt=media"))
                return HTTPResponse(status: 206, headers: [:], body: Data(repeating: 9, count: 10))
            }
            return MockTransport.json(200, #"""
            {"files":[{"id":"a","name":"takeout-20261201T000000Z-001.zip","size":"100","ownedByMe":true},
                      {"id":"b","name":"takeout-20261201T000000Z-002.zip","size":"100","ownedByMe":false},
                      {"id":"c","name":"takeout-20261201T000000Z-003.zip","size":"100"},
                      {"id":"d","name":"takeout-20261201T000000Z-004.zip","ownedByMe":true}]}
            """#)
        }
        let tokens = MemoryGoogleTokens(GoogleTokens(accessToken: "fake-access", expiresAt: .distantFuture, refreshToken: "fake-refresh"))
        let client = GoogleDriveClient(config: GoogleOAuthConfig(clientID: "test.apps.googleusercontent.com"), transport: t, tokens: tokens)
        let zips = try await client.takeoutZips()
        #expect(zips == [TakeoutZip(id: "a", name: "takeout-20261201T000000Z-001.zip", size: 100, ownedByMe: true)])
        let url = try #require(t.requests.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "q" }?.value == "name contains 'takeout-' and mimeType = 'application/zip' and 'me' in owners and trashed = false")
        #expect(items.first { $0.name == "fields" }?.value?.contains("ownedByMe") == true)
        #expect(items.first { $0.name == "orderBy" }?.value == "createdTime desc")
        #expect(try await client.range(fileID: "abc", offset: 10, length: 10) == Data(repeating: 9, count: 10))
    }

    @Test func aMemberDeclaredPastTheCapIsNeverDownloaded() async throws {
        var m = ZipFixture.fakeDeflated("Takeout/YouTube and YouTube Music/history/watch-history.json", Data("[]".utf8))
        m.size = Int(YouTubeTakeoutImporter.maxMember) + 1
        let data = ZipFixture.make([m]).zip
        let drive = FakeTakeoutDrive([Self.zip("z", "takeout-20261201T000000Z-001.zip", data, "2026-12-01T00:00:00Z")])
        let api = APIClient(baseURL: URL(string: "https://w.dev/")!, auth: .bearer("tok"), transport: FakeYouTubeWorker().transport)
        let importer = YouTubeTakeoutImporter(drive: drive, api: api, inflate: { _, _ in
            Issue.record("inflate must not run")
            return Data()
        })
        await #expect(throws: ZipRangeReader.ReadError.tooLarge(YouTubeTakeoutImporter.maxMember + 1)) {
            _ = try await importer.run(YouTubeTakeoutState(), now: t0)
        }
        // only the tail and the directory were read: no local header, no data
        #expect(await drive.ranges["z"]?.count == 2)
    }

    @Test func importsTheNewestExportOnceThenOnlyNewViews() async throws {
        let drive = FakeTakeoutDrive([
            Self.zip("old1", "takeout-20261001T000000Z-001.zip", Self.takeout(Self.history()), "2026-10-01T00:00:00Z"),
            Self.zip("new1", "takeout-20261201T000000Z-001.zip", Self.takeout(nil, photo: 200_000), "2026-12-01T00:00:00Z"),
            Self.zip("new2", "takeout-20261201T000000Z-002.zip", Self.takeout(Self.history(), zip64: true), "2026-12-01T00:01:00Z"),
        ])
        let worker = FakeYouTubeWorker()
        let api = APIClient(baseURL: URL(string: "https://w.dev/")!, auth: .bearer("tok"), transport: worker.transport)
        let importer = YouTubeTakeoutImporter(drive: drive, api: api, inflate: ZipFixture.reverseInflate)
        let seen = TakeoutProgressLog()
        var state = try await importer.run(YouTubeTakeoutState(), now: t0, progress: { await seen.add($0) })

        #expect(worker.views == 3)
        #expect(worker.posted.count == 1)
        #expect(worker.posted[0].map { $0.count } == [3, 3, 3]) // ids, times and the Shorts flag only
        #expect(state.lastExport == "20261201T000000Z")
        #expect(state.lastImportAt == t0)
        #expect(state.lastNewViews == 3)
        #expect(state.lastPending == 0)
        #expect(state.sentThrough == YouTubeTakeout.utc(2026, 12, 21, 20, 0, 0))
        #expect(Set(state.processed) == ["new1", "new2"])
        #expect(state.lastCheckAt == t0)
        #expect(state.lastError == nil)
        #expect(worker.fills == 2)
        // the older export is never opened; the photo never downloaded
        #expect(await drive.ranges["old1"] == nil)
        #expect(await drive.ranges["new1"]!.allSatisfy { $0.lowerBound >= 100_000 })
        #expect(await seen.all.contains(.init(phase: .reading, done: 1, total: 2)))
        #expect(await seen.all.last == .init(phase: .durations, done: 2, total: 2))

        // nothing new on Drive: one listing, nothing read or sent
        let again = try await importer.run(state, now: t0.addingTimeInterval(86_400))
        #expect(worker.posted.count == 1)
        #expect(again.lastImportAt == t0)
        state = again

        // the next export: the whole history again plus one view; only the views from the last one sent on go
        let more = Self.history([#"{"header":"YouTube","titleUrl":"https://youtu.be/FAKEvid0003","time":"2027-02-01T08:00:00Z"}"#])
        await drive.add(Self.zip("feb1", "takeout-20270201T000000Z-001.zip", Self.takeout(more), "2027-02-01T00:00:00Z").0,
                        Self.takeout(more))
        let t1 = t0.addingTimeInterval(62 * 86_400)
        state = try await importer.run(state, now: t1)
        #expect(worker.posted.count == 2)
        #expect(worker.posted[1].map { "\($0[0])" } == ["FAKEvid0002", "FAKEvid0003"])
        #expect(state.lastNewViews == 1)
        #expect(state.lastImportAt == t1)
        #expect(state.processed == ["feb1"])
        #expect(worker.views == 4)
    }

    @Test func aFailureIsRememberedAndRetriedLater() async throws {
        let drive = FakeTakeoutDrive([Self.zip("z", "takeout-20261201T000000Z-001.zip", Data(repeating: 0, count: 100), "2026-12-01T00:00:00Z")])
        let api = APIClient(baseURL: URL(string: "https://w.dev/")!, auth: .bearer("tok"), transport: FakeYouTubeWorker().transport)
        let importer = YouTubeTakeoutImporter(drive: drive, api: api, inflate: ZipFixture.reverseInflate)
        let box = StateBox()
        await #expect(throws: ZipRangeReader.ReadError.notAZip) {
            _ = try await importer.run(YouTubeTakeoutState(), now: t0, save: { await box.set($0) })
        }
        let s = try #require(await box.value)
        #expect(s.lastError == "not a ZIP archive")
        #expect(s.lastAttemptAt == t0)
        #expect(s.processed.isEmpty)
        #expect(!s.isDue(now: t0.addingTimeInterval(1800)))
        #expect(s.isDue(now: t0.addingTimeInterval(3700)))
    }

    @Test func dueOnceADay() {
        var s = YouTubeTakeoutState()
        #expect(s.isDue(now: t0))
        s.lastCheckAt = t0
        s.lastAttemptAt = t0
        #expect(!s.isDue(now: t0.addingTimeInterval(23 * 3600)))
        #expect(s.isDue(now: t0.addingTimeInterval(25 * 3600)))
    }

    @Test func theStateRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yt-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = YouTubeTakeoutStateStore(directory: dir)
        #expect(store.load() == YouTubeTakeoutState())
        var s = YouTubeTakeoutState()
        s.processed = ["a"]
        s.sentThrough = 42
        s.lastImportAt = t0
        s.lastNewViews = 7
        store.save(s)
        #expect(store.load() == s)
    }
}

actor TakeoutProgressLog {
    private(set) var all: [YouTubeTakeoutImporter.Progress] = []
    func add(_ p: YouTubeTakeoutImporter.Progress) { all.append(p) }
}

actor StateBox {
    private(set) var value: YouTubeTakeoutState?
    func set(_ s: YouTubeTakeoutState) { value = s }
}

/// The Today row for the app's Google Takeout imports.
@Suite struct YouTubeImportCardTests {
    let importedAt = Date(timeIntervalSince1970: 1_798_189_230) // 2026-12-25T09:00:30Z

    func state(views: Int = 412, pending: Int = 0) -> YouTubeTakeoutState {
        var s = YouTubeTakeoutState()
        s.lastImportAt = importedAt
        s.lastNewViews = views
        s.lastPending = pending
        return s
    }

    func make(_ s: YouTubeTakeoutState?, _ seen: YouTubeImportSeen, _ now: Date,
              progress: YouTubeTakeoutImporter.Progress? = nil, history: String? = nil) -> YouTubeImportCard? {
        YouTubeImportCard.make(state: s, progress: progress, historyUpdatedAt: history, seen: seen, now: now)
    }

    @Test func progressWhileReading() {
        let c = make(nil, YouTubeImportSeen(), importedAt, progress: .init(phase: .reading, done: 1, total: 3))
        #expect(c == .importing(done: 2, total: 3))
        #expect(c?.title == "Importing YouTube history…")
        #expect(c?.detail.hasPrefix("2/3 files") == true)
        // looking up durations: Time Spent is already updated, the import card shows
        #expect(make(state(), YouTubeImportSeen(), importedAt, progress: .init(phase: .durations, done: 3, total: 3))?.title == "New YouTube data imported")
    }

    @Test func newViewsShowOnceUntilSeen() throws {
        var seen = YouTubeImportSeen()
        let now = importedAt.addingTimeInterval(3600)
        let card = try #require(make(state(), seen, now))
        #expect(card == .imported(views: 412, pending: 0, key: "2026-12-25T09:00:30Z"))
        #expect(card.line == "New YouTube data imported · 412 views · Time Spent updated")
        seen.dismiss(card)
        #expect(make(state(), seen, now) == nil)
        var next = state(views: 1, pending: 3)
        next.lastImportAt = importedAt.addingTimeInterval(62 * 86_400)
        let again = try #require(make(next, seen, next.lastImportAt!))
        #expect(again.line == "New YouTube data imported · 1 view · Time Spent updated · 3 durations still being looked up")
    }

    @Test func groupedCounts() {
        #expect(YouTubeImportCard.imported(views: 12_345, pending: 0, key: "k").detail == "12,345 views · Time Spent updated")
    }

    @Test func nothingWithoutAnImport() {
        #expect(make(nil, YouTubeImportSeen(), Date()) == nil)
        #expect(make(YouTubeTakeoutState(), YouTubeImportSeen(), Date()) == nil)
        #expect(make(state(views: 0), YouTubeImportSeen(), importedAt) == nil)
    }

    @Test func afterSeventyDaysAGentleReminderUntilTheNextImport() throws {
        var seen = YouTubeImportSeen(seenImport: "2026-12-25T09:00:30Z")
        #expect(make(state(), seen, importedAt.addingTimeInterval(70 * 86_400)) == nil)
        let late = importedAt.addingTimeInterval(71 * 86_400)
        let card = try #require(make(state(), seen, late))
        #expect(card == .stale(days: 71, key: "2026-12-25T09:00:30Z"))
        #expect(card.line == "No new YouTube export yet · Check that Google Takeout's 2-month export is still on.")
        seen.dismiss(card)
        #expect(make(state(), seen, late.addingTimeInterval(30 * 86_400)) == nil)
        var next = state()
        next.lastImportAt = importedAt.addingTimeInterval(100 * 86_400)
        seen.seenImport = YouTubeImportCard.stamp(next.lastImportAt!)
        if case .stale = try #require(make(next, seen, importedAt.addingTimeInterval(200 * 86_400))) {} else { Issue.record("expected stale") }
    }

    @Test func aHistoryFromBeforeTheAppImportsCountsForTheReminder() throws {
        let now = try #require(YouTubeImportCard.date("2026-12-25T00:00:00Z"))
        if case .stale(let days, _) = try #require(make(nil, YouTubeImportSeen(), now, history: "2026-09-01T00:00:00.000Z")) {
            #expect(days == 115)
        } else { Issue.record("expected stale") }
        #expect(make(nil, YouTubeImportSeen(), now, history: "2026-12-01T00:00:00Z") == nil)
    }
}
