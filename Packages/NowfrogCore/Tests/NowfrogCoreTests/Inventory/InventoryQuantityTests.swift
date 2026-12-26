import XCTest
@testable import NowfrogCore

/// An Inventory item stands for `quantity` identical objects: prices and values stay per piece, the worth and every
/// count multiply.
final class InventoryQuantityTests: XCTestCase {
    let cal = calendar()
    let today = EventDay(2026, 12, 25)

    func testOldFilesDecodeAsOnePiece() throws {
        let id = UUID()
        let json = #"{"version":1,"items":[{"id":"\#(id.uuidString)","name":"Chair","category":"furniture","purchasePrice":80,"currency":"EUR"}]}"#
        let file = try JSONFileStore.makeDecoder().decode(PossessionFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.item(id)?.quantity, 1)
        XCTAssertNil(file.item(id)?.barcode)
        XCTAssertEqual(file.item(id)?.totalPurchasePrice, 80)
        // Nonsense quantities read as one piece too; above the range they are capped.
        for (raw, want) in [("0", 1), ("-3", 1), ("\"two\"", 1), ("250", 99)] {
            let j = #"{"id":"\#(id.uuidString)","name":"Chair","quantity":\#(raw)}"#
            XCTAssertEqual(try JSONFileStore.makeDecoder().decode(PossessionItem.self, from: Data(j.utf8)).quantity, want, raw)
        }
    }

    func testQuantityAndBarcodeRoundTrip() throws {
        var f = PossessionFile()
        f.items = [PossessionItem(name: "Chair", purchasePrice: 80, quantity: 4, barcode: "8001234567890", createdAt: at(2026, 1, 1))]
        let back = try JSONFileStore.makeDecoder().decode(PossessionFile.self, from: try JSONFileStore.makeEncoder().encode(f))
        XCTAssertEqual(back, f)
        XCTAssertEqual(back.items[0].quantity, 4)
        XCTAssertEqual(back.items[0].barcode, "8001234567890")
    }

    func testDraftClampsTheQuantity() {
        var item = PossessionItem(name: "Chair", createdAt: at(2026, 1, 1))
        var d = PossessionDraft(item)
        XCTAssertEqual(d.quantity, 1)
        d.quantity = 0
        d.apply(to: &item, now: at(2026, 1, 2))
        XCTAssertEqual(item.quantity, 1)
        d.quantity = 500
        d.apply(to: &item, now: at(2026, 1, 2))
        XCTAssertEqual(item.quantity, 99)
        d.quantity = 4
        d.barcode = "  "
        d.apply(to: &item, now: at(2026, 1, 2))
        XCTAssertEqual(item.quantity, 4)
        XCTAssertNil(item.barcode)
    }

    func testWorthIsThePiecesValueTimesTheQuantity() {
        let file = PossessionFile()
        var chairs = PossessionItem(name: "Chair", category: "furniture", purchasePrice: 80, quantity: 4, createdAt: at(2026, 1, 1))
        XCTAssertEqual(PossessionValuation.worth(chairs, in: file, today: today, calendar: cal)?.amount, 320)
        XCTAssertEqual(PossessionValuation.unitWorth(chairs, in: file, today: today, calendar: cal)?.amount, 80)
        // A manual value is per piece.
        chairs.currentValue = PossessionValue(amount: 50, currency: "EUR", source: .manual, at: at(2026, 6, 1))
        XCTAssertEqual(PossessionValuation.worth(chairs, in: file, today: today, calendar: cal)?.amount, 200)
        XCTAssertEqual(PossessionValuation.worth(chairs, in: file, today: today, calendar: cal)?.basis, .manual)
        // An eBay match is the asking price of one: the value is the match times the quantity.
        let e = PossessionEbayEstimate(median: 65, p25: 60, p75: 70, count: 9, currency: "EUR", query: "chair", at: at(2026, 12, 1))
        chairs.currentValue = .accepted(e, at: at(2026, 12, 1))
        XCTAssertEqual(PossessionValuation.worth(chairs, in: file, today: today, calendar: cal)?.amount, 260)
        XCTAssertEqual(PossessionValuation.worth(chairs, in: file, today: today, calendar: cal)?.basis, .ebay)
    }

    func testDepreciationAppliesPerPieceThenMultiplies() throws {
        var file = PossessionFile()
        var tech = file.category("tech")
        tech.depreciates = true
        try file.updateCategory(tech)
        let one = PossessionItem(name: "Monitor", category: "tech", purchasePrice: 1000, purchaseDate: EventDay(2024, 12, 25),
                                 createdAt: at(2024, 12, 25))
        var two = one
        two.quantity = 2
        let w1 = try XCTUnwrap(PossessionValuation.worth(one, in: file, today: today, calendar: cal))
        let w2 = try XCTUnwrap(PossessionValuation.worth(two, in: file, today: today, calendar: cal))
        XCTAssertEqual(w2.amount, w1.amount * 2)
        XCTAssertEqual(w2.basis, .depreciated)
    }

