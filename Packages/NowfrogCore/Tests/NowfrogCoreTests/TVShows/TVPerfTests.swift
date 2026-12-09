import XCTest
@testable import NowfrogCore

/// A library the size of the owner's (300 shows, 6,000 watched episodes, 150 followed, ~100 episodes each):
/// the work the screens and the start-up do must stay small.
final class TVPerfTests: XCTestCase {
    static let now = ISO8601DateFormatter().date(from: "2026-12-09T18:00:00Z")!

    static func utc() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }

    /// 300 shows; the first 150 followed; 20 watched episodes each (6,000); 100 episodes per show, weekly,
    /// the last few still to air.
    static func synthetic() -> (doc: TVDocument, episodes: [String: [Episode]]) {
        var doc = TVDocument()
        var episodes: [String: [Episode]] = [:]
        // Every three days; the last ten of each show still to air.
        let start = now.addingTimeInterval(-90 * 3 * 86400)
        doc.lists = ["Favourites": [], "Watchlist": [], "Seen": []]
        doc.listOrder = ["Favourites", "Watchlist", "Seen"]
        for i in 0..<300 {
            let id = ShowID.number(1000 + i)
            var s = ShowSnapshot(id: id, name: "Show \(i) The Series")
            s.genres = ["Drama", "Comedy"]
            s.network = "Network \(i % 7)"
            s.premiered = "20\(10 + i % 15)-01-01"
            s.status = i % 3 == 0 ? "Ended" : "Running"
            s.summary = "<p>A long summary of show \(i) with <b>HTML</b> and words, many words, to search.</p>"
            s.cast = (0..<10).map { CastMember(name: "Actor \($0 + i)", character: "Role \($0)", image: nil) }
            s.addedDate = "2024-05-0\(1 + i % 9)"
            doc.shows[id.key] = s
            if i < 150 { doc.followed.append(id) }
            doc.lists[i % 2 == 0 ? "Seen" : "Watchlist"]!.append(id)
            var marks: [String: WatchMark] = [:]
            for n in 1...20 { marks["1-\(n)"] = n % 2 == 0 ? .flag : .stamp("2026-12-0\(1 + n % 8)T20:00:00Z") }
            doc.watched[id.key] = marks
            var eps: [Episode] = []
            for n in 0..<100 {
                let air = start.addingTimeInterval(Double(n) * 3 * 86400 + Double(i) * 600)
                let stamp = ISO8601DateFormatter().string(from: air)
                eps.append(Episode(season: 1 + n / 25, number: 1 + n % 25, name: "Episode \(n) of \(i)",
                                   airdate: String(stamp.prefix(10)), airstamp: stamp, runtime: 45,
                                   summary: "What happens in episode \(n) of show \(i): plenty."))
            }
            episodes[id.key] = eps
        }
        return (doc, episodes)
    }

    func ms(_ start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// Debug builds on the Windows runner are several times slower than the app; the limits hold there too.
    static let limit = 100.0

    func testNextUpAndCalendarForTheWholeLibraryAreFast() {
        let (doc, episodes) = Self.synthetic()
        let cal = Self.utc()
        _ = TVDerived.compute(doc, episodes: episodes, now: Self.now, calendar: cal)
        let t = ContinuousClock.now
        let derived = TVDerived.compute(doc, episodes: episodes, now: Self.now, calendar: cal)
        let took = ms(t)
        print("PERF TVDerived.compute \(took) ms")
        XCTAssertEqual(derived.nextUp.count, 150)
        XCTAssertEqual(derived.upcoming.count, 150)
        XCTAssertLessThan(took, Self.limit * 2, "Next Up + Calendar for 150 followed shows")
    }

    func testSearchItemsForTheWholeLibraryAreFast() async {
        let (doc, episodes) = Self.synthetic()
        let t = ContinuousClock.now
        let items = TVSearchItems.items(doc, episodes: episodes)
        let took = ms(t)
        print("PERF searchItems \(took) ms")
        XCTAssertEqual(items.count, 300 + 300 * 100)
        XCTAssertLessThan(took, Self.limit * 5, "30,300 search items")
        // Indexing the same items again prepares nothing again.
        let index = SearchIndex()
        await index.replace(section: .tvShows, items: items)
        let first = await index.prepared
        let t2 = ContinuousClock.now
        await index.replace(section: .tvShows, items: items)
        print("PERF index.replace again \(ms(t2)) ms")
        let again = await index.prepared
        XCTAssertEqual(first, items.count)
        XCTAssertEqual(again, first)
    }

    func testStartUpReadsEachEpisodeListOnce() async throws {
        let (doc, episodes) = Self.synthetic()
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        let mirrors = MirrorStore(store: store)
        for (k, e) in episodes { try await mirrors.save(e, service: .tvfrog, collection: "episodes-\(k)") }
        let library = TVLibrary(mirrors: mirrors, queue: SyncQueue(store: store),
                                activity: ActivityLog(directory: dir.appendingPathComponent("a")), metadata: nil,
                                uploads: dir.appendingPathComponent("u"), now: { Self.now })
        try await library.replaceServer(doc, etag: "\"v1\"")
        let t = ContinuousClock.now
        let cached = await library.cachedEpisodes(for: doc.followed)
        print("PERF cachedEpisodes(150 followed) \(ms(t)) ms")
        XCTAssertEqual(cached.count, 150)
        // Fresh lists need no request.
        let stale = await library.staleEpisodeLists(doc.followed)
        XCTAssertEqual(stale, [])
    }

    func testProbe() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TV_PERF_PROBE"] != nil, "measurement only")
        let (doc, episodes) = Self.synthetic()
        let cal = Self.utc()
        var t = ContinuousClock.now
        let next = TVSchedule.nextUp(doc, episodes: episodes, now: Self.now, calendar: cal)
        print("PERF nextUp \(ms(t)) ms (\(next.count))")
        t = .now
        let up = TVSchedule.upcoming(doc, episodes: episodes, now: Self.now, calendar: cal)
        print("PERF upcoming \(ms(t)) ms (\(up.count))")
        t = .now
        let items = TVSearchItems.items(doc, episodes: episodes)
        print("PERF searchItems \(ms(t)) ms (\(items.count))")
        let index = SearchIndex()
        t = .now
        await index.replace(section: .tvShows, items: items)
        print("PERF index.replace \(ms(t)) ms")
        let dir = try makeTempDir(self)
        let mirrors = MirrorStore(store: JSONFileStore(directory: dir))
        struct State: Codable, Sendable { var document: TVDocument; var etag: String? }
        t = .now
        try await mirrors.save([State(document: doc, etag: nil)], service: .tvfrog, collection: "library")
        print("PERF mirror save doc \(ms(t)) ms")
        t = .now
        _ = await mirrors.load([State].self, service: .tvfrog, collection: "library")
        print("PERF mirror load doc \(ms(t)) ms")
        for (k, e) in episodes { try await mirrors.save(e, service: .tvfrog, collection: "episodes-\(k)") }
        let library = TVLibrary(mirrors: mirrors, queue: SyncQueue(store: JSONFileStore(directory: dir)),
                                activity: ActivityLog(directory: dir.appendingPathComponent("a")), metadata: nil,
                                uploads: dir.appendingPathComponent("u"))
        t = .now
        let cached = await library.cachedEpisodes(for: doc.shows.values.map(\.id))
        print("PERF cachedEpisodes(all) \(ms(t)) ms (\(cached.count))")
        t = .now
        for _ in 0..<10 { _ = doc == doc }
        print("PERF doc== x10 \(ms(t)) ms")
    }
}

