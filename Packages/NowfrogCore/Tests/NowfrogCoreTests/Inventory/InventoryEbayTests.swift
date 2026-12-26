import XCTest
@testable import NowfrogCore

final class InventoryEbayMatcherTests: XCTestCase {
    func l(_ id: String, _ title: String, _ price: Decimal, epid: String? = nil, cat: String? = "9355") -> PossessionEbayListing {
        PossessionEbayListing(id: id, title: title, price: price, epid: epid, categoryId: cat)
    }

    func testQuantilesMatchTheWorker() {
        let s: [Decimal] = [10, 20, 30, 40]
        XCTAssertEqual(PossessionEbayMatcher.quantile(s, 0.5), 25)
        XCTAssertEqual(PossessionEbayMatcher.quantile(s, 0.25), Decimal(string: "17.5"))
        XCTAssertEqual(PossessionEbayMatcher.quantile(s, 0.75), Decimal(string: "32.5"))
        XCTAssertEqual(PossessionEbayMatcher.stats([5])?.median, 5)
        XCTAssertNil(PossessionEbayMatcher.stats([]))
    }

    func testDefaultSelectionDropsOutliersAndJunk() {
        let listings = [
            l("1", "iPhone 13 128GB blu", 400), l("2", "Apple iPhone 13 128 GB", 420), l("3", "iPhone 13 128GB", 410),
            l("4", "Custodia per iPhone 13", 12), l("5", "iPhone 13 rotto non funzionante", 150),
            l("6", "iPhone 13 128GB come nuovo", 430), l("7", "iPhone 13 sigillato", 2000),
        ]
        let sel = PossessionEbayMatcher.defaultSelection(listings, query: "iPhone 13 128GB")
        XCTAssertEqual(sel, ["1", "2", "3", "6"])
        XCTAssertEqual(PossessionEbayMatcher.junk(in: "Smartphone NON FUNZIONANTE"), "non funzionante")
        XCTAssertNil(PossessionEbayMatcher.junk(in: "Custodia Peli 1120", query: "custodia peli"))
    }

    func testEstimateFromTheTickedSet() {
        let listings = [l("1", "a", 100), l("2", "b", 200), l("3", "c", 300), l("4", "d", 9999)]
        let e = PossessionEbayMatcher.estimate(listings, selected: ["1", "2", "3"], match: PossessionEbayMatch(query: "x"), at: Date())
        XCTAssertEqual(e?.median, 200)
        XCTAssertEqual(e?.p25, 150)
        XCTAssertEqual(e?.p75, 250)
        XCTAssertEqual(e?.count, 3)
        XCTAssertNil(PossessionEbayMatcher.estimate(listings, selected: [], match: PossessionEbayMatch(query: "x"), at: Date()))
    }

    func testLearnEpidCategoryExcludesAndRange() {
        let listings = [
            l("1", "Sony WH-1000XM4 cuffie nere", 180, epid: "E1", cat: "112529"),
            l("2", "Sony WH-1000XM4 Black", 200, epid: "E1", cat: "112529"),
            l("3", "Sony WH1000XM4 argento", 190, cat: "112529"),
            l("4", "Cuscinetti ricambio Sony XM4 earpads", 15, cat: "80077"),
            l("5", "Earpads cuscinetti WH-1000XM4", 12, cat: "80077"),
            l("6", "Sony WH-1000XM5", 300, epid: "E2", cat: "112529"),
        ]
        let m = PossessionEbayMatcher.learn(listings, selected: ["1", "2", "3"], query: "Sony WH-1000XM4", condition: .used)
        XCTAssertEqual(m.epid, "E1")
        XCTAssertEqual(m.categoryId, "112529")
        XCTAssertEqual(Set(m.exclude), ["cuscinetti", "earpads"])
        XCTAssertEqual(m.condition, .used)
        XCTAssertEqual(m.minPrice, 57)
        XCTAssertEqual(m.maxPrice, 570)
        // One epid among three ticked is not "most".
        let few = PossessionEbayMatcher.learn(listings, selected: ["1", "3", "6"], query: "Sony", condition: .any)
        XCTAssertNil(few.epid)
    }

