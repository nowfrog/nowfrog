import Foundation
import XCTest
@testable import NowfrogCore

final class RSSStoreTests: XCTestCase {
    private func feedXML(_ items: [(id: String, title: String)], title: String = "Frog Feed") -> String {
        let body = items.map { "<item><guid>\($0.id)</guid><title>\($0.title)</title><link>https://f.example/\($0.id)</link><description>&lt;p&gt;About \($0.title)&lt;/p&gt;</description><pubDate>Tue, 08 Dec 2026 10:00:00 +0000</pubDate></item>" }
        return "<rss version=\"2.0\"><channel><title>\(title)</title><link>https://f.example/</link>\(body.joined())</channel></rss>"
    }

    /// A transport serving a mutable map of URL → (status, body, headers).
    final class Web: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var pages: [String: HTTPResponse] = [:]
        private(set) var seen: [HTTPRequest] = []
        func set(_ url: String, _ body: String, status: Int = 200, headers: [String: String] = [:]) {
            lock.withLock { pages[url] = HTTPResponse(status: status, headers: headers, body: Data(body.utf8)) }
        }
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            lock.withLock {
                seen.append(request)
                return pages[request.url.absoluteString] ?? HTTPResponse(status: 404, body: Data())
            }
        }
    }

    private struct Env {
        let docs: URL
        let cache: URL
        let web: Web
        let clock: TestClock
        let store: RSSStore
    }

    private func makeEnv() throws -> Env {
        let root = try makeTempDir(self)
        let docs = root.appendingPathComponent("Documents/RSS")
        let cache = root.appendingPathComponent("Support/rss")
        let web = Web()
        let clock = TestClock(Date(timeIntervalSince1970: 1_796_000_000))
        return Env(docs: docs, cache: cache, web: web, clock: clock,
                   store: RSSStore(directory: docs, cacheDirectory: cache, transport: web, now: clock.closure))
    }

    func testAddingAFeedFetchesItAndWritesTheOPML() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One"), ("2", "Two")]))
        let feed = try await e.store.addFeed(url: "https://f.example/rss", folder: "Frogs")
        XCTAssertEqual(feed.title, "Frog Feed")
        XCTAssertEqual(feed.folder, "Frogs")
        let opml = try String(contentsOf: e.docs.appendingPathComponent("feeds.opml"), encoding: .utf8)
        XCTAssertTrue(opml.contains("xmlUrl=\"https://f.example/rss\""), opml)
        let articles = await e.store.articles(.all)
        XCTAssertEqual(Set(articles.map(\.title)), ["One", "Two"])
        XCTAssertTrue(articles.allSatisfy { !$0.read })
        let unread = await e.store.unreadCount(.feed(feed.id))
        XCTAssertEqual(unread, 2)
        let log = try ActivityLog(directory: e.docs).read().events
        XCTAssertEqual(log.map(\.kind), [.created])
        XCTAssertEqual(log.first?.section, .rss)
        // Adding it again is refused.
        do {
            _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
            XCTFail("duplicate accepted")
        } catch {}
    }

    func testAddingAWebPageFindsItsFeed() async throws {
        let e = try makeEnv()
        e.web.set("https://blog.example/", "<html><head><link rel=\"alternate\" type=\"application/rss+xml\" href=\"/feed\"></head></html>")
        e.web.set("https://blog.example/feed", feedXML([("1", "One")], title: "Blog"))
        let feed = try await e.store.addFeed(url: "blog.example", folder: nil)
        XCTAssertEqual(feed.url, "https://blog.example/feed")
        XCTAssertEqual(feed.title, "Blog")
    }

    func testRefreshKeepsReadAndStarredAndAddsNewOnes() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One"), ("2", "Two")]), headers: ["ETag": "\"v1\""])
        let feed = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let listed = await e.store.articles(.all)
        let one = try XCTUnwrap(listed.first { $0.title == "One" })
        try await e.store.setRead([one.id], true)
        try await e.store.setStarred(one.id, true)

        e.web.set("https://f.example/rss", feedXML([("1", "One (edited)"), ("2", "Two"), ("3", "Three")]))
        let report = await e.store.refreshAll()
        XCTAssertEqual(report.newArticles, 1)
        XCTAssertTrue(report.failures.isEmpty)
        let all = await e.store.articles(.all)
        XCTAssertEqual(all.count, 3)
        let edited = try XCTUnwrap(all.first { $0.id == one.id })
        XCTAssertEqual(edited.title, "One (edited)")
        XCTAssertTrue(edited.read)
        XCTAssertTrue(edited.starred)
        let unread = await e.store.unreadCount(.all)
        XCTAssertEqual(unread, 2)
        let starred = await e.store.articles(.starred).map(\.id)
        XCTAssertEqual(starred, [one.id])
        XCTAssertEqual(e.web.seen.last?.headers["If-None-Match"], "\"v1\"")
        _ = feed
    }

    func testNotModifiedAndFailuresAreReportedPerFeed() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One")]))
        e.web.set("https://g.example/rss", feedXML([("1", "Uno")], title: "G"))
        _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let g = try await e.store.addFeed(url: "https://g.example/rss", folder: nil)
        e.web.set("https://f.example/rss", "", status: 304)
        e.web.set("https://g.example/rss", "oops", status: 500)
        let report = await e.store.refreshAll()
        XCTAssertEqual(report.newArticles, 0)
        XCTAssertEqual(report.failures.map(\.feedID), [g.id])
        let state = await e.store.feedState(g.id)
        XCTAssertNotNil(state?.lastError)
        let count = await e.store.articles(.all).count
        XCTAssertEqual(count, 2, "a failing feed keeps its articles")
    }

    func testStateSurvivesAReload() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One"), ("2", "Two")]))
        _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let listed = await e.store.articles(.all)
        let one = try XCTUnwrap(listed.first { $0.title == "One" })
        try await e.store.setRead([one.id], true)
        try await e.store.setStarred(one.id, true)

        let again = RSSStore(directory: e.docs, cacheDirectory: e.cache, transport: e.web, now: e.clock.closure)
        _ = await again.load()
        let reloaded = await again.articles(.all)
        XCTAssertEqual(reloaded.count, 2)
        XCTAssertEqual(reloaded.first { $0.id == one.id }?.read, true)

        // Starred articles are also kept in Documents, so a reinstall (empty cache) keeps them.
        try FileManager.default.removeItem(at: e.cache)
        let fresh = RSSStore(directory: e.docs, cacheDirectory: e.cache, transport: e.web, now: e.clock.closure)
        _ = await fresh.load()
        let kept = await fresh.articles(.starred).map(\.title)
        XCTAssertEqual(kept, ["One"])
        let subs = await fresh.subscriptions()
        XCTAssertEqual(subs.feeds.count, 1)
    }

    func testOldReadArticlesArePrunedButStarredAndCurrentOnesStay() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One"), ("2", "Two"), ("3", "Three")]))
        _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let all = await e.store.articles(.all)
        let one = try XCTUnwrap(all.first { $0.title == "One" })
        let two = try XCTUnwrap(all.first { $0.title == "Two" })
        try await e.store.setStarred(two.id, true)
        try await e.store.setRead(all.map(\.id), true)
        e.clock.now = e.clock.now.addingTimeInterval(90 * 86400)
        // The feed now only lists Three.
        e.web.set("https://f.example/rss", feedXML([("3", "Three")]))
        _ = await e.store.refreshAll()
        let left = Set(await e.store.articles(.all).map(\.title))
        XCTAssertEqual(left, ["Two", "Three"])
        _ = one
    }

    func testScopesAndMarkAllRead() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One")]))
        e.web.set("https://g.example/rss", feedXML([("1", "Uno")], title: "G"))
        let f = try await e.store.addFeed(url: "https://f.example/rss", folder: "A")
        _ = try await e.store.addFeed(url: "https://g.example/rss", folder: nil)
        let inFolder = await e.store.articles(.folder("A")).map(\.title)
        XCTAssertEqual(inFolder, ["One"])
        let today = await e.store.articles(.today).count
        XCTAssertEqual(today, 2, "articles first seen in the last 24 hours")
        try await e.store.markAllRead(.folder("A"))
        let unreadAll = await e.store.unreadCount(.all)
        XCTAssertEqual(unreadAll, 1)
        let unreadF = await e.store.unreadCount(.feed(f.id))
        XCTAssertEqual(unreadF, 0)
    }

    func testFoldersRenameMoveDeleteAndUnsubscribe() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One")]))
        let f = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        try await e.store.addFolder("News")
        try await e.store.moveFeed(f.id, to: "News")
        try await e.store.renameFolder("News", to: "Daily")
        var subs = await e.store.subscriptions()
        XCTAssertEqual(subs.folders, ["Daily"])
        XCTAssertEqual(subs.feeds.first?.folder, "Daily")
        try await e.store.renameFeed(f.id, to: "My Frog")
        try await e.store.deleteFolder("Daily")
        subs = await e.store.subscriptions()
        XCTAssertEqual(subs.folders, [])
        XCTAssertEqual(subs.feeds.first?.folder, nil, "feeds of a deleted folder move to the top level")
        XCTAssertEqual(subs.feeds.first?.title, "My Frog")
        try await e.store.unsubscribe(f.id)
        let left = await e.store.articles(.all).count
        XCTAssertEqual(left, 0)
        let kinds = try ActivityLog(directory: e.docs).read().events.map(\.kind)
        XCTAssertEqual(kinds, [.created, .deleted])
    }

    func testImportOPMLMergesWithoutDuplicates() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One")]))
        _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let opml = """
        <opml version="1.0"><body><outline text="F" xmlUrl="https://f.example/rss"/>
        <outline text="Sci"><outline text="N" xmlUrl="https://n.example/rss"/></outline></body></opml>
        """
        let result = try await e.store.importOPML(Data(opml.utf8))
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.skipped, 1)
        let subs = await e.store.subscriptions()
        XCTAssertEqual(subs.feeds.map(\.title), ["Frog Feed", "N"])
        XCTAssertEqual(subs.folders, ["Sci"])
    }

    func testOPMLImportIsLoggedAsAnImport() async throws {
        let e = try makeEnv()
        let opml = """
        <opml version="1.0"><body><outline text="F" xmlUrl="https://f.example/rss"/>
        <outline text="N" xmlUrl="https://n.example/rss"/></body></opml>
        """
        _ = try await e.store.importOPML(Data(opml.utf8))
        let events = try ActivityLog(directory: e.docs).read().events
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy { $0.origin == .import })
    }

    func testOpeningRecordsReadActivityAndSearchItems() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "Tadpoles")]))
        _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let listed = await e.store.articles(.all)
        let a = try XCTUnwrap(listed.first)
        try await e.store.opened(a.id)
        try await e.store.shared(a.id)
        let events = try ActivityLog(directory: e.docs).read().events
        XCTAssertEqual(events.map(\.kind), [.created, .read, .shared])
        XCTAssertEqual(events[1].title, "Tadpoles")
        let isRead = await e.store.article(a.id)?.read
        XCTAssertEqual(isRead, true)
        let items = await e.store.searchItems()
        let item = try XCTUnwrap(items.first { $0.title == "Tadpoles" })
        XCTAssertEqual(item.id, "rss:\(a.id)")
        XCTAssertEqual(item.section, .rss)
        XCTAssertEqual(item.subtitle, "Frog Feed")
        XCTAssertEqual(item.body, "About Tadpoles")
        XCTAssertTrue(items.contains { $0.id.hasPrefix("rss:feed:") && $0.title == "Frog Feed" })
    }

    func testSettingsFile() async throws {
        let e = try makeEnv()
        var s = await e.store.settings()
        XCTAssertFalse(s.markReadOnScroll)
        s.markReadOnScroll = true
        s.keepDays = 0
        try await e.store.saveSettings(s)
        let back = await e.store.settings()
        XCTAssertTrue(back.markReadOnScroll)
        XCTAssertEqual(back.keepDays, 7, "kept at least a week")
        XCTAssertTrue(fileExists(e.docs.appendingPathComponent("settings.json")))
    }

    // MARK: Worker

    func testWorkerCacheFillsInArticlesMissedWhileOffline() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One")]))
        _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let fetchedAt = ISODate.string(e.clock.now.addingTimeInterval(3600))
        let missed = feedXML([("1", "One"), ("0", "Missed")])
        let worker = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("PUT", "/rss/feeds"): return MockTransport.json(200, String(decoding: req.body ?? Data(), as: UTF8.self))
            case ("GET", "/rss/cache"):
                return MockTransport.json(200, #"[{"id":"2026-12-08/0123456789abcdef.xml","url":"https://f.example/rss","fetchedAt":"\#(fetchedAt)","size":10},{"id":"2026-12-08/fedcba9876543210.xml","url":"https://gone.example/rss","fetchedAt":"\#(fetchedAt)","size":10}]"#)
            case ("GET", "/rss/cache/2026-12-08/0123456789abcdef.xml"):
                return HTTPResponse(status: 200, body: Data(missed.utf8))
            default: return MockTransport.json(404, "{}")
            }
        }
        let api = APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: worker)
        let report = try await e.store.syncWorker(api)
        XCTAssertEqual(report.newArticles, 1)
        XCTAssertTrue(report.pushedFeeds)
        let put = worker.requests.first { $0.method == "PUT" }
        let sent = try JSONSerialization.jsonObject(with: XCTUnwrap(put?.body)) as? [String: [String]]
        XCTAssertEqual(sent, ["feeds": ["https://f.example/rss"]])
        XCTAssertFalse(worker.requests.contains { $0.url.path.contains("fedcba") }, "bodies of feeds not subscribed are skipped")
        let titles = Set(await e.store.articles(.all).map(\.title))
        XCTAssertEqual(titles, ["One", "Missed"])
        // The second time nothing is pushed again and the cache is asked only for newer bodies.
        let again = try await e.store.syncWorker(api)
        XCTAssertFalse(again.pushedFeeds)
        let lastCacheQuery = worker.requests.last { $0.url.path == "/rss/cache" }?.url.query ?? ""
        XCTAssertTrue(lastCacheQuery.hasPrefix("since="), lastCacheQuery)
    }

    func testWorkerInboxFeedsFromClaudeAreSubscribedAndAcknowledged() async throws {
        let e = try makeEnv()
        e.web.set("https://f.example/rss", feedXML([("1", "One")]))
        _ = try await e.store.addFeed(url: "https://f.example/rss", folder: nil)
        let worker = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/rss/inbox"):
                return MockTransport.json(200, #"{"feeds":[{"url":"https://new.example/feed","title":"New Blog","folder":"Tech","addedAt":"2026-12-10T10:00:00Z"},{"url":"https://f.example/rss","addedAt":"2026-12-10T10:00:00Z"},{"url":"notaurl","addedAt":"x"}]}"#)
            case ("POST", "/rss/inbox/ack"): return MockTransport.json(200, #"{"feeds":[]}"#)
            case ("PUT", "/rss/feeds"): return MockTransport.json(200, String(decoding: req.body ?? Data(), as: UTF8.self))
            case ("GET", "/rss/cache"): return MockTransport.json(200, "[]")
            default: return MockTransport.json(404, "{}")
            }
        }
        let api = APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: worker)
        _ = try await e.store.syncWorker(api)
        let feeds = await e.store.subscriptions().feeds
        XCTAssertEqual(feeds.map(\.url), ["https://f.example/rss", "https://new.example/feed"])
        XCTAssertEqual(feeds.last?.title, "New Blog")
        XCTAssertEqual(feeds.last?.folder, "Tech")
        let folders = await e.store.subscriptions().folders
        XCTAssertTrue(folders.contains("Tech"))
        let ack = try XCTUnwrap(worker.requests.first { $0.url.path == "/rss/inbox/ack" })
        let acked = try JSONSerialization.jsonObject(with: XCTUnwrap(ack.body)) as? [String: [String]]
        XCTAssertEqual(Set(acked?["urls"] ?? []), ["https://new.example/feed", "https://f.example/rss", "notaurl"])
        let put = try XCTUnwrap(worker.requests.first { $0.method == "PUT" })
        let sent = try JSONSerialization.jsonObject(with: XCTUnwrap(put.body)) as? [String: [String]]
        XCTAssertEqual(sent?["feeds"], ["https://f.example/rss", "https://new.example/feed"])
        let order = worker.requests.map(\.url.path)
        XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: "/rss/inbox")), try XCTUnwrap(order.firstIndex(of: "/rss/feeds")), "inbox merged before the list is pushed")
    }
}
