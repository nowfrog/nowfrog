import XCTest
@testable import NowfrogCore

/// A small inventory used by several Shop tests.
enum ShopFixture {
    static let now = "2026-12-08T10:00:00.000Z"

    static func snapshot() -> ShopSnapshot {
        ShopSnapshot(
            containers: [
                ShopContainer(id: 1, number: "10", name: "Vestiti", posX: 0.3, posY: 0.1, posZ: 6.0),
                ShopContainer(id: 2, number: "2", name: "Lego", posX: 0.2, posY: 1.2, posZ: 6.1),
                ShopContainer(id: 3, number: "OD", name: "On demand", posX: 2.5, posY: 0.5, posZ: 0.2),
                ShopContainer(id: 4, number: "M1", group: "Mansarda"),
            ],
            items: [
                ShopItem(id: 1, title: "Felpa blu", containerId: 1, createdAt: "2026-10-01T09:00:00.000Z"),
                ShopItem(id: 2, title: "Lego Technic perni", containerId: 2, lots: 3),
                ShopItem(id: 3, title: "Scarpe", containerId: nil),
                ShopItem(id: 4, title: "Giacca", containerId: 1, state: "venduto", trashedAt: "2026-11-02T08:00:00.000Z"),
                ShopItem(id: 5, title: "Doppione", containerId: 1, mergedAt: "2026-10-03T00:00:00.000Z"),
                ShopItem(id: 6, title: "Portachiavi stampa 3d", containerId: 3),
                ShopItem(id: 7, title: "Àncora", containerId: 2, state: "non_listato", trashedAt: "2026-11-05T08:00:00.000Z"),
            ],
            listings: [
                ShopListing(id: 10, platform: "vinted", url: "https://www.vinted.it/items/10", title: "Hoodie navy",
                            price: Decimal(string: "15.00"), seenAt: "2026-11-20T00:00:00.000Z"),
                ShopListing(id: 11, platform: "ebay", title: "Felpa blu eBay", price: Decimal(string: "18.50"), state: "bozza"),
                ShopListing(id: 12, platform: "vinted", title: "Perni Technic", price: Decimal(string: "7.90"),
                            seenAt: "2025-06-01T00:00:00.000Z"),
                ShopListing(id: 13, platform: "vinted", title: "Giacca", price: 40, finalPrice: 35, state: "attivo"),
                ShopListing(id: 14, platform: "ebay", title: "Portachiavi", price: 5, seenAt: "2026-01-01T00:00:00.000Z"),
            ],
            links: [ShopLink(itemId: 1, listingId: 10), ShopLink(itemId: 1, listingId: 11), ShopLink(itemId: 2, listingId: 12),
                    ShopLink(itemId: 4, listingId: 13), ShopLink(itemId: 6, listingId: 14)],
            photos: [ShopPhoto(id: 100, listingId: 10, order: 0), ShopPhoto(id: 101, itemId: 1, order: 1),
                     ShopPhoto(id: 102, itemId: 1, order: 0), ShopPhoto(id: 103, listingId: 12, order: 0)],
            complete: true, cursor: now)
    }
}

final class ShopCatalogTests: XCTestCase {
    let catalog = ShopCatalog(ShopFixture.snapshot())

    // MARK: Names (the item sheet shows every name an item goes by)

    func testNamesAreTheTitleThenTheListingsOtherTitles() {
        XCTAssertEqual(catalog.names(of: 1), ["Felpa blu", "Hoodie navy", "Felpa blu eBay"])
        XCTAssertEqual(catalog.names(of: 4), ["Giacca"])               // the listing says the same: once
        XCTAssertEqual(catalog.names(of: 3), ["Scarpe"])               // no listings
        XCTAssertEqual(catalog.names(of: 99), [])
        XCTAssertEqual(catalog.displayName(of: 1), "Felpa blu")
    }

    func testABlankTitleStillShowsTheListingsName() {
        var s = ShopFixture.snapshot()
        s.items[6]?.title = "  "
        s.listings[16] = ShopListing(id: 16, platform: "vinted", title: "portachiavi   STAMPA 3D")
        s.links.insert(ShopLink(itemId: 6, listingId: 16))
        let c = ShopCatalog(s)
        XCTAssertEqual(c.names(of: 6), ["Portachiavi", "portachiavi   STAMPA 3D"])
        XCTAssertEqual(c.displayName(of: 6), "Portachiavi")
        s.listings[14]?.title = nil
        s.listings[16]?.title = ""
        XCTAssertEqual(ShopCatalog(s).displayName(of: 6), "Untitled item")
    }