    func testPassesAppliesTheSavedMatch() {
        let m = PossessionEbayMatch(query: "q", categoryId: "1", exclude: ["cover", "box only"], minPrice: 50, maxPrice: 500)
        XCTAssertTrue(PossessionEbayMatcher.passes(l("a", "Nice camera", 100, cat: "1"), m))
        XCTAssertFalse(PossessionEbayMatcher.passes(l("b", "Camera COVER", 100, cat: "1"), m))
        XCTAssertFalse(PossessionEbayMatcher.passes(l("c", "Camera box only", 100, cat: "1"), m))
        XCTAssertFalse(PossessionEbayMatcher.passes(l("d", "Camera", 100, cat: "2"), m))
        XCTAssertFalse(PossessionEbayMatcher.passes(l("e", "Camera", 20, cat: "1"), m))
        XCTAssertFalse(PossessionEbayMatcher.passes(l("f", "Camera", 900, cat: "1"), m))
    }
}

final class InventoryEbayWatchTests: XCTestCase {
    let id = UUID()

    func tracked(reference: Decimal = 100, notify: Bool = true, checked: Date = at(2026, 12, 1)) -> PossessionFile {
        var f = PossessionFile()
        let e = PossessionEbayEstimate(median: reference, p25: reference, p75: reference, count: 10, currency: "EUR", query: "q", at: checked)
        f.items = [PossessionItem(id: id, name: "Camera", currentValue: .accepted(e, at: checked),
                                  ebayTracking: PossessionEbayTracking(match: PossessionEbayMatch(query: "q"), notifyRises: notify,
                                                                       riseReference: reference, checkedAt: checked),
                                  createdAt: checked)]
        return f
    }

    func result(_ median: Decimal?, count: Int = 10, _ day: Int) -> PossessionEbayWatchResult {
        PossessionEbayWatchResult(id: id, median: median, count: count, currency: "EUR", checkedAt: at(2026, 12, day))
    }

    func testThresholdIsStrictlyOverFiftyPercent() {
        XCTAssertFalse(PossessionEbayRises.isBigRise(150, over: 100))
        XCTAssertTrue(PossessionEbayRises.isBigRise(Decimal(string: "150.1")!, over: 100))
        XCTAssertFalse(PossessionEbayRises.isBigRise(500, over: 0))
    }

    func testApplyUpdatesValueAndHistory() {
        var f = tracked()
        XCTAssertTrue(f.apply([result(120, 8)]).isEmpty)
        let i = f.item(id)!
        XCTAssertEqual(i.currentValue?.amount, 120)
        XCTAssertEqual(i.currentValue?.source, .ebay)
        XCTAssertEqual(i.currentValue?.at, at(2026, 12, 8))
        XCTAssertEqual(i.ebayTracking?.history.map(\.value), [120])
        // The same result again changes nothing.
        let before = f
        _ = f.apply([result(120, 8)])
        XCTAssertEqual(f, before)
    }

    func testTooFewListingsKeepTheValue() {
        var f = tracked()
        _ = f.apply([result(999, count: 2, 8)])
        XCTAssertEqual(f.item(id)?.currentValue?.amount, 100)
        XCTAssertEqual(f.item(id)?.ebayTracking?.notEnoughListings, true)
        XCTAssertEqual(f.item(id)?.ebayTracking?.checkedAt, at(2026, 12, 8))
        _ = f.apply([result(110, 15)])
        XCTAssertEqual(f.item(id)?.ebayTracking?.notEnoughListings, false)
    }

    func testRisesNotifyOncePerStep() {
        var f = tracked(reference: 100)
        XCTAssertTrue(f.apply([result(150, 8)]).isEmpty)              // exactly +50%
        let a = f.apply([result(Decimal(string: "150.1")!, 15)])
        XCTAssertEqual(a, [PossessionRiseAlert(itemId: id, name: "Camera")])
        XCTAssertEqual(a.first?.text, "Camera: eBay price up over 50%")
        XCTAssertTrue(f.apply([result(200, 22)]).isEmpty)              // same rise, no repeat
        XCTAssertTrue(f.apply([result(225, 29)]).isEmpty)              // +49.9% of 150.1
        XCTAssertEqual(f.apply([PossessionEbayWatchResult(id: id, median: 226, count: 9, checkedAt: at(2027, 1, 5))]).count, 1)
        XCTAssertEqual(f.item(id)?.ebayTracking?.riseReference, 226)
    }

