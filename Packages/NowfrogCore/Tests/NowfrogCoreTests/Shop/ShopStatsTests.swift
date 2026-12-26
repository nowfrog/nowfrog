import XCTest
@testable import NowfrogCore

final class ShopStatsTests: XCTestCase {
    let catalog = ShopCatalog(ShopFixture.snapshot())
    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func testStockValueFollowsTheSurfaceRules() {
        // Felpa: max(15.00 active, 18.50 draft) × 1 = 18.50; perni: 7.90 × 3 lots = 23.70.
        // Out: Scarpe (no container), Giacca/Àncora (trash), Doppione (merged), the OD keyring (no stock).
        let v = ShopStats.stockValue(catalog)
        XCTAssertEqual(v.all, Decimal(string: "42.20"))
        XCTAssertEqual(v.forSale, Decimal(string: "42.20"))
        XCTAssertEqual(v.pricedItems, 2)
        XCTAssertEqual(v.forSaleItems, 2)
        XCTAssertEqual(v.unpricedItems, 0)
    }

    func testInventoryValuationForFinance() {
        let asOf = Date(timeIntervalSince1970: 1_800_000_000)
        let v = ShopStats.valuation(catalog, asOf: asOf)
        XCTAssertEqual(v.total, Decimal(string: "42.20"))
        XCTAssertEqual(v.currency, "EUR")
        XCTAssertEqual(v.asOf, asOf)
        XCTAssertEqual(v.byCategory, [InventoryCategoryValue(category: "LEGO", value: Decimal(string: "23.70")!, items: 1),
                                      InventoryCategoryValue(category: "Clothing", value: Decimal(string: "18.50")!, items: 1)])
        XCTAssertEqual(v.byCategory.reduce(0) { $0 + $1.value }, v.total)
    }

    func testUnpricedOwnedItemsAreCountedNotGuessed() {
        var s = ShopFixture.snapshot()
        s.items[3]?.containerId = 1     // Scarpe now in a box, no listing
        let v = ShopStats.stockValue(ShopCatalog(s))
        XCTAssertEqual(v.unpricedItems, 1)
        XCTAssertEqual(v.all, Decimal(string: "42.20"))
    }

    func testCategoriesFromTitles() {
        XCTAssertEqual(ShopStats.category(title: "Carte Pokemon rare"), "Pokémon cards")
        XCTAssertEqual(ShopStats.category(title: "Maglione lana"), "Clothing")
        XCTAssertEqual(ShopStats.category(title: "Tostapane"), "Other")
    }

    func testAgeingBandsAndUndated() {
        let now = ShopDate.parse("2026-12-08T00:00:00.000Z")!
        let (bands, undated, undatedValue) = ShopStats.ageing(catalog, now: now)
        XCTAssertEqual(bands.map(\.label), ["Under 30 days", "30–90 days", "90–180 days", "180–365 days", "Over a year"])
        XCTAssertEqual(bands[0].listings, 1)                         // Hoodie, 18 days
        XCTAssertEqual(bands[4].listings, 1)                         // Perni, since 2025-06
        XCTAssertEqual(bands[4].value, Decimal(string: "7.90"))
        // Giacca's listing is still `attivo` on the server, but Giacca was sold and waits in the trash: not stock.
        XCTAssertEqual(undated, 0)
        XCTAssertEqual(undatedValue, 0)
        XCTAssertEqual(ShopStats.toReduce(catalog).map(\.id), [12, 10])   // OD keyring excluded
    }

    func testSalesSummaryAndMonths() {
        let events = [
            ActivityEvent(section: .shop, kind: .sold, itemId: "1", title: "a", at: ShopDate.parse("2026-11-10T10:00:00Z")!, value: 10),
            ActivityEvent(section: .shop, kind: .sold, itemId: "2", title: "b", at: ShopDate.parse("2026-11-19T10:00:00Z")!, value: Decimal(string: "5.50")),
            ActivityEvent(section: .shop, kind: .sold, itemId: "3", title: "c", at: ShopDate.parse("2026-11-20T10:00:00Z")!, value: nil),
            ActivityEvent(section: .shop, kind: .created, itemId: "4", title: "d", at: ShopDate.parse("2026-10-20T10:00:00Z")!, value: nil),
            ActivityEvent(section: .counters, kind: .counted, itemId: "x", title: "x", at: ShopDate.parse("2026-11-20T10:00:00Z")!, value: 1),
        ]
        let now = ShopDate.parse("2026-11-29T12:00:00Z")!
        let period = DateInterval(start: ShopDate.parse("2026-10-30T12:00:00Z")!, end: now)
        let stock = ShopStats.StockValue(all: 100, forSale: 100, forSaleItems: 20, pricedItems: 20, unpricedItems: 0)
        let s = ShopStats.sales(events, in: period, stock: stock, now: now, calendar: utc)
        XCTAssertEqual(s.sales, 3)
        XCTAssertEqual(s.revenue, Decimal(string: "15.50"))
        XCTAssertEqual(s.pricedSales, 2)
        XCTAssertEqual(s.averagePrice, Decimal(string: "7.75"))
        XCTAssertEqual(s.coveredDays, 20)                  // 10 → 29 November
        XCTAssertEqual(s.depletionDaysByPieces, 133)       // 20 / (3/20)
        XCTAssertEqual(s.depletionDaysByValue, 129)        // 100 / (15.5/20)

        let months = ShopStats.months(events, months: 3, now: now, calendar: utc)
        XCTAssertEqual(months.count, 3)
        XCTAssertEqual(months.map(\.sold), [0, 0, 3])
        XCTAssertEqual(months.map(\.added), [0, 1, 0])
        XCTAssertEqual(months[2].revenue, Decimal(string: "15.50"))
    }

