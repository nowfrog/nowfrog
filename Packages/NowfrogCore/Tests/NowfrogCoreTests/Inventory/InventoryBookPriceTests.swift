import XCTest
@testable import NowfrogCore

/// Physical books' prices: the purchase price is BookFrog's own field, the current value an Inventory-side record.
final class InventoryBookPriceTests: XCTestCase {
    let cal = calendar()
    let today = EventDay(2026, 12, 25)

    func book(_ id: String, price: String = "", currency: String = "") -> Book {
        var b = Book(id: id)
        b.title = "Il nome della rosa"
        b.authors = ["Umberto Eco"]
        b.format = "Paperback"
        if !price.isEmpty { b.setText("purchasePrice", price) }
        if !currency.isEmpty { b.setText("purchaseCurrency", currency) }
        return b
    }

    func testValuePrecedence() {
        let b = book("b1", price: "12,50")
        var file = PossessionFile()
        // No record: the purchase price.
        XCTAssertEqual(PossessionValuation.worth(b, in: file)?.amount, Decimal(string: "12.5"))
        XCTAssertEqual(PossessionValuation.worth(b, in: file)?.basis, .purchase)
        // A value typed by hand wins over the purchase price.
        file.bookRecords["b1"] = PossessionBookRecord(currentValue: PossessionValue(amount: 30, currency: "EUR", source: .manual, at: at(2026, 12, 1)))
        XCTAssertEqual(PossessionValuation.worth(b, in: file)?.amount, 30)
        XCTAssertEqual(PossessionValuation.worth(b, in: file)?.basis, .manual)
        // An accepted eBay value replaces it.
        let e = PossessionEbayEstimate(median: 18, p25: 15, p75: 22, count: 7, currency: "EUR", query: "9788845292613", at: at(2026, 12, 20))
        file.bookRecords["b1"] = PossessionBookRecord(currentValue: .accepted(e, at: at(2026, 12, 20)))
        XCTAssertEqual(PossessionValuation.worth(b, in: file)?.amount, 18)
        XCTAssertEqual(PossessionValuation.worth(b, in: file)?.basis, .ebay)
        // A book with neither has no price.
        XCTAssertNil(PossessionValuation.worth(book("b2"), in: PossessionFile()))
        // Only a value: it counts even without a purchase price.
        var only = PossessionFile()
        only.bookRecords["b2"] = PossessionBookRecord(currentValue: PossessionValue(amount: 9, currency: "EUR", source: .manual, at: at(2026, 12, 1)))
        XCTAssertEqual(PossessionValuation.worth(book("b2"), in: only)?.amount, 9)
    }

    func testPhysicalTotalAndFinanceRowIncludeBookValues() {
        var file = PossessionFile()
        file.items = [PossessionItem(name: "Lamp", purchasePrice: 100, createdAt: at(2026, 1, 1))]
        let b1 = book("b1", price: "10")
        let b2 = book("b2")
        let b3 = book("b3", price: "40")
        file.bookRecords["b1"] = PossessionBookRecord(currentValue: PossessionValue(amount: 25, currency: "EUR", source: .manual, at: at(2026, 12, 1)))
        file.bookRecords["b2"] = PossessionBookRecord(currentValue: PossessionValue(amount: 5, currency: "EUR", source: .manual, at: at(2026, 12, 1)))
        file.bookRecords["b3"] = PossessionBookRecord(currentValue: PossessionValue(amount: 99, currency: "EUR", source: .manual, at: at(2026, 12, 1)))
        file.excludedBooks = ["b3"]
        let t = PossessionValuation.physical(file, books: [b1, b2, b3], today: today, calendar: cal)
        // 100 + 25 (value, not the 10 paid) + 5 (value only); b3 is left out of net worth.
        XCTAssertEqual(t.byCurrency, ["EUR": 130])
        XCTAssertEqual(t.counted, 3)
        let rows = PossessionValuation.financeRows(file, physicalBooks: [b1, b2, b3], wardrobe: [], today: today, calendar: cal)
        XCTAssertEqual(rows.map(\.id), [FinanceDerivedAsset.physicalItemsID])
        XCTAssertEqual(rows.first?.eur(nil), 130)
        // The Inventory rows show the same values.
        let entries = PossessionQuery.entries(file, books: [b1, b2, b3], today: today, calendar: cal)
        XCTAssertEqual(entries.first { $0.book?.id == "b1" }?.worth?.amount, 25)
        XCTAssertEqual(entries.first { $0.book?.id == "b2" }?.worth?.basis, .manual)
    }

    func testStoreKeepsBookValuesInTheInventoryFile() async throws {
        let dir = try makeTempDir(self)
        let store = PossessionStore(directory: dir, now: { at(2026, 12, 25) })
        try await store.setBookValue("b1", 22, currency: "usd")
        var f = await PossessionStore(directory: dir).snapshot().file
        XCTAssertEqual(f.bookRecords["b1"]?.currentValue?.amount, 22)
        XCTAssertEqual(f.bookRecords["b1"]?.currentValue?.currency, "USD")
        XCTAssertEqual(f.bookRecords["b1"]?.currentValue?.source, .manual)
        let e = PossessionEbayEstimate(median: 14, p25: 12, p75: 16, count: 5, currency: "EUR", query: "x", at: at(2026, 12, 25))
        try await store.acceptBookEbay("b1", e)
        f = await store.snapshot().file
        XCTAssertEqual(f.bookRecords["b1"]?.currentValue?.source, .ebay)
        XCTAssertEqual(f.bookRecords["b1"]?.currentValue?.ebay?.count, 5)
        // Books never join the weekly eBay watch list (objects only).
        XCTAssertTrue(f.ebayWatchList.isEmpty)
        // Cleared: the record goes and the book is back to its purchase price.
        try await store.setBookValue("b1", nil)
        f = await PossessionStore(directory: dir).snapshot().file
        XCTAssertTrue(f.bookRecords.isEmpty)
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertTrue(raw.contains("\"bookRecords\""))
    }