/// The fixes behind the start-up slowness after the TVfrog login: nothing is redone when nothing changed.
final class TVNoRepeatTests: XCTestCase {
    func testTheHandReadTimestampsMatchTheFormatter() {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        let ff = ISO8601DateFormatter()
        ff.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for s in ["2026-12-08T21:14:05Z", "2013-06-24T22:00:00+00:00", "2026-03-01T01:30:00+09:00", "1999-12-31T23:59:59-05:30",
                  "2024-02-29T00:00:00Z", "2026-12-08T00:00:00Z", "1970-01-01T00:00:00Z", "2100-03-01T12:00:00Z"] {
            XCTAssertEqual(TVDates.fastTimestamp(s), f.date(from: s), s)
            XCTAssertEqual(TVDates.parseTimestamp(s), f.date(from: s), s)
        }
        for s in ["2026-12-08T21:14:05.123Z", "2026-12-08T21:14:05.5+01:00"] {
            let a = TVDates.fastTimestamp(s)?.timeIntervalSince1970 ?? 0
            let b = ff.date(from: s)?.timeIntervalSince1970 ?? -1
            XCTAssertEqual(a, b, accuracy: 0.001, s)
        }
        // Not the usual form: the formatter decides.
        for s in ["2026-02-30T10:00:00Z", "2026-12-08 21:14:05Z", "2026-12-08T21:14Z", "2026-12-08", "", "garbage-not-a-date!!"] {
            XCTAssertNil(TVDates.fastTimestamp(s), s)
        }
        XCTAssertNil(TVDates.parseTimestamp("garbage"))
    }

    func testDerivedMatchesNextUpAndCalendar() {
        let (doc, episodes) = TVPerfTests.synthetic()
        let cal = TVPerfTests.utc()
        let d = TVDerived.compute(doc, episodes: episodes, now: TVPerfTests.now, calendar: cal)
        XCTAssertEqual(d.nextUp, TVSchedule.nextUp(doc, episodes: episodes, now: TVPerfTests.now, calendar: cal))
        XCTAssertEqual(d.upcoming, TVSchedule.upcoming(doc, episodes: episodes, now: TVPerfTests.now, calendar: cal))
        // The single pass gives what the two separate rules give.
        for id in doc.followed {
            let eps = episodes[id.key]!
            let w = doc.watchedSet(id)
            let one = TVSchedule.nextAndLeft(eps, watched: w, source: id.source, now: TVPerfTests.now, calendar: cal)
            XCTAssertEqual(one?.next, TVSchedule.nextToWatch(eps, watched: w, source: id.source, now: TVPerfTests.now, calendar: cal))
            XCTAssertEqual(one?.left, TVSchedule.leftAfterNext(eps, watched: w, source: id.source, now: TVPerfTests.now, calendar: cal))
        }
    }