    func testRepeatedNamesIgnoreCaseAndSpacing() {
        var s = ShopFixture.snapshot()
        s.listings[16] = ShopListing(id: 16, platform: "ebay", title: " felpa   BLU ")
        s.links.insert(ShopLink(itemId: 1, listingId: 16))
        XCTAssertEqual(ShopCatalog(s).names(of: 1), ["Felpa blu", "Hoodie navy", "Felpa blu eBay"])
    }

    // MARK: The sheet's fields (filled from the offline copy at once, a late server answer keeps what was typed)

    func testFieldsStartFromTheOfflineCopy() {
        let fields = ShopItemFields(catalog.item(1)!)
        XCTAssertEqual(fields, ShopItemFields(title: "Felpa blu", note: "", containerId: 1))
    }

    func testServerAnswerRefillsUntouchedFieldsAndKeepsEditedOnes() {
        let old = catalog.item(1)!
        var new = old
        new.title = "Felpa blu navy"
        new.note = "taglia M"
        new.containerId = 2
        XCTAssertEqual(ShopItemFields(old).refilled(from: old, to: new),
                       ShopItemFields(title: "Felpa blu navy", note: "taglia M", containerId: 2))
        var typing = ShopItemFields(old)
        typing.title = "Felpa blu (bambino)"
        XCTAssertEqual(typing.refilled(from: old, to: new),
                       ShopItemFields(title: "Felpa blu (bambino)", note: "taglia M", containerId: 2))
        // The item wasn't in the offline copy yet: empty fields take the server's values.
        XCTAssertEqual(ShopItemFields().refilled(from: nil, to: new), ShopItemFields(new))
    }

    // MARK: Listing state (a sold item's listing stays `attivo` on the server until Delete Forever)

    func testSoldItemsListingReadsSoldNotActive() {
        let giacca = catalog.listing(13)!          // `attivo` on the server; Giacca is sold, in the trash
        XCTAssertEqual(giacca.state, "attivo")
        XCTAssertEqual(catalog.state(of: giacca), "venduto")
        XCTAssertEqual(catalog.stateLabel(of: giacca), "Sold")
        XCTAssertFalse(catalog.isOpen(giacca))
        let hoodie = catalog.listing(10)!
        XCTAssertEqual(catalog.stateLabel(of: hoodie), "Active")
        XCTAssertTrue(catalog.isOpen(hoodie))
        XCTAssertEqual(catalog.stateLabel(of: catalog.listing(11)!), "Draft")
    }

    func testMarkingSoldMovesEveryListingOfTheItemAndRestoreBringsThemBack() {
        var s = ShopFixture.snapshot()
        ShopOperation.sold(itemId: 1, amount: nil, listingId: 10).apply(to: &s, now: ShopFixture.now)
        let sold = ShopCatalog(s)
        XCTAssertEqual(sold.stateLabel(of: sold.listing(10)!), "Sold")
        XCTAssertEqual(sold.stateLabel(of: sold.listing(11)!), "Sold")   // what Delete Forever writes on the server
        XCTAssertTrue(sold.trash.contains { $0.id == 1 })
        ShopOperation.restore(itemId: 1).apply(to: &s, now: ShopFixture.now)
        let back = ShopCatalog(s)
        XCTAssertEqual(back.stateLabel(of: back.listing(10)!), "Active")
        XCTAssertTrue(back.isOpen(back.listing(10)!))
    }

    func testLotListingStaysActiveWhileOneOfItsItemsIsLive() {
        var s = ShopFixture.snapshot()
        s.links.insert(ShopLink(itemId: 4, listingId: 12))    // Giacca (sold) shares the Perni lot listing
        let c = ShopCatalog(s)
        XCTAssertEqual(c.stateLabel(of: c.listing(12)!), "Active")
        XCTAssertTrue(c.isOpen(c.listing(12)!))
    }

    func testThrownAwayItemsListingIsNotStockButNotASale() {
        var s = ShopFixture.snapshot()
        s.listings[15] = ShopListing(id: 15, platform: "ebay", title: "Àncora", price: 9)
        s.links.insert(ShopLink(itemId: 7, listingId: 15))    // Àncora: thrown away, in the trash
        let c = ShopCatalog(s)
        XCTAssertEqual(c.state(of: c.listing(15)!), "attivo")
        XCTAssertFalse(c.isOpen(c.listing(15)!))
    }

