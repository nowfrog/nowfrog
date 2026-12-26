import XCTest
@testable import NowfrogCore

/// Identical pieces as one item: `quantity` (default 1) multiplies counts and value.
final class WardrobeQuantityTests: XCTestCase {
    let cal = calendar()

    private func item(_ name: String, _ category: WardrobeCategory = .tops, price: Decimal? = nil, quantity: Int = 1,
                      colors: [String] = []) -> WardrobeItem {
        var i = WardrobeItem(name: name, category: category, createdAt: at(2024, 1, 1))
        i.price = price
        i.quantity = quantity
        i.colors = colors
        return i
    }

    // MARK: Files

    func testOldItemWithoutQuantityDecodesAsOnePiece() throws {
        let id = UUID()
        let old = Data(#"{"id":"\#(id.uuidString)","name":"Jeans","category":"bottoms","price":90}"#.utf8)
        let decoded = try JSONFileStore.makeDecoder().decode(WardrobeItem.self, from: old)
        XCTAssertEqual(decoded.quantity, 1)
        XCTAssertEqual(decoded.totalPrice, 90)
        XCTAssertEqual(WardrobeItem(name: "New").quantity, 1)
        XCTAssertEqual(WardrobeItemDraft().quantity, 1)
    }

    func testQuantityRoundTripsAndANonsenseOneReadsAsOne() throws {
        var socks = item("Socks", .underwear, quantity: 5)
        socks.price = 4
        let data = try JSONFileStore.makeEncoder().encode(socks)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"quantity\" : 5"))
        let back = try JSONFileStore.makeDecoder().decode(WardrobeItem.self, from: data)
        XCTAssertEqual(back, socks)
        XCTAssertEqual(WardrobeItemDraft(back).quantity, 5)

        let zero = Data(#"{"id":"\#(UUID().uuidString)","name":"x","quantity":0}"#.utf8)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(WardrobeItem.self, from: zero).quantity, 1)
    }

    func testStoreKeepsQuantityWithinRangeAndAcrossReloads() async throws {
        let dir = try makeTempDir(self)
        let store = WardrobeStore(directory: dir, now: TestClock(at(2026, 12, 26)).closure, calendar: cal)
        var d = WardrobeItemDraft()
        d.category = .underwear
        d.quantity = 5
        let socks = try await store.createItem(d, photo: nil)
        XCTAssertEqual(socks.quantity, 5)
        d.quantity = 0
        try await store.updateItem(socks.id, d)
        var now = await store.snapshot().item(socks.id)
        XCTAssertEqual(now?.quantity, 1, "at least one piece")
        d.quantity = 500
        try await store.updateItem(socks.id, d)
        now = await store.snapshot().item(socks.id)
        XCTAssertEqual(now?.quantity, WardrobeItem.quantityRange.upperBound)

        d.quantity = 3
        try await store.updateItem(socks.id, d)
        let reopened = WardrobeStore(directory: dir, calendar: cal)
        let reloaded = await reopened.snapshot().item(socks.id)
        XCTAssertEqual(reloaded?.quantity, 3)
    }

    // MARK: Totals

    func testValueIsPriceTimesQuantity() {
        let tees = item("T-shirt", price: Decimal(string: "12.50"), quantity: 4)
        XCTAssertEqual(tees.totalPrice, 50)
        XCTAssertNil(item("Gift", quantity: 3).totalPrice)

        var archived = item("Old", price: 100, quantity: 2)
        archived.archived = true
        let jeans = item("Jeans", .bottoms, price: 90)
        let gift = item("Gift", .accessories, quantity: 3)
        let t = PossessionValuation.wardrobe([tees, archived, jeans, gift], depreciates: false,
                                             today: EventDay(2026, 12, 26), calendar: cal)
        XCTAssertEqual(t.byCurrency, ["EUR": 140], "Finance's Wardrobe row: 4 × 12.50 + 90")
        XCTAssertEqual(t.counted, 5, "pieces with a price")
        XCTAssertEqual(t.unpriced, 3, "pieces without one")

        let rows = PossessionValuation.financeRows(PossessionFile(), physicalBooks: [], wardrobe: [tees],
                                                   today: EventDay(2026, 12, 26), calendar: cal)
        XCTAssertEqual(rows.first?.byCurrency, ["EUR": 50])
    }

    func testDepreciationAppliesToTheWholeQuantity() {
        var coats = item("Coat", .outerwear, price: 200, quantity: 2)
        coats.purchaseDate = EventDay(2025, 12, 26)
        let t = PossessionValuation.wardrobe([coats], depreciates: true, today: EventDay(2026, 12, 26), calendar: cal)
        XCTAssertEqual(t.byCurrency, ["EUR": 200], "two coats at 400, half after the first year")
    }

    func testSummaryCountsPieces() {
        var tees = item("T-shirt", price: 10, quantity: 5, colors: ["white"])
        tees.favorite = true
        let shirt = item("Shirt", price: 40, colors: ["blue"])
        var old = item("Old socks", .underwear, price: 2, quantity: 6)
        old.archived = true
        let s = WardrobeStats.summary(items: [tees, shirt, old])
        XCTAssertEqual(s.itemCount, 6)
        XCTAssertEqual(s.archivedCount, 6)
        XCTAssertEqual(s.favoriteCount, 5)
        XCTAssertEqual(s.totalValue, ["EUR": 90])
        XCTAssertEqual(s.byCategory.first?.count, 6)
        XCTAssertEqual(s.byColor.first?.color, "white")
        XCTAssertEqual(s.byColor.first?.count, 5)
    }

    // MARK: Claude

    func testClaudeCommandsSetQuantityAndLeaveItWhenAbsent() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(id)","category":"underwear","subcategory":"Socks","quantity":5}"#))
        var socks = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertEqual(socks.quantity, 5)
        await env.applied(command("wardrobe.item_update", #"{"itemId":"\#(id)","size":"42"}"#))
        socks = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertEqual(socks.quantity, 5, "an edit without a quantity keeps it")
        await env.applied(command("wardrobe.item_update", #"{"itemId":"\#(id)","quantity":2}"#))
        socks = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertEqual(socks.quantity, 2)
        let other = UUID()
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(other)","category":"tops"}"#))
        let tee = try unwrapped(await env.wardrobe.snapshot().item(other))
        XCTAssertEqual(tee.quantity, 1)
    }
}
