import XCTest
@testable import NowfrogCore

final class InventoryValuationTests: XCTestCase {
    let cal = calendar()
    let today = EventDay(2026, 12, 25)

    func item(_ price: Decimal?, category: String = "tech", bought: EventDay? = EventDay(2024, 12, 25)) -> PossessionItem {
        PossessionItem(name: "Laptop", category: category, purchasePrice: price, purchaseDate: bought, createdAt: at(2026, 1, 1))
    }

    func testPurchasePriceCountsAsEnteredByDefault() {
        let file = PossessionFile()
        let w = PossessionValuation.worth(item(1000), in: file, today: today, calendar: cal)
        XCTAssertEqual(w?.amount, 1000)
        XCTAssertEqual(w?.basis, .purchase)
        XCTAssertFalse(PossessionCategory.defaults.contains { $0.depreciates })
    }

    func testDepreciationOnlyWhenSwitchedOn() {
        var file = PossessionFile()
        var tech = file.category("tech")
        tech.depreciates = true
        try! file.updateCategory(tech)
        // Two years at 25%: 1000 × 0.75 × 0.75 = 562.50
        let w = PossessionValuation.worth(item(1000), in: file, today: today, calendar: cal)
        XCTAssertEqual(w?.basis, .depreciated)
        XCTAssertEqual(NSDecimalNumber(decimal: w!.amount).doubleValue, 562.5, accuracy: 0.6)
    }

    func testDepreciationFloorAndFirstYear() {
        XCTAssertEqual(PossessionValuation.depreciated(100, .init(annual: 0.25, floor: 0.10), years: 50), 10)
        // Clothing: half in the first year, then 20%: 100 → 50 → 40.
        XCTAssertEqual(PossessionValuation.depreciated(100, .clothing, years: 1), 50)
        XCTAssertEqual(PossessionValuation.depreciated(100, .clothing, years: 2), 40)
        XCTAssertEqual(PossessionValuation.depreciated(100, .clothing, years: 0), 100)
        XCTAssertEqual(PossessionValuation.depreciated(100, .none, years: 10), 100)
    }

    func testManualOrEbayWinsWhicheverWasSetLast() {
        let file = PossessionFile()
        var i = item(1000)
        i.currentValue = PossessionValue(amount: 700, currency: "EUR", source: .manual, at: at(2026, 6, 1))
        XCTAssertEqual(PossessionValuation.worth(i, in: file, today: today, calendar: cal)?.amount, 700)
        let e = PossessionEbayEstimate(median: 640, p25: 600, p75: 690, count: 12, currency: "EUR", query: "MacBook", at: at(2026, 12, 1))
        i.currentValue = .accepted(e, at: at(2026, 12, 1))
        let w = PossessionValuation.worth(i, in: file, today: today, calendar: cal)
        XCTAssertEqual(w?.amount, 640)
        XCTAssertEqual(w?.basis, .ebay)
        // An old estimate stays: nothing expires or refreshes on its own.
        XCTAssertEqual(PossessionValuation.worth(i, in: file, today: EventDay(2030, 1, 1), calendar: cal)?.amount, 640)
    }

    func testDraftKeepsAcceptedValueUnlessChanged() {
        var i = item(1000)
        let e = PossessionEbayEstimate(median: 640, p25: 600, p75: 690, count: 12, currency: "EUR", query: "q", at: at(2026, 12, 1))
        i.currentValue = .accepted(e, at: at(2026, 12, 1))
        var d = PossessionDraft(i)
        d.notes = "scratch on the lid"
        d.apply(to: &i, now: at(2026, 12, 20))
        XCTAssertEqual(i.currentValue?.source, .ebay)
        d.manualValue = 500
        d.apply(to: &i, now: at(2026, 12, 21))
        XCTAssertEqual(i.currentValue?.source, .manual)
        XCTAssertEqual(i.currentValue?.amount, 500)
        d.manualValue = nil
        d.apply(to: &i, now: at(2026, 12, 22))
        XCTAssertNil(i.currentValue)
    }

    func testNoPriceContributesNothing() {
        var file = PossessionFile()
        file.items = [item(nil), item(200)]
        let t = PossessionValuation.physical(file, books: [], today: today, calendar: cal)
        XCTAssertEqual(t.byCurrency, ["EUR": 200])
        XCTAssertEqual(t.counted, 1)
        XCTAssertEqual(t.unpriced, 1)
    }

    func testIncludeToggleAndExcludedBooks() throws {
        var file = PossessionFile()
        var off = item(300)
        off.includeInNetWorth = false
        file.items = [off, item(100)]
        var b1 = Book(id: "b1"); b1.format = "Paperback"; b1.setText("purchasePrice", "12,50")
        var b2 = Book(id: "b2"); b2.format = "Hardcover"; b2.setText("purchasePrice", "20")
        file.excludedBooks = ["b2"]
        let t = PossessionValuation.physical(file, books: [b1, b2], today: today, calendar: cal)
        XCTAssertEqual(t.byCurrency, ["EUR": Decimal(string: "112.5")!])
    }

