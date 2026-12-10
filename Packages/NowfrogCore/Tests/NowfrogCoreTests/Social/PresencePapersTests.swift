import Foundation
import XCTest
@testable import NowfrogCore

/// Presence papers: the Worker's `presence/papers` record, sorting, and Scopus measured on the phone.
final class PresencePapersTests: XCTestCase {
    private func paper(_ title: String, year: Int?, citations: Int?) -> PresencePaper {
        PresencePaper(title: title, year: year, citations: citations)
    }

    // MARK: Decoding what the Worker sends

    func testDecodesThePapersRecordSkippingUnknownPlatforms() throws {
        let json = """
        {"updatedAt":"2026-12-09T05:00:00.123Z","lists":[
          {"platform":"scholar","handle":"S1","takenAt":"2026-12-09T05:00:00.123Z","total":101,"complete":false,"papers":[
            {"title":"Urban heat islands","authors":"A Rossi, B Bianchi","venue":"Journal of Urban Studies 12 (3)","year":2021,"citations":31,
             "url":"https://scholar.google.com/citations?view_op=view_citation&user=S1"},
            {"title":"Notes"}]},
          {"platform":"mastodon","handle":"x","takenAt":"2026-12-09T05:00:00.000Z","total":1,"complete":true,"papers":[{"title":"x"}]},
          {"platform":"scopus","handle":"61032360100","takenAt":"2026-12-09T07:30:00.000Z","total":1,"complete":true,"papers":[
            {"title":"Planning","doi":"10.1000/xyz.1","year":2019,"citations":4}]}]}
        """
        let record = try JSONFileStore.makeDecoder().decode(PresencePapersRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.lists.map(\.platform), [.scholar, .scopus])
        let scholar = try XCTUnwrap(record.list(.scholar))
        XCTAssertEqual(scholar.total, 101)
        XCTAssertFalse(scholar.complete)
        XCTAssertEqual(scholar.papers.count, 2)
        XCTAssertEqual(scholar.papers[0].authors, "A Rossi, B Bianchi")
        XCTAssertNil(scholar.papers[1].year)
        XCTAssertEqual(record.list(.scopus)?.takenAt, ISODate.parse("2026-12-09T07:30:00.000Z"))
        // Round trip through the local cache file.
        let again = try JSONFileStore.makeDecoder().decode(PresencePapersRecord.self, from: JSONFileStore.makeEncoder().encode(record))
        XCTAssertEqual(again, record)
        // Before any run the Worker sends updatedAt null.
        let empty = try JSONFileStore.makeDecoder().decode(PresencePapersRecord.self, from: Data(#"{"updatedAt":null,"lists":[]}"#.utf8))
        XCTAssertNil(empty.updatedAt)
        XCTAssertTrue(empty.lists.isEmpty)
    }

    func testAPaperLinksToItsDOIFirst() {
        XCTAssertEqual(PresencePaper(title: "a", doi: "10.1000/x(y)1", url: "https://www.scopus.com/r").link?.absoluteString,
                       "https://doi.org/10.1000/x(y)1")
        XCTAssertEqual(PresencePaper(title: "a", url: "https://scholar.google.com/citations?x=1").link?.absoluteString,
                       "https://scholar.google.com/citations?x=1")
        XCTAssertNil(PresencePaper(title: "a", url: "javascript:alert(1)").link)
        XCTAssertNil(PresencePaper(title: "a").link)
    }

    // MARK: Sorting and counting

    func testSortsByYearOrCitationsWithMissingValuesLast() {
        let papers = [paper("old", year: 2015, citations: 90), paper("new", year: 2023, citations: 2), paper("nodate", year: nil, citations: 50),
                      paper("new2", year: 2023, citations: 10), paper("uncited", year: 2020, citations: nil)]
        XCTAssertEqual(PresencePapers.sorted(papers, by: .year).map(\.title), ["new2", "new", "uncited", "old", "nodate"])
        XCTAssertEqual(PresencePapers.sorted(papers, by: .citations).map(\.title), ["old", "nodate", "new2", "new", "uncited"])
        XCTAssertEqual(PresencePapers.sorted(papers, by: .title).map(\.title), ["new", "new2", "nodate", "old", "uncited"])
    }

    func testFiltersByTitleAuthorsOrVenue() {
        let papers = [PresencePaper(title: "Urban heat", authors: "A Rossi", venue: "Cities"),
                      PresencePaper(title: "Demography", authors: "B Bianchi", venue: "Population Studies")]
        XCTAssertEqual(PresencePapers.filtered(papers, query: "rossi").map(\.title), ["Urban heat"])
        XCTAssertEqual(PresencePapers.filtered(papers, query: " population ").map(\.title), ["Demography"])
        XCTAssertEqual(PresencePapers.filtered(papers, query: "").count, 2)
    }

    func testCountTextSaysWhenTheListIsCut() {
        let list = { (total: Int, complete: Bool) in
            PresencePaperList(platform: .scholar, handle: "S", takenAt: Date(), total: total, complete: complete, papers: [])
        }
        XCTAssertEqual(list(42, true).countText, "42")
        XCTAssertEqual(list(100, false).countText, "100+")
        XCTAssertEqual(list(1, true).summary, "1 paper")
        XCTAssertEqual(list(1234, true).summary, "1,234 papers")
    }

    func testAcademicPlatformsCountTheirPapers() {
        XCTAssertEqual(PresencePlatform.allCases.filter(\.isAcademic), [.scopus, .scholar])
        XCTAssertEqual(PresencePlatform.scholar.metric("publications")?.label, "Papers")
        XCTAssertEqual(PresencePlatform.scopus.metric("documents")?.label, "Papers")
        // The card shows the paper count right after the headline.
        XCTAssertEqual(PresencePlatform.scholar.metrics.prefix(2).map(\.key), ["citations", "publications"])
        XCTAssertEqual(PresencePlatform.scopus.metrics.prefix(2).map(\.key), ["citations", "documents"])
    }

    // MARK: Scopus on the phone

    static let authorJSON = """
    {"author-retrieval-response":[{"@status":"found","h-index":"5","coauthor-count":"21",
      "coredata":{"prism:url":"https://api.elsevier.com/content/author/author_id/61032360100","dc:identifier":"AUTHOR_ID:61032360100",
      "document-count":"12","cited-by-count":"80","citation-count":"95"}}]}
    """

    static func searchJSON(total: Int, start: Int, count: Int) -> String {
        let entries = (start..<min(start + count, total)).map { i in
            """
            {"dc:title":"Paper \(i)","dc:creator":"Rossi A.","author":[{"authname":"Rossi A."},{"authname":"Bianchi B."}],
             "prism:publicationName":"Journal \(i)","prism:coverDate":"20\(10 + i % 10)-05-01","citedby-count":"\(i)",
             "prism:doi":"10.1000/p\(i)","link":[{"@ref":"self","@href":"https://api.elsevier.com/x"},{"@ref":"scopus","@href":"https://www.scopus.com/record/\(i)"}]}
            """
        }
        return #"{"search-results":{"opensearch:totalResults":"\#(total)","entry":[\#(entries.joined(separator: ","))]}}"#
    }

    func testParsesTheElsevierAuthorMetrics() throws {
        let m = try ScopusParse.metrics(Data(Self.authorJSON.utf8))
        XCTAssertEqual(m, ["documents": 12, "citations": 95, "citedBy": 80, "hIndex": 5, "coauthors": 21])
        // The single-object shape and an error body.
        let single = Self.authorJSON.replacingOccurrences(of: #"[{"@status""#, with: #"{"@status""#).replacingOccurrences(of: "}}]}", with: "}}}")
        XCTAssertEqual(try ScopusParse.metrics(Data(single.utf8))["hIndex"], 5)
        XCTAssertThrowsError(try ScopusParse.metrics(Data(#"{"service-error":{"status":{"statusCode":"AUTHENTICATION_ERROR"}}}"#.utf8)))
    }

    func testParsesTheElsevierSearchResults() throws {
        let page = try ScopusParse.search(Data(Self.searchJSON(total: 2, start: 0, count: 25).utf8))
        XCTAssertEqual(page.total, 2)
        XCTAssertEqual(page.papers.count, 2)
        XCTAssertEqual(page.papers[1], PresencePaper(title: "Paper 1", authors: "Rossi A., Bianchi B.", venue: "Journal 1", year: 2011, citations: 1,
                                                     doi: "10.1000/p1", url: "https://www.scopus.com/record/1"))
        // STANDARD view: only the first author.
        let standard = #"{"search-results":{"opensearch:totalResults":"1","entry":[{"dc:title":"T","dc:creator":"Rossi A.","citedby-count":"0"}]}}"#
        XCTAssertEqual(try ScopusParse.search(Data(standard.utf8)).papers, [PresencePaper(title: "T", authors: "Rossi A.", citations: 0)])
        let empty = #"{"search-results":{"opensearch:totalResults":"0","entry":[{"@_fa":"true","error":"Result set was empty"}]}}"#
        XCTAssertEqual(try ScopusParse.search(Data(empty.utf8)).papers, [])
    }

    private func elsevier(_ handler: @escaping @Sendable (HTTPRequest) -> HTTPResponse) -> (ScopusPhoneClient, MockTransport) {
        let t = MockTransport(handler)
        return (ScopusPhoneClient(apiKey: "test-key", transport: t), t) // secrets-ok
    }

    func testReadsMetricsAndEveryPageOfPapersWithTheKeyHeader() async throws {
        let (client, transport) = elsevier { req in
            if req.url.path.hasPrefix("/content/author/") { return MockTransport.json(200, Self.authorJSON) }
            let start = Int(URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "start" }?.value ?? "0") ?? 0
            return MockTransport.json(200, Self.searchJSON(total: 30, start: start, count: 25))
        }
        let reading = try await client.read(handle: "https://www.scopus.com/authid/detail.uri?authorId=61032360100")
        XCTAssertEqual(reading.handle, "https://www.scopus.com/authid/detail.uri?authorId=61032360100")
        XCTAssertEqual(reading.metrics["citations"], 95)
        XCTAssertEqual(reading.papers?.total, 30)
        XCTAssertEqual(reading.papers?.complete, true)
        XCTAssertEqual(reading.papers?.papers.count, 30)
        let requests = transport.requests
        XCTAssertTrue(requests.allSatisfy { $0.headers["X-ELS-APIKey"] == "test-key" && $0.url.host == "api.elsevier.com" })
        XCTAssertEqual(requests[0].url.path, "/content/author/author_id/61032360100")
        let search = requests[1].url.query ?? ""
        XCTAssertTrue(search.contains("AU-ID(61032360100)"), search)
        XCTAssertTrue(search.contains("view=COMPLETE"), search)
        XCTAssertEqual(requests.count, 3, "author + two pages of 25")
    }

    func testFallsBackToTheStandardSearchViewWhenCompleteIsRefused() async throws {
        let (client, transport) = elsevier { req in
            if req.url.path.hasPrefix("/content/author/") { return MockTransport.json(200, Self.authorJSON) }
            if req.url.query?.contains("view=COMPLETE") == true { return MockTransport.json(403, "{}") }
            return MockTransport.json(200, Self.searchJSON(total: 3, start: 0, count: 200))
        }
        let reading = try await client.read(handle: "61032360100")
        XCTAssertEqual(reading.papers?.papers.count, 3)
        XCTAssertTrue(transport.requests.last?.url.query?.contains("view=STANDARD") == true)
    }

    func testKeepsTheMetricsWhenTheSearchFails() async throws {
        let (client, _) = elsevier { req in
            req.url.path.hasPrefix("/content/author/") ? MockTransport.json(200, Self.authorJSON) : MockTransport.json(500, "{}")
        }
        let reading = try await client.read(handle: "61032360100")
        XCTAssertEqual(reading.metrics["hIndex"], 5)
        XCTAssertNil(reading.papers)
    }

    func testARefusedKeyMeansTheUniversityNetworkIsNeeded() async throws {
        let (client, _) = elsevier { _ in MockTransport.json(401, #"{"service-error":{}}"#) }
        do {
            _ = try await client.read(handle: "61032360100")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScopusPhoneError, .networkGated)
        }
    }

    func testTheWorkerAndPhoneRefusalsAreRecognisedAsTheNetworkGate() {
        XCTAssertTrue(PresenceScopus.isAccessRefusal("HTTP 401: the Scopus key is refused from the server's address"))
        XCTAssertTrue(PresenceScopus.isAccessRefusal("HTTP 403"))
        XCTAssertFalse(PresenceScopus.isAccessRefusal("HTTP 500"))
        XCTAssertFalse(PresenceScopus.isAccessRefusal("SCOPUS_API_KEY is not set on the Worker"))
    }

    func testTheQuietScopusLineNamesTheLastGoodDay() {
        XCTAssertEqual(PresenceScopus.quietLine(lastGoodDay: "Dec 8, 2026"), "Scopus: connect to the UniMe network to update · last value from Dec 8, 2026")
        XCTAssertEqual(PresenceScopus.quietLine(lastGoodDay: nil), "Scopus: connect to the UniMe network to update")
    }

    func testThePostedReadingHasOnlyTheFieldsTheWorkerAccepts() throws {
        let reading = ScopusPhoneReading(handle: "61032360100", metrics: ["citations": 95, "hIndex": 5],
                                         papers: .init(total: 1, complete: true, papers: [PresencePaper(title: "T", year: 2021, citations: 3)]))
        let body = try JSONSerialization.jsonObject(with: JSONFileStore.makeEncoder().encode(reading)) as? [String: Any]
        XCTAssertEqual(Set(body?.keys ?? [:].keys), ["handle", "metrics", "papers"])
        let papers = body?["papers"] as? [String: Any]
        XCTAssertEqual(papers?["total"] as? Int, 1)
        XCTAssertEqual(((papers?["papers"] as? [[String: Any]])?.first?["year"]) as? Int, 2021)
        XCTAssertFalse(String(decoding: try JSONFileStore.makeEncoder().encode(reading), as: UTF8.self).contains("test-key"))
    }

    // MARK: Store

    private func workerClient(_ transport: MockTransport) -> PresenceClient {
        PresenceClient(api: APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: transport))
    }

    func testTakesTheWorkersScopusKeyOrNoneWhenItHasNone() async throws {
        let withKey = MockTransport { req in
            req.method == "GET" && req.url.path == "/presence/scopus-key" ? MockTransport.json(200, #"{"key":" test-key "}"#) : MockTransport.json(404, "{}")
        }
        let key = try await workerClient(withKey).scopusKey()
        XCTAssertEqual(key, "test-key")
        XCTAssertEqual(withKey.requests.first?.headers["Authorization"], "Bearer t")
        let without = MockTransport { _ in MockTransport.json(404, #"{"error":"SCOPUS_API_KEY is not set on the Worker"}"#) }
        let none = try await workerClient(without).scopusKey()
        XCTAssertNil(none)
        let empty = MockTransport { _ in MockTransport.json(200, #"{"key":""}"#) }
        let blank = try await workerClient(empty).scopusKey()
        XCTAssertNil(blank)
    }

    func testSyncsThePapersRecordAndKeepsItOffline() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        let transport = MockTransport { req in
            req.url.path == "/presence/papers"
                ? MockTransport.json(200, #"{"updatedAt":"2026-12-09T05:00:00.000Z","lists":[{"platform":"scholar","handle":"S","takenAt":"2026-12-09T05:00:00.000Z","total":1,"complete":true,"papers":[{"title":"P"}]}]}"#)
                : MockTransport.json(404, "{}")
        }
        try await store.syncPapers(workerClient(transport))
        let titles = await store.papers().list(.scholar)?.papers.map(\.title)
        XCTAssertEqual(titles, ["P"])
        XCTAssertTrue(fileExists(dir.appendingPathComponent("papers.json")))
        let reopened = await PresenceStore(directory: dir).papers()
        XCTAssertEqual(reopened.lists.count, 1)
    }

    func testPostsAPhoneReadingAndStoresTheDayAndItsPapers() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        let transport = MockTransport { req in
            if req.method == "POST" && req.url.path == "/presence/readings/scopus" {
                return MockTransport.json(200, #"{"date":"2026-12-09","takenAt":"2026-12-09T07:30:00.000Z","readings":[{"platform":"scopus","status":"ok","metrics":{"citations":95},"source":"phone"}]}"#)
            }
            return MockTransport.json(404, "{}")
        }
        let reading = ScopusPhoneReading(handle: "61032360100", metrics: ["citations": 95],
                                         papers: .init(total: 1, complete: true, papers: [PresencePaper(title: "T")]))
        try await store.postPhoneReading(reading, platform: .scopus, client: workerClient(transport), now: ISODate.parse("2026-12-09T07:30:00.000Z")!)
        let snaps = await store.snapshots()
        XCTAssertEqual(snaps.first?.reading(.scopus)?.metrics["citations"], 95)
        let list = await store.papers().list(.scopus)
        XCTAssertEqual(list?.handle, "61032360100")
        XCTAssertEqual(list?.papers.map(\.title), ["T"])
        // A Worker record without Scopus papers that is older than the phone's list keeps the phone's list.
        let older = MockTransport { _ in
            MockTransport.json(200, #"{"updatedAt":"2026-12-09T05:00:00.000Z","lists":[]}"#)
        }
        try await store.syncPapers(workerClient(older))
        let kept = await store.papers().list(.scopus)
        XCTAssertNotNil(kept)
    }

    // MARK: Long-press actions (also for papers without a link)

    func testCitationTextListsAuthorsYearTitleVenueAndDOI() {
        let full = PresencePaper(title: "Urban heat islands", authors: "A Rossi, B Bianchi", venue: "Urban Studies", year: 2021,
                                 doi: "10.1000/xyz.1")
        XCTAssertEqual(full.citationText, "A Rossi, B Bianchi (2021). Urban heat islands. Urban Studies. https://doi.org/10.1000/xyz.1")
        XCTAssertEqual(PresencePaper(title: "Notes", year: 2020).citationText, "(2020). Notes.")
        XCTAssertEqual(PresencePaper(title: "Notes").citationText, "Notes.")
    }

    func testDOISearchLooksUpTheTitleOnCrossrefEvenWithoutALink() throws {
        let p = PresencePaper(title: "Heat & cities: a 10% study?", authors: "A Rossi")
        XCTAssertNil(p.link)
        let url = try XCTUnwrap(p.doiSearchURL)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "search.crossref.org")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "q" }?.value, "Heat & cities: a 10% study?")
        XCTAssertNil(PresencePaper(title: "   ").doiSearchURL)
    }
}