    func testTotalsAndFinanceCountPieces() {
        var file = PossessionFile()
        file.items = [
            PossessionItem(name: "Chair", category: "furniture", purchasePrice: 80, quantity: 4, createdAt: at(2026, 1, 1)),
            PossessionItem(name: "Lamp", category: "furniture", purchasePrice: 30, createdAt: at(2026, 1, 1)),
            PossessionItem(name: "Cable", quantity: 3, createdAt: at(2026, 1, 1)),
            PossessionItem(name: "Spare chair", purchasePrice: 80, quantity: 2, includeInNetWorth: false, createdAt: at(2026, 1, 1)),
        ]
        let t = PossessionValuation.physical(file, books: [], today: today, calendar: cal)
        XCTAssertEqual(t.byCurrency["EUR"], 350)
        XCTAssertEqual(t.counted, 5, "four chairs and a lamp")
        XCTAssertEqual(t.unpriced, 3, "three cables without a price")

        let rows = PossessionValuation.financeRows(file, physicalBooks: [], wardrobe: [], today: today, calendar: cal)
        let physical = rows.first { $0.id == FinanceDerivedAsset.physicalItemsID }
        XCTAssertEqual(physical?.counted, 5)
        XCTAssertEqual(physical?.unpriced, 3)
        XCTAssertEqual(physical?.byCurrency["EUR"], 350)
    }

    func testEntriesAndGroupsCountPieces() {
        var file = PossessionFile()
        file.items = [
            PossessionItem(name: "Chair", category: "furniture", purchasePrice: 80, quantity: 4, createdAt: at(2026, 1, 1)),
            PossessionItem(name: "Lamp", category: "furniture", purchasePrice: 30, createdAt: at(2026, 1, 1)),
        ]
        let entries = PossessionQuery.entries(file, books: [], today: today, calendar: cal)
        XCTAssertEqual(entries.first { $0.name == "Chair" }?.pieces, 4)
        XCTAssertEqual(entries.first { $0.name == "Chair" }?.worth?.amount, 320)
        // Sorted by value, the four chairs (320) come before the lamp.
        XCTAssertEqual(PossessionQuery.sorted(entries, by: .value).map(\.name), ["Chair", "Lamp"])
        let groups = PossessionQuery.groups(entries, by: .category, in: file)
        let furniture = groups.first { $0.id == "category:furniture" }
        XCTAssertEqual(furniture?.totals.counted, 5)
        XCTAssertEqual(furniture?.totals.byCurrency["EUR"], 350)
    }

    func testBarcodeSearchesEbayByGTIN() {
        var i = PossessionItem(name: "Speaker", createdAt: at(2026, 1, 1))
        XCTAssertNil(i.ebayGTIN)
        i.barcode = "0 12345-67890 5"
        XCTAssertEqual(i.ebayGTIN, "012345678905")
        i.barcode = "88-306-2215-X"          // an ISBN-10 becomes its ISBN-13
        XCTAssertEqual(i.ebayGTIN, "9788830622159")
        i.barcode = "ABC123"
        XCTAssertNil(i.ebayGTIN)
    }

    /// The weekly check stays per object: one search per tracked item, its median is one piece's price, and the
    /// over-50% rise compares per-piece prices (never the quantity's total).
    func testWeeklyCheckStaysPerPieceWithAQuantity() {
        let id = UUID()
        let checked = at(2026, 12, 1)
        var f = PossessionFile()
        let e = PossessionEbayEstimate(median: 100, p25: 100, p75: 100, count: 10, currency: "EUR", query: "lens", at: checked)
        f.items = [PossessionItem(id: id, name: "Lens", quantity: 3, currentValue: .accepted(e, at: checked),
                                  ebayTracking: PossessionEbayTracking(match: PossessionEbayMatch(query: "lens"), riseReference: 100,
                                                                       checkedAt: checked),
                                  createdAt: checked)]
        XCTAssertEqual(f.ebayWatchList.count, 1, "one watch for the item, not one per piece")
        // 140 a piece (420 for the three) is a +40% rise: no notification, even though 420 > 1.5 × 100.
        XCTAssertTrue(f.apply([PossessionEbayWatchResult(id: id, median: 140, count: 8, checkedAt: at(2026, 12, 8))]).isEmpty)
        XCTAssertEqual(f.item(id)?.currentValue?.amount, 140, "the stored value is per piece")
        XCTAssertEqual(f.item(id)?.ebayTracking?.history.last?.value, 140)
        XCTAssertEqual(PossessionValuation.worth(f.item(id)!, in: f, today: today, calendar: cal)?.amount, 420)
        // 151 a piece is over +50% of the per-piece reference: one notification, the new reference per piece.
        let alerts = f.apply([PossessionEbayWatchResult(id: id, median: 151, count: 8, checkedAt: at(2026, 12, 15))])
        XCTAssertEqual(alerts, [PossessionRiseAlert(itemId: id, name: "Lens")])
        XCTAssertEqual(f.item(id)?.ebayTracking?.riseReference, 151)
        XCTAssertEqual(PossessionValuation.worth(f.item(id)!, in: f, today: today, calendar: cal)?.amount, 453)
    }

    func testAcceptingEbayKeepsTheReferencePerPiece() async throws {
        let dir = try makeTempDir(self)
        let store = PossessionStore(directory: dir, now: { at(2026, 12, 1) })
        var d = PossessionDraft()
        d.name = "Lens"
        d.quantity = 3
        let item = try await store.createItem(d)
        let e = PossessionEbayEstimate(median: 100, p25: 90, p75: 110, count: 10, currency: "EUR", query: "lens", at: at(2026, 12, 1))
        try await store.acceptEbay(item.id, e, match: PossessionEbayMatch(query: "lens"))
        let saved = try unwrapped(await store.snapshot().file.item(item.id))
        XCTAssertEqual(saved.currentValue?.amount, 100)
        XCTAssertEqual(saved.ebayTracking?.riseReference, 100)
        XCTAssertEqual(saved.quantity, 3)
    }
}