    func testSwitchesSilenceRises() {
        var f = tracked(reference: 100, notify: false)
        XCTAssertTrue(f.apply([result(300, 8)]).isEmpty)
        var g = tracked(reference: 100)
        g.notifyEbayRises = false
        XCTAssertTrue(g.apply([result(300, 8)]).isEmpty)
        XCTAssertEqual(g.item(id)?.currentValue?.amount, 300)
    }

    func testOlderResultsAndUntrackedItemsIgnored() {
        var f = tracked(checked: at(2026, 12, 10))
        _ = f.apply([result(300, 3)])
        XCTAssertEqual(f.item(id)?.currentValue?.amount, 100)
        f.items[0].ebayTracking = nil
        _ = f.apply([result(300, 20)])
        XCTAssertEqual(f.item(id)?.currentValue?.amount, 100)
    }
}

final class InventoryEbayClientTests: XCTestCase {
    func client(_ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) -> (PossessionEbayClient, MockTransport) {
        let t = MockTransport(handler)
        let api = APIClient(baseURL: URL(string: "https://w.example/")!, auth: .bearer("tok"), transport: t)
        return (PossessionEbayClient(api: api), t)
    }

    func testSearchSendsOnlyTheMatch() async throws {
        let (c, t) = client { _ in
            MockTransport.json(200, #"{"listings":[{"id":"v1|1|0","title":"Fender Stratocaster","price":650.5,"currency":"EUR","epid":"123","categoryId":"33034","image":"https://i.ebayimg.com/x.jpg"}]}"#)
        }
        let r = try await c.search(PossessionEbayMatch(query: "  Fender   Stratocaster ", categoryId: "33034", exclude: ["case"], condition: .used))
        guard case .listings(let list) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(list.first?.price, Decimal(string: "650.5"))
        XCTAssertEqual(list.first?.epid, "123")
        let req = t.requests[0]
        XCTAssertEqual(req.headers["Authorization"], "Bearer tok")
        XCTAssertEqual(req.url.path, "/inventory/ebay-search")
        let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(Set(items.map(\.name)), ["q", "categoryId", "condition", "marketplace"])
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "Fender Stratocaster")
    }

    func testNotConfigured() async throws {
        let (c, _) = client { _ in MockTransport.json(503, #"{"error":"not_configured"}"#) }
        let r = try await c.search(PossessionEbayMatch(query: "x"))
        XCTAssertEqual(r, .notConfigured)
        let (c2, _) = client { _ in MockTransport.json(503, #"{"error":"busy"}"#) }
        do {
            _ = try await c2.search(PossessionEbayMatch(query: "x"))
            XCTFail("503 without not_configured is a failure with its reason")
        } catch {
            XCTAssertEqual(error as? PossessionEbayFailure, PossessionEbayFailure("busy (HTTP 503).", status: 503))
        }
    }

    func testEmptyQueryRefused() async {
        let (c, t) = client { _ in MockTransport.json(200, "{}") }
        do {
            _ = try await c.search(PossessionEbayMatch(query: "   "))
            XCTFail("empty query")
        } catch {}
        XCTAssertTrue(t.requests.isEmpty)
    }

    func testWatchPutAndResults() async throws {
        let id = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        let (c, t) = client { req in
            if req.method == "PUT" { return MockTransport.json(200, #"{"ok":true,"count":1}"#) }
            return MockTransport.json(200, #"{"results":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","median":120,"p25":100,"p75":140,"count":9,"currency":"EUR","checkedAt":"2026-12-28T04:00:00Z"}]}"#)
        }
        try await c.putWatch([PossessionEbayWatch(id: id, PossessionEbayMatch(query: "Leica M6", exclude: ["strap"], condition: .used))])
        let body = try JSONSerialization.jsonObject(with: t.requests[0].body!) as! [[String: Any]]
        XCTAssertEqual(Set(body[0].keys), ["id", "q", "exclude", "condition", "marketplace"])
        let results = try await c.results()
        XCTAssertEqual(results.first?.median, 120)
        XCTAssertEqual(results.first?.checkedAt, at(2026, 12, 28, 5))
    }
}