    final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var docs: [TVDocument] = []
        var count: Int { lock.withLock { docs.count } }
        func add(_ d: TVDocument) { lock.withLock { docs.append(d) } }
    }

    func testTheLibraryIsSentToTheScreensOnlyWhenItChanges() async throws {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        let mirrors = MirrorStore(store: store)
        let library = TVLibrary(mirrors: mirrors, queue: SyncQueue(store: store),
                                activity: ActivityLog(directory: dir.appendingPathComponent("a")), metadata: nil,
                                uploads: dir.appendingPathComponent("u"))
        let doc = try TVDocument.decode(Data(TVDocumentTests.sample.utf8))
        try await library.replaceServer(doc, etag: "\"v1\"")
        let received = Received()
        let stream = await library.changes()
        let reader = Task { for await d in stream { received.add(d) } }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(received.count, 1, "the current document on subscribing")

        // A sync with nothing new: refresh, the same file again, refresh.
        await library.refresh()
        try await library.replaceServer(doc, etag: "\"v1\"")
        await library.refresh()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(received.count, 1, "nothing changed: nothing sent, nothing redrawn")
        let savedAt = await mirrors.savedAt(service: .tvfrog, collection: "library")
        let hasCopy = await library.hasServerCopy()
        XCTAssertTrue(hasCopy)

        // A real change is sent once.
        let show = doc.shows["4"]!
        try await library.setFollowed(show, !doc.isFollowed(show.id))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(received.count, 2)
        reader.cancel()

        // The same file was not written again.
        try await library.replaceServer(doc, etag: "\"v1\"")
        let after = await mirrors.savedAt(service: .tvfrog, collection: "library")
        XCTAssertEqual(savedAt, after)
    }

    func testServerCopyIsKnownAfterARestartWithoutAsking() async throws {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        func make() -> TVLibrary {
            TVLibrary(mirrors: MirrorStore(store: store), queue: SyncQueue(store: store),
                      activity: ActivityLog(directory: dir.appendingPathComponent("a")), metadata: nil,
                      uploads: dir.appendingPathComponent("u"))
        }
        let first = make()
        let hadCopyBefore = await first.hasServerCopy()
        XCTAssertFalse(hadCopyBefore)
        try await first.replaceServer(try TVDocument.decode(Data(TVDocumentTests.sample.utf8)), etag: nil)
        let hasCopy = await first.hasServerCopy()
        XCTAssertTrue(hasCopy)
        let reopened = await make().hasServerCopy()
        XCTAssertTrue(reopened)
    }

    func testMirrorDatedReadAndConcurrentReads() async throws {
        let dir = try makeTempDir(self)
        let mirrors = MirrorStore(store: JSONFileStore(directory: dir))
        let none = await mirrors.loadDated([Int].self, service: .tvfrog, collection: "x")
        XCTAssertNil(none)
        try await mirrors.save([1, 2, 3], service: .tvfrog, collection: "x")
        let dated = await mirrors.loadDated([Int].self, service: .tvfrog, collection: "x")
        XCTAssertEqual(dated?.items, [1, 2, 3])
        let stamp = await mirrors.savedAt(service: .tvfrog, collection: "x")
        XCTAssertEqual(dated?.savedAt, stamp)
        let counts = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<20 { group.addTask { await mirrors.load([Int].self, service: .tvfrog, collection: "x").count } }
            var out: [Int] = []
            for await c in group { out.append(c) }
            return out
        }
        XCTAssertEqual(counts, Array(repeating: 3, count: 20))
    }

    func testStaleEpisodeListsAreOnlyTheMissingOrOldOnes() async throws {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        let clock = LockedDate(TVPerfTests.now)
        let library = TVLibrary(mirrors: MirrorStore(store: store), queue: SyncQueue(store: store),
                                activity: ActivityLog(directory: dir.appendingPathComponent("a")), metadata: nil,
                                uploads: dir.appendingPathComponent("u"), now: { clock.value })
        try await library.replaceServer(try TVDocument.decode(Data(TVDocumentTests.sample.utf8)), etag: nil)
        await library.storeEpisodes([Episode(season: 1, number: 1)], for: .number(4))
        var stale = await library.staleEpisodeLists([.number(4), .string("al-1111")])
        XCTAssertEqual(stale, [.string("al-1111")])
        clock.value = TVPerfTests.now.addingTimeInterval(15 * 86400)
        stale = await library.staleEpisodeLists([.number(4)])
        XCTAssertEqual(stale, [.number(4)])
    }
}

final class LockedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ d: Date) { date = d }
    var value: Date {
        get { lock.withLock { date } }
        set { lock.withLock { date = newValue } }
    }
}