    func testYearsByAnniversary() {
        XCTAssertEqual(PossessionValuation.years(from: EventDay(2025, 12, 25), to: EventDay(2026, 12, 25)), 1)
        XCTAssertEqual(PossessionValuation.years(from: EventDay(2024, 2, 29), to: EventDay(2025, 2, 28)), 1)
        XCTAssertEqual(PossessionValuation.years(from: EventDay(2026, 12, 25), to: EventDay(2026, 12, 1)), 0)
        XCTAssertEqual(PossessionValuation.years(from: EventDay(2024, 12, 25), to: EventDay(2026, 6, 25)), 1 + 182.0 / 365, accuracy: 0.0001)
    }

    func testWardrobeSkipsArchivedAndUsesPrices() {
        var a = WardrobeItem(name: "Coat", createdAt: at(2024, 1, 1)); a.price = 200
        var b = WardrobeItem(name: "Old", createdAt: at(2024, 1, 1)); b.price = 50; b.archived = true
        let c = WardrobeItem(name: "Gift", createdAt: at(2024, 1, 1))
        let t = PossessionValuation.wardrobe([a, b, c], depreciates: false, today: today, calendar: cal)
        XCTAssertEqual(t.byCurrency, ["EUR": 200])
        XCTAssertEqual(t.unpriced, 1)
        a.purchaseDate = EventDay(2025, 12, 25)
        let d = PossessionValuation.wardrobe([a], depreciates: true, today: today, calendar: cal)
        XCTAssertEqual(d.byCurrency, ["EUR": 100])
    }

    func testTotalsInEuros() {
        let rates = FinanceRates(day: "2026-12-24", perEUR: ["USD": 2], fetchedAt: at(2026, 12, 24))
        let t = PossessionTotals(byCurrency: ["EUR": 10, "USD": 20, "JPY": 1000], counted: 3, unpriced: 0)
        let r = t.eur(rates)
        XCTAssertEqual(r.total, 20)
        XCTAssertEqual(r.missing, ["JPY"])
    }

    func testPhysicalBooks() {
        var paper = Book(id: "p"); paper.format = "Paperback"
        var ebook = Book(id: "e"); ebook.format = "eBook"
        var tagged = Book(id: "t"); tagged.tags = ["physical"]
        var wish = Book(id: "w"); wish.format = "Hardcover"; wish.wishlist = true
        let listed = Book(id: "l")
        let lib = BookLibrary(books: [paper, ebook, tagged, wish, listed],
                              lists: [BookList(id: "x", name: "Physical", bookIds: ["l"], created: 0)])
        // A "Physical" list exists: it alone decides (a paperback moved out of it is no longer listed).
        XCTAssertEqual(PhysicalBooks.books(in: lib).map(\.id), ["l"])
        // No such list: format and tags decide; the wishlist never counts.
        let noList = BookLibrary(books: [paper, ebook, tagged, wish, listed], lists: [])
        XCTAssertEqual(PhysicalBooks.books(in: noList).map(\.id), ["p", "t"])
    }

    func testPriceParsing() {
        XCTAssertEqual(PhysicalBooks.parsePrice("12,50"), Decimal(string: "12.5"))
        XCTAssertEqual(PhysicalBooks.parsePrice("€ 12.50"), Decimal(string: "12.5"))
        XCTAssertEqual(PhysicalBooks.parsePrice("1.234,50"), Decimal(string: "1234.5"))
        XCTAssertEqual(PhysicalBooks.parsePrice("1,234.50"), Decimal(string: "1234.5"))
        XCTAssertEqual(PhysicalBooks.parsePrice("15"), 15)
        XCTAssertNil(PhysicalBooks.parsePrice(""))
        XCTAssertNil(PhysicalBooks.parsePrice("free"))
        XCTAssertNil(PhysicalBooks.parsePrice("0"))
        var b = Book(id: "x")
        b.setText("purchaseCurrency", "usd")
        XCTAssertEqual(PhysicalBooks.currency(b), "USD")
        XCTAssertEqual(PhysicalBooks.currency(Book(id: "y")), "EUR")
    }

    func testEbayQuery() {
        XCTAssertEqual(PossessionItem(name: "My guitar", brand: "Fender", model: "Stratocaster", createdAt: Date()).ebayQuery, "Fender Stratocaster")
        XCTAssertEqual(PossessionItem(name: "Kindle", brand: "Amazon", createdAt: Date()).ebayQuery, "Amazon Kindle")
        XCTAssertEqual(PossessionItem(name: "Sony headphones", brand: "Sony", createdAt: Date()).ebayQuery, "Sony headphones")
        XCTAssertEqual(PossessionItem(name: " Lamp ", createdAt: Date()).ebayQuery, "Lamp")
    }

    func testFinanceRows() {
        var file = PossessionFile()
        file.items = [item(100)]
        var coat = WardrobeItem(name: "Coat"); coat.price = 80
        let rows = PossessionValuation.financeRows(file, physicalBooks: [], wardrobe: [coat], today: today, calendar: cal)
        XCTAssertEqual(rows.map(\.id), [FinanceDerivedAsset.wardrobeID, FinanceDerivedAsset.physicalItemsID])
        XCTAssertEqual(rows.map { $0.eur(nil) }, [80, 100])
        XCTAssertTrue(PossessionValuation.financeRows(PossessionFile(), physicalBooks: [], wardrobe: [], today: today, calendar: cal).isEmpty)
    }
}
