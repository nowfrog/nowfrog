import XCTest
@testable import NowfrogCore

final class ShopOperationTests: XCTestCase {
    let now = ShopFixture.now

    func applied(_ op: ShopOperation, to s: ShopSnapshot = ShopFixture.snapshot()) -> ShopSnapshot {
        var copy = s
        op.apply(to: &copy, now: now)
        return copy
    }

    func testCreateWithLinkAddsItemListingAndLink() {
        let s = applied(.create(localId: -1, title: "Bici", containerId: 2, link: "https://www.vinted.it/items/555-bici",
                                localListingId: -2, ref: "r"))
        XCTAssertEqual(s.items[-1]?.title, "Bici")
        XCTAssertEqual(s.items[-1]?.containerId, 2)
        XCTAssertEqual(s.items[-1]?.status, .forSale)
        XCTAssertEqual(s.listings[-2]?.externalId, "555")
        XCTAssertEqual(s.listings[-2]?.origin, "manuale")
        XCTAssertTrue(s.links.contains { $0.itemId == -1 && $0.listingId == -2 })
    }

    func testSoldWithOneListingWritesItsFinalPrice() {
        let s = applied(.sold(itemId: 2, amount: Decimal(string: "6.50"), listingId: nil))
        XCTAssertTrue(s.items[2]!.isSold)
        XCTAssertEqual(s.items[2]?.trashedAt, now)
        XCTAssertEqual(s.items[2]?.previousState, "in_vendita")
        XCTAssertTrue(s.items[2]!.manualState)
        XCTAssertEqual(s.listings[12]?.finalPrice, Decimal(string: "6.50"))
    }

    func testSoldWithTwoListingsUsesTheChosenOne() {
        let s = applied(.sold(itemId: 1, amount: 14, listingId: 11))
        XCTAssertEqual(s.listings[11]?.finalPrice, 14)
        XCTAssertNil(s.listings[10]?.finalPrice)
    }

    func testSoldWithoutListingKeepsTheAmountOnTheItem() {
        let s = applied(.sold(itemId: 3, amount: 25, listingId: nil))
        XCTAssertEqual(s.items[3]?.finalPrice, 25)
    }

    func testSoldTwiceDoesNotMoveTheSaleDate() {
        let s = applied(.sold(itemId: 4, amount: 1, listingId: nil))
        XCTAssertEqual(s.items[4]?.trashedAt, "2026-11-02T08:00:00.000Z")
    }

    func testDiscardAndRestoreBringBackThePreviousState() {
        var s = ShopFixture.snapshot()
        s.items[3]?.state = "non_listato"
        s = applied(.discard(itemId: 3), to: s)
        XCTAssertTrue(s.items[3]!.isDiscarded)
        XCTAssertEqual(s.items[3]?.previousState, "non_listato")
        s = applied(.restore(itemId: 3), to: s)
        XCTAssertNil(s.items[3]?.trashedAt)
        XCTAssertEqual(s.items[3]?.status, .notListed)
        // Without a remembered state (trashed elsewhere) it goes back on sale, like the server.
        s = applied(.restore(itemId: 7), to: s)
        XCTAssertEqual(s.items[7]?.status, .forSale)
    }

    func testDeleteSoldItemKeepsItsListingAsSold() {
        let s = applied(.delete(itemId: 4))
        XCTAssertNil(s.items[4])
        XCTAssertEqual(s.listings[13]?.state, "venduto")
        XCTAssertEqual(s.listings[13]?.soldAt, now)
        XCTAssertFalse(s.links.contains { $0.itemId == 4 })
    }

    func testDeleteUnsoldItemRemovesUnsharedListingsAndPhotos() {
        let s = applied(.delete(itemId: 1))
        XCTAssertNil(s.listings[10])
        XCTAssertNil(s.listings[11])
        XCTAssertNil(s.photos[100])
        XCTAssertNil(s.photos[101])
        XCTAssertNotNil(s.listings[12])
    }

    func testDeleteKeepsAListingSharedWithAnotherItem() {
        var s = ShopFixture.snapshot()
        s.upsertLink(ShopLink(itemId: 3, listingId: 10))
        s = applied(.delete(itemId: 1), to: s)
        XCTAssertNotNil(s.listings[10])
        XCTAssertEqual(s.listings[10]?.state, "attivo")
    }

    func testPhotoGoesAfterTheOthers() {
        let s = applied(.photo(itemId: 1, localPhotoId: -5, file: "x.jpg"))
        XCTAssertEqual(s.photos[-5]?.order, 2)
        XCTAssertEqual(s.photos[-5]?.localFile, "x.jpg")
        XCTAssertEqual(ShopCatalog(s).photos(of: 1).last?.id, -5)
    }

    func testMoveRenameNotePriceAndAttach() {
        var s = applied(.move(itemId: 3, containerId: 1))
        s = applied(.rename(itemId: 3, title: "Scarpe rosse"), to: s)
        s = applied(.setNote(itemId: 3, note: "taglia 42"), to: s)
        s = applied(.price(listingId: 12, price: Decimal(string: "6.90")), to: s)
        s = applied(.attachLink(itemId: 3, url: "https://www.ebay.it/itm/777", localListingId: -9, ref: "r"), to: s)
        XCTAssertEqual(s.items[3]?.containerId, 1)
        XCTAssertEqual(s.items[3]?.title, "Scarpe rosse")
        XCTAssertEqual(s.items[3]?.note, "taglia 42")
        XCTAssertEqual(s.listings[12]?.price, Decimal(string: "6.90"))
        XCTAssertEqual(s.listings[-9]?.title, "Scarpe rosse")
        XCTAssertEqual(s.listings[-9]?.platform, "ebay")
    }

    func testResolvedSwapsMappedLocalIdsButNotCreateOwnIds() {
        let map = [-1: 1_000_001, -2: 1_000_002]
        XCTAssertEqual(ShopOperation.photo(itemId: -1, localPhotoId: -3, file: "f").resolved(map),
                       .photo(itemId: 1_000_001, localPhotoId: -3, file: "f"))
        XCTAssertEqual(ShopOperation.sold(itemId: -1, amount: 3, listingId: -2).resolved(map),
                       .sold(itemId: 1_000_001, amount: 3, listingId: 1_000_002))
        XCTAssertEqual(ShopOperation.move(itemId: 5, containerId: nil).resolved(map), .move(itemId: 5, containerId: nil))
    }

    func testOperationPayloadRoundTripsWithExactAmounts() throws {
        let op = ShopOperation.sold(itemId: 3, amount: Decimal(string: "12.99"), listingId: nil)
        let data = try JSONFileStore.makeEncoder().encode(op)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(ShopOperation.self, from: data), op)
    }
}