    func testOlderFileWithoutBookRecordsDecodes() throws {
        let f = try JSONFileStore.makeDecoder().decode(PossessionFile.self, from: Data(#"{"items":[],"excludedBooks":["b1"]}"#.utf8))
        XCTAssertTrue(f.bookRecords.isEmpty)
        XCTAssertEqual(f.excludedBooks, ["b1"])
        XCTAssertTrue(f.bookRecord("b1").isEmpty)
    }

    func testPurchasePriceGoesToBookFrogsOwnFieldOnly() {
        let b = book("b1", price: "12,50")
        let edited = PhysicalBooks.withPurchasePrice(b, Decimal(string: "15.9")!, currency: "EUR")
        XCTAssertEqual(edited.diff(from: b), ["purchasePrice": .string("15.90")])
        XCTAssertEqual(PhysicalBooks.price(edited), Decimal(string: "15.9"))
        // Another currency is written too; clearing empties the price as the Books editor does.
        let usd = PhysicalBooks.withPurchasePrice(b, 20, currency: "usd")
        XCTAssertEqual(usd.diff(from: b), ["purchasePrice": .string("20.00"), "purchaseCurrency": .string("USD")])
        XCTAssertEqual(PhysicalBooks.withPurchasePrice(b, nil, currency: "EUR").diff(from: b), ["purchasePrice": .string("")])
        XCTAssertEqual(PhysicalBooks.format(1234.5), "1234.50")
        XCTAssertEqual(PhysicalBooks.parsePrice(PhysicalBooks.format(1234.5)), Decimal(string: "1234.5"))
    }

    func testISBNIsTheEbayBarcode() {
        XCTAssertEqual(PhysicalBooks.isbn13("978-88-452-9261-3"), "9788845292613")
        XCTAssertEqual(PhysicalBooks.isbn13("88-452-9261-1"), nil) // wrong check digit
        XCTAssertEqual(PhysicalBooks.isbn13("0-306-40615-2"), "9780306406157")
        XCTAssertEqual(PhysicalBooks.isbn13("080442957X"), "9780804429573")
        XCTAssertNil(PhysicalBooks.isbn13("9788845292614"))
        XCTAssertNil(PhysicalBooks.isbn13(""))
        var b = book("b1")
        b.isbn = "9780306406157"
        XCTAssertEqual(PhysicalBooks.gtin(b), "9780306406157")
        XCTAssertEqual(PhysicalBooks.ebayQuery(b), "Il nome della rosa Umberto Eco")
    }
}

final class InventoryEbayFailureTests: XCTestCase {
    func client(_ status: Int, _ body: String) -> PossessionEbayClient {
        let t = MockTransport { _ in MockTransport.json(status, body) }
        return PossessionEbayClient(api: APIClient(baseURL: URL(string: "https://w.example/")!, auth: .bearer("tok"), transport: t))
    }

    func failure(_ status: Int, _ body: String) async -> PossessionEbayFailure? {
        do {
            _ = try await client(status, body).search(PossessionEbayMatch(query: "iPhone 13"))
            return nil
        } catch {
            return error as? PossessionEbayFailure
        }
    }

    func testTheWorkersReasonIsShown() async {
        let f = await failure(502, #"{"error":"ebay_error","detail":"eBay refused the nowfrog keys (token HTTP 401: client authentication failed)."}"#)
        XCTAssertEqual(f?.status, 502)
        XCTAssertEqual(f?.localizedDescription,
                       "eBay didn't answer: eBay refused the nowfrog keys (token HTTP 401: client authentication failed). (HTTP 502).")
        // An older Worker without the detail: its error text.
        let old = await failure(502, #"{"error":"eBay is not answering"}"#)
        XCTAssertEqual(old?.reason, "eBay is not answering (HTTP 502).")
        let login = await failure(401, #"{"error":"Unauthorized"}"#)
        XCTAssertEqual(login?.status, 401)
        XCTAssertTrue(login?.reason.contains("Log in again") == true)
        let missing = await failure(404, #"{"error":"Not found"}"#)
        XCTAssertTrue(missing?.reason.contains("Deploy the latest Worker") == true)
        let busy = await failure(503, #"{"error":"busy"}"#)
        XCTAssertEqual(busy?.reason, "busy (HTTP 503).")
    }

    func testOtherErrorsInWords() {
        XCTAssertTrue(PossessionEbayFailure.from(APIError.offline).reason.contains("no connection"))
        XCTAssertTrue(PossessionEbayFailure.from(APIError.unauthorized).reason.contains("Log in again"))
        XCTAssertEqual(PossessionEbayFailure.from(PossessionError.invalid("Type what to search for.")).reason, "Type what to search for.")
        XCTAssertTrue(PossessionEbayFailure.notConfigured.localizedDescription.hasPrefix("eBay didn't answer: "))
    }
}