    func testContainersSortedLikeTheServer() {
        XCTAssertEqual(catalog.containers.map(\.number), ["2", "10", "M1", "OD"])
    }

    func testCountsIncludeTrashButNotMerged() {
        XCTAssertEqual(catalog.count(in: 1), 2)   // Felpa + Giacca (sold), not the merged Doppione
        XCTAssertEqual(catalog.items(in: 1).map(\.title), ["Felpa blu", "Giacca"])
        let s = catalog.summary
        XCTAssertEqual(s.items, 4)
        XCTAssertEqual(s.trash, 2)
        XCTAssertEqual(s.containers, 4)
        XCTAssertEqual(s.usedContainers, 3)
    }

    func testSearchMatchesItemOrListingTitleAccentInsensitive() {
        XCTAssertEqual(catalog.search("hoodie").map(\.id), [1])
        XCTAssertEqual(catalog.search("ancora").map(\.id), [7])        // trashed items stay findable
        XCTAssertEqual(catalog.search("doppione").map(\.id), [])       // merged ones don't
        XCTAssertEqual(catalog.search("FELPA BLU").map(\.id), [1])
        XCTAssertEqual(catalog.search("   ").map(\.id), [])
    }

    func testSearchPutsUncontainedLast() {
        let s = ShopCatalog(ShopSnapshot(items: [ShopItem(id: 1, title: "B scatola", containerId: nil),
                                                  ShopItem(id: 2, title: "C scatola", containerId: 9),
                                                  ShopItem(id: 3, title: "A scatola", containerId: 9)]))
        XCTAssertEqual(s.search("scatola").map(\.id), [3, 2, 1])
    }

    func testPhotosMergeOwnAndListingPhotosInOrder() {
        XCTAssertEqual(catalog.photos(of: 1).map(\.id), [100, 102, 101])
        XCTAssertEqual(catalog.cover(of: 1)?.id, 102)     // own photos first
        XCTAssertEqual(catalog.cover(of: 2)?.id, 103)     // else the listing's
        XCTAssertNil(catalog.cover(of: 3))
    }

    func testTrashNewestFirst() {
        XCTAssertEqual(catalog.trash.map(\.id), [7, 4])
    }

    func testSearchItemsForTheGlobalIndex() {
        let items = catalog.searchItems()
        XCTAssertEqual(items.count, 6)
        let felpa = items.first { $0.id == "shop:1" }
        XCTAssertEqual(felpa?.section, .shop)
        XCTAssertEqual(felpa?.subtitle, "in 10 · Vestiti")
        XCTAssertTrue(felpa?.body.contains("Hoodie navy") ?? false)
        XCTAssertEqual(items.first { $0.id == "shop:4" }?.subtitle, "in 10 · Vestiti · sold")
        XCTAssertEqual(items.first { $0.id == "shop:3" }?.subtitle, "No container")
    }

    func testRoomLayoutWallsStacksAndGroups() {
        let containers = [
            ShopContainer(id: 1, number: "1", posX: 0.2, posY: 0.0, posZ: 7.0),   // left, near the door end
            ShopContainer(id: 2, number: "2", posX: 0.25, posY: 1.0, posZ: 7.05), // same stack, above
            ShopContainer(id: 3, number: "3", posX: 0.3, posY: 0.0, posZ: 4.0),   // left, further along
            ShopContainer(id: 21, number: "21", posX: 1.0, posY: 0.0, posZ: 0.2), // back
            ShopContainer(id: 27, number: "27", posX: 4.95, posY: 0.0, posZ: 0.38), // right (0.30 vs 0.38)
            ShopContainer(id: 40, number: "Q", group: "Mansarda"),
            ShopContainer(id: 41, number: "Z"),                                    // no place, no group
        ]
        let layout = ShopRoomLayout(containers: containers, room: .standard)
        XCTAssertEqual(layout.walls.map(\.wall), [.left, .back, .right])
        XCTAssertEqual(layout.walls[0].stacks.map { $0.map(\.number) }, [["2", "1"], ["3"]])
        XCTAssertEqual(layout.walls[1].stacks.map { $0.map(\.number) }, [["21"]])
        XCTAssertEqual(layout.walls[2].stacks.map { $0.map(\.number) }, [["27"]])
        XCTAssertEqual(layout.columns, 2)
        XCTAssertEqual(layout.outside.map(\.name), ["Mansarda"])
        XCTAssertEqual(layout.unplaced.map(\.number), ["Z"])
    }
}