    func testRealizationAndPlatforms() {
        XCTAssertEqual(ShopStats.realization(catalog), Decimal(string: "0.875"))   // 35 / 40
        let p = ShopStats.platforms(catalog)
        XCTAssertEqual(p.first?.platform, .vinted)
        XCTAssertEqual(p.first?.listings, 2)    // Hoodie and Perni; not Giacca's listing (sold, in the trash)
    }

    /// The bug: an eBay listing whose item was marked sold stays `attivo` on the server (until Delete Forever) and was
    /// counted as active stock: in "to reduce", the ageing bands and the per-platform totals.
    func testSoldItemsEbayListingLeavesTheActiveFigures() {
        var s = ShopFixture.snapshot()
        s.items[8] = ShopItem(id: 8, title: "Lampada", containerId: 1, state: "venduto", trashedAt: "2026-12-01T08:00:00.000Z")
        s.listings[20] = ShopListing(id: 20, platform: "ebay", externalId: "286886253068", title: "Lampada vintage",
                                     price: 60, state: "attivo", origin: "api", seenAt: "2025-01-01T00:00:00.000Z")
        s.links.insert(ShopLink(itemId: 8, listingId: 20))
        let catalog = ShopCatalog(s)
        XCTAssertFalse(ShopStats.toReduce(catalog).contains { $0.id == 20 })
        XCTAssertFalse(ShopStats.platforms(catalog).contains { $0.platform == .ebay })
        let now = ShopDate.parse("2026-12-08T00:00:00.000Z")!
        XCTAssertEqual(ShopStats.ageing(catalog, now: now).bands[4].listings, 1)   // still only Perni
        XCTAssertEqual(ShopStats.stockValue(catalog).all, Decimal(string: "42.20"))
    }
}

final class ShopActivityTests: XCTestCase {
    func testFirstDownloadBackfillsCreatedSoldAndDiscarded() {
        let events = ShopActivity.events(old: nil, new: ShopFixture.snapshot())
        let kinds = Dictionary(grouping: events, by: \.kind).mapValues(\.count)
        XCTAssertEqual(kinds[.created], 1)          // only Felpa has a creation date
        XCTAssertEqual(kinds[.sold], 1)
        XCTAssertEqual(kinds[.discarded], 1)
        XCTAssertNil(kinds[.priceChanged])
        let sold = events.first { $0.kind == .sold }
        XCTAssertEqual(sold?.itemId, "4")
        XCTAssertEqual(sold?.value, 35)             // from its listing's final price
        XCTAssertEqual(sold?.at, ShopDate.parse("2026-11-02T08:00:00.000Z"))
        XCTAssertEqual(sold?.section, .shop)
    }

    func testSameFactSameIdSoNothingIsLoggedTwice() {
        let a = ShopActivity.events(old: nil, new: ShopFixture.snapshot()).map(\.id)
        let b = ShopActivity.events(old: nil, new: ShopFixture.snapshot()).map(\.id)
        XCTAssertEqual(a, b)
        XCTAssertEqual(Set(a).count, a.count)
    }

    func testPriceChangeAndResaleAreNewEvents() {
        let old = ShopFixture.snapshot()
        var new = old
        new.listings[12]?.price = Decimal(string: "6.90")
        new.listings[12]?.updatedAt = "2026-12-01T00:00:00.000Z"
        let events = ShopActivity.events(old: old, new: new).filter { $0.kind == .priceChanged }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.value, Decimal(string: "6.90"))
        XCTAssertEqual(events.first?.title, "Perni Technic")
        XCTAssertEqual(events.first?.itemId, "listing:12")

        // Restored and sold again later: a different sale.
        var resold = new
        resold.items[4]?.trashedAt = "2026-12-05T08:00:00.000Z"
        let first = ShopActivity.events(old: nil, new: new).first { $0.kind == .sold }!.id
        let second = ShopActivity.events(old: nil, new: resold).first { $0.kind == .sold }!.id
        XCTAssertNotEqual(first, second)
    }

    func testSaleAmountWithoutListingComesFromTheItem() {
        var s = ShopFixture.snapshot()
        s.items[3]?.state = "venduto"
        s.items[3]?.trashedAt = "2026-12-01T00:00:00.000Z"
        s.items[3]?.finalPrice = 20
        XCTAssertEqual(ShopActivity.saleAmount(s.items[3]!, in: s), 20)
    }
}
