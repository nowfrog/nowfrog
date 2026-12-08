import Foundation
import XCTest
@testable import NowfrogCore

/// Security review: feed content cannot smuggle non-web URLs, and oversized bodies are refused while streaming.
final class RSSSafetyTests: XCTestCase {
    // MARK: Byte limit (used by the app's URLSession transport while streaming)

    func testByteLimitRefusesAnOversizedAnnouncedLength() {
        XCTAssertThrowsError(try ByteLimit.checkAnnounced(11, max: 10)) { XCTAssertEqual($0 as? HTTPLimitError, .tooLarge(limit: 10)) }
        XCTAssertNoThrow(try ByteLimit.checkAnnounced(10, max: 10))
        XCTAssertNoThrow(try ByteLimit.checkAnnounced(-1, max: 10), "unknown length (-1) is checked while streaming")
        XCTAssertNoThrow(try ByteLimit.checkAnnounced(nil, max: 10))
    }

    func testByteLimitStopsAStreamWithoutLengthPastTheCap() throws {
        var limit = ByteLimit(max: 10)
        try limit.add(6)
        try limit.add(4)
        XCTAssertThrowsError(try limit.add(1)) { XCTAssertEqual($0 as? HTTPLimitError, .tooLarge(limit: 10)) }
    }

    // MARK: The store asks for (and enforces) the cap

    final class Capped: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var seen: [HTTPRequest] = []
        let response: HTTPResponse
        init(_ response: HTTPResponse) { self.response = response }
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            lock.withLock { seen.append(request) }
            // Behaves like the real transport: honours the limit it was given.
            if let max = request.maxBytes {
                try ByteLimit.checkAnnounced(response.headers["Content-Length"].flatMap { Int64($0) }, max: max)
                var limit = ByteLimit(max: max)
                try limit.add(response.body.count)
            }
            return response
        }
    }

    private func store(_ t: HTTPTransport) throws -> RSSStore {
        let root = try makeTempDir(self)
        return RSSStore(directory: root.appendingPathComponent("RSS"), cacheDirectory: root.appendingPathComponent("cache"), transport: t)
    }

    func testFeedRequestsCarryTheCapAndAnOversizedAnnouncedBodyIsRefused() async throws {
        let t = Capped(HTTPResponse(status: 200, headers: ["Content-Length": String(RSSStore.maxFeedBytes + 1)], body: Data("<rss/>".utf8)))
        let s = try store(t)
        do {
            _ = try await s.addFeed(url: "https://big.example/feed", folder: nil)
            XCTFail("accepted")
        } catch {
            XCTAssertTrue(String(describing: error).lowercased().contains("large"), String(describing: error))
        }
        XCTAssertEqual(t.seen.first?.maxBytes, RSSStore.maxFeedBytes)
    }

    func testAnOversizedBodyWithoutLengthIsRefused() async throws {
        let t = Capped(HTTPResponse(status: 200, body: Data(count: RSSStore.maxFeedBytes + 1)))
        let s = try store(t)
        do {
            _ = try await s.addFeed(url: "https://big.example/feed", folder: nil)
            XCTFail("accepted")
        } catch {
            XCTAssertTrue(String(describing: error).lowercased().contains("large"), String(describing: error))
        }
    }

    // MARK: Only web links survive

    func testNonWebLinksAndImagesAreDroppedAndRelativeOnesResolved() async throws {
        let xml = """
        <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/"><channel><title>T</title><link>javascript:alert(1)</link>
        <item><guid>1</guid><title>Bad</title><link>javascript:alert(1)</link><enclosure url="data:image/png;base64,AAAA" type="image/png"/></item>
        <item><guid>2</guid><title>File</title><link>file:///etc/passwd</link><media:thumbnail url="myapp://x"/></item>
        <item><guid>3</guid><title>Relative</title><link>/posts/3</link><media:thumbnail url="img/3.jpg"/></item>
        <item><guid>4</guid><title>Good</title><link>https://f.example/4</link><description>&lt;img src="javascript:x"&gt;&lt;img src="/ok.png"&gt;</description></item>
        </channel></rss>
        """
        let t = Capped(HTTPResponse(status: 200, body: Data(xml.utf8)))
        let s = try store(t)
        let feed = try await s.addFeed(url: "https://f.example/blog/feed.xml", folder: nil)
        XCTAssertNil(feed.homeURL, "a javascript: home page is dropped")
        let all = await s.articles(.all)
        let by = Dictionary(uniqueKeysWithValues: all.map { ($0.title, $0) })
        XCTAssertNil(by["Bad"]?.link)
        XCTAssertNil(by["Bad"]?.imageURL)
        XCTAssertNil(by["File"]?.link)
        XCTAssertNil(by["File"]?.imageURL)
        XCTAssertEqual(by["Relative"]?.link, "https://f.example/posts/3")
        XCTAssertEqual(by["Relative"]?.imageURL, "https://f.example/blog/img/3.jpg")
        XCTAssertEqual(by["Good"]?.imageURL, "https://f.example/ok.png")
        XCTAssertEqual(by["Good"]?.linkURL?.absoluteString, "https://f.example/4")
    }

    func testLinkURLRefusesNonWebSchemesEvenFromOldFiles() {
        var a = RSSArticle(id: "x", feedID: "f", externalID: "1", title: "t", link: "javascript:alert(1)", author: nil,
                           summaryHTML: nil, contentHTML: nil, imageURL: "data:x", published: nil, updated: nil,
                           firstSeen: Date(), read: false, starred: false)
        XCTAssertNil(a.linkURL)
        XCTAssertNil(a.imageLink)
        a.link = "https://ok.example/"
        XCTAssertEqual(a.linkURL?.absoluteString, "https://ok.example/")
    }

    func testOPMLImportSkipsNonWebFeedsAndHomePages() async throws {
        let s = try store(Capped(HTTPResponse(status: 404)))
        let opml = """
        <opml version="1.0"><body><outline text="Local" xmlUrl="file:///private/var/x.xml"/>
        <outline text="JS" xmlUrl="https://ok.example/rss" htmlUrl="javascript:alert(1)"/></body></opml>
        """
        let r = try await s.importOPML(Data(opml.utf8))
        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(r.skipped, 1)
        let subs = await s.subscriptions()
        XCTAssertEqual(subs.feeds.map(\.url), ["https://ok.example/rss"])
        XCTAssertNil(subs.feeds.first?.homeURL)
    }
}
