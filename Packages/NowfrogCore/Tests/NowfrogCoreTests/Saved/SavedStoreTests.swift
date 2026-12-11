import XCTest
@testable import NowfrogCore

final class SavedStoreTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_765_360_800) // 2025-12-10 10:00 UTC

    func testNewIdsAreSortableAndReadable() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let id = SavedItem.makeID(at: t0, calendar: cal, random: "a1b2")
        XCTAssertEqual(id, "20251210-100000-a1b2")
        XCTAssertTrue(SavedItem.isValidID(id))
        XCTAssertFalse(SavedItem.isValidID("../etc"))
        XCTAssertFalse(SavedItem.isValidID(""))
    }

    func testRoundTripKeepsEverything() async throws {
        let dir = try makeTempDir(self)
        let store = SavedStore(directory: dir)
        var item = SavedItem(id: "20251210-100000-a1b2", url: "https://example.com/a", kind: .article, title: "A title",
                             savedAt: t0)
        item.author = "Ada"
        item.site = "Example"
        item.publishedAt = t0.addingTimeInterval(-86_400)
        item.excerpt = "Short"
        item.tags = ["swift", "ios"]
        item.isFavorite = true
        item.state = .ready
        item.files = [SavedFile(path: "reader.html", role: .reader, mime: "text/html", bytes: 120),
                      SavedFile(path: "images/1.jpg", role: .image, mime: "image/jpeg", bytes: 5000)]
        item.origin = .claude
        try await store.upsert(item)

        let again = SavedStore(directory: dir)
        let loaded = try await again.load()
        XCTAssertEqual(loaded, [item])
        XCTAssertTrue(fileExists(dir.appendingPathComponent("20251210-100000-a1b2/item.json")))
    }

    func testUpdateMergesConcurrentChanges() async throws {
        let store = SavedStore(directory: try makeTempDir(self))
        let item = SavedItem(id: "20251210-100000-a1b2", url: "https://example.com/a", kind: .article, title: "A", savedAt: t0)
        try await store.upsert(item)
        // the archiver sets the state while the list marks it read
        async let a: SavedItem? = store.update(item.id) { $0.state = .ready }
        async let b: SavedItem? = store.update(item.id) { $0.isRead = true }
        _ = try await (a, b)
        let now = await store.item(item.id)
        XCTAssertEqual(now?.state, .ready)
        XCTAssertEqual(now?.isRead, true)
        let missing = try await store.update("20990101-000000-zzzz") { $0.isRead = true }
        XCTAssertNil(missing)
    }

    func testFilesLiveInTheItemFolderAndDeleteRemovesThem() async throws {
        let dir = try makeTempDir(self)
        let store = SavedStore(directory: dir)
        let item = SavedItem(id: "20251210-100000-a1b2", url: nil, kind: .pdf, title: "Doc", savedAt: t0)
        try await store.upsert(item)
        let file = try await store.write(Data("pdf".utf8), name: "doc.pdf", for: item.id)
        XCTAssertEqual(file.path, dir.appendingPathComponent("20251210-100000-a1b2/doc.pdf").path)
        XCTAssertEqual(store.folder(for: item.id).lastPathComponent, item.id)
        let used = try await store.bytesUsed()
        XCTAssertEqual(used, 3 + (try Data(contentsOf: dir.appendingPathComponent("20251210-100000-a1b2/item.json")).count))
        try await store.delete(item.id)
        XCTAssertFalse(fileExists(dir.appendingPathComponent(item.id)))
        let left = try await store.load()
        XCTAssertTrue(left.isEmpty)
    }

    func testABrokenItemFileDoesNotHideTheOthers() async throws {
        let dir = try makeTempDir(self)
        let store = SavedStore(directory: dir)
        try await store.upsert(SavedItem(id: "20251210-100000-a1b2", url: nil, kind: .file, title: "Good", savedAt: t0))
        let bad = dir.appendingPathComponent("20251210-100001-zzzz", isDirectory: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: bad.appendingPathComponent("item.json"))
        // a folder without item.json (an unfinished save) is ignored too
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("20251210-100002-yyyy"), withIntermediateDirectories: true)
        let loaded = try await store.load()
        XCTAssertEqual(loaded.map(\.title), ["Good"])
    }

    func testFindsAnItemByItsAddress() async throws {
        let store = SavedStore(directory: try makeTempDir(self))
        try await store.upsert(SavedItem(id: "20251210-100000-a1b2", url: "https://example.com/a?utm_source=x", kind: .article, title: "A", savedAt: t0))
        let hit = await store.item(url: "https://example.com/a")
        XCTAssertEqual(hit?.id, "20251210-100000-a1b2")
        XCTAssertEqual(SavedItem.canonicalURL("https://Example.com/a/?utm_source=x&fbclid=1&id=3#top"), "https://example.com/a?id=3")
    }

    // MARK: List

    private func items() -> [SavedItem] {
        var a = SavedItem(id: "1", url: "https://example.com/swift", kind: .article, title: "Swift concurrency explained", savedAt: t0)
        a.author = "Ada Lovelace"
        a.tags = ["swift"]
        var b = SavedItem(id: "2", url: "https://youtu.be/aBcDeFgHiJk", kind: .youtube, title: "Città d'arte", savedAt: t0.addingTimeInterval(60))
        b.isRead = true
        b.isFavorite = true
        b.tags = ["travel", "italy"]
        var c = SavedItem(id: "3", url: "https://www.reddit.com/r/x/comments/1", kind: .reddit, title: "A post", savedAt: t0.addingTimeInterval(120))
        c.excerpt = "about Swift"
        let d = SavedItem(id: "4", url: nil, kind: .pdf, title: "Report", savedAt: t0.addingTimeInterval(30))
        return [a, b, c, d]
    }

    func testListIsNewestFirstAndFilters() {
        let all = items()
        XCTAssertEqual(SavedQuery().apply(all).map(\.id), ["3", "2", "4", "1"])
        XCTAssertEqual(SavedQuery(show: .unread).apply(all).map(\.id), ["3", "4", "1"])
        XCTAssertEqual(SavedQuery(show: .favorites).apply(all).map(\.id), ["2"])
        XCTAssertEqual(SavedQuery(group: .videos).apply(all).map(\.id), ["2"])
        XCTAssertEqual(SavedQuery(group: .social).apply(all).map(\.id), ["3"])
        XCTAssertEqual(SavedQuery(group: .files).apply(all).map(\.id), ["4"])
        XCTAssertEqual(SavedQuery(tag: "italy").apply(all).map(\.id), ["2"])
        XCTAssertEqual(SavedQuery.tags(in: all), ["italy", "swift", "travel"])
    }

    func testTextSearchCoversTitleAuthorTagsAndFullText() {
        let all = items()
        let text: [String: String] = ["4": "Quarterly numbers for the bakery"]
        XCTAssertEqual(SavedQuery(text: "swift").apply(all, text: { text[$0] }).map(\.id), ["3", "1"])
        XCTAssertEqual(SavedQuery(text: "citta").apply(all).map(\.id), ["2"], "accents folded")
        XCTAssertEqual(SavedQuery(text: "lovelace").apply(all).map(\.id), ["1"])
        XCTAssertEqual(SavedQuery(text: "bakery").apply(all, text: { text[$0] }).map(\.id), ["4"])
        XCTAssertEqual(SavedQuery(text: "ITALY").apply(all).map(\.id), ["2"])
        XCTAssertEqual(SavedQuery(text: "bakery numbers").apply(all, text: { text[$0] }).map(\.id), ["4"], "every word must match")
    }

    func testSearchIndexItemsOpenTheSavedItem() async throws {
        var a = items()[0]
        a.site = "Example"
        let entries = SavedSearch.items([a], text: { _ in "The full article body about actors and tasks" })
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].id, "saved:1")
        XCTAssertEqual(entries[0].section, .saved)
        XCTAssertEqual(entries[0].title, "Swift concurrency explained")
        XCTAssertEqual(entries[0].subtitle, "Ada Lovelace · Example")
        XCTAssertTrue(entries[0].body.contains("actors and tasks"))
        XCTAssertTrue(entries[0].body.contains("swift"), "tags are searchable")
        XCTAssertEqual(AssistantRoutes.route(searchID: entries[0].id), .saved("1"))

        let index = SearchIndex()
        await index.replace(section: .saved, items: entries)
        let hits = await index.search("actors")
        XCTAssertEqual(hits.first?.items.first?.id, "saved:1")
        // a very long text is cut so the index stays small
        let long = SavedSearch.items([a], text: { _ in String(repeating: "word ", count: 50_000) })
        XCTAssertLessThanOrEqual(long[0].body.count, SavedSearch.maxBodyCharacters + 200)
    }

    func testStorageSummary() {
        var a = items()[0]
        a.files = [SavedFile(path: "video.mp4", role: .video, mime: "video/mp4", bytes: 2_000_000),
                   SavedFile(path: "thumb.jpg", role: .thumbnail, mime: "image/jpeg", bytes: 50_000)]
        XCTAssertEqual(a.bytes, 2_050_000)
        XCTAssertEqual(a.file(.video)?.path, "video.mp4")
        XCTAssertEqual(a.files(.thumbnail).count, 1)
        XCTAssertTrue(a.hasMedia)
        XCTAssertFalse(items()[0].hasMedia)
    }
}
