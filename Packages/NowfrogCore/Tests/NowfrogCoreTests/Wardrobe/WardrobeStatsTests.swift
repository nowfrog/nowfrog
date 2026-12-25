import XCTest
@testable import NowfrogCore

final class WardrobeStatsTests: XCTestCase {
    private func item(_ name: String, _ category: WardrobeCategory = .tops, colors: [String] = [], seasons: Set<Season> = [],
                      price: String? = nil, created: Date = Date(timeIntervalSince1970: 0)) -> WardrobeItem {
        var i = WardrobeItem(name: name, category: category, createdAt: created)
        i.colors = colors
        i.seasons = seasons
        i.price = price.flatMap { Decimal(string: $0) }
        return i
    }

    // MARK: Colours and seasons

    func testNearestPaletteColour() {
        XCTAssertEqual(WardrobePalette.nearest(r: 10, g: 10, b: 12), "black")
        XCTAssertEqual(WardrobePalette.nearest(r: 250, g: 250, b: 248), "white")
        XCTAssertEqual(WardrobePalette.nearest(r: 25, g: 35, b: 90), "navy")
        XCTAssertEqual(WardrobePalette.nearest(r: 200, g: 30, b: 30), "red")
        XCTAssertEqual(WardrobePalette.nearest(r: 215, g: 195, b: 160), "beige")
    }

    func testDominantColoursIgnoreTransparentPixelsAndKeepAStrongSecond() {
        var pixels: [WardrobePixel] = Array(repeating: WardrobePixel(r: 0, g: 0, b: 0, a: 0), count: 500)
        pixels += Array(repeating: WardrobePixel(r: 25, g: 35, b: 90, a: 255), count: 60)
        pixels += Array(repeating: WardrobePixel(r: 250, g: 250, b: 250, a: 255), count: 30)
        pixels += Array(repeating: WardrobePixel(r: 200, g: 30, b: 30, a: 255), count: 5)
        XCTAssertEqual(WardrobePalette.dominant(pixels), ["navy", "white"])
        XCTAssertEqual(WardrobePalette.dominant([]), [])
    }

    func testSeasonOfADayNorthernMeteorological() {
        XCTAssertEqual(Season.of(EventDay(2026, 12, 9)), .winter)
        XCTAssertEqual(Season.of(EventDay(2026, 2, 28)), .winter)
        XCTAssertEqual(Season.of(EventDay(2026, 3, 1)), .spring)
        XCTAssertEqual(Season.of(EventDay(2026, 7, 15)), .summer)
        XCTAssertEqual(Season.of(EventDay(2026, 10, 1)), .autumn)
    }

    // MARK: Summary

    func testSummary() {
        var tee = item("Tee", colors: ["white"], price: "20")
        tee.favorite = true
        let shirt = item("Shirt", colors: ["white", "blue"], price: "40")
        let jeans = item("Jeans", .bottoms, colors: ["blue"], price: "90")
        var old = item("Old coat", .outerwear, price: "200")
        old.archived = true
        old.favorite = true
        // An item from before laundry was dropped: its state is kept in the file but counts for nothing.
        var socks = item("Socks", .underwear)
        socks.laundry = .dirty
        socks.wearsSinceWash = 3
        let scarf = item("Scarf", .accessories)
        let s = WardrobeStats.summary(items: [tee, shirt, jeans, old, socks, scarf])
        XCTAssertEqual(s.itemCount, 5, "archived items are not counted")
        XCTAssertEqual(s.archivedCount, 1)
        XCTAssertEqual(s.favoriteCount, 1, "archived favourites are not counted")
        XCTAssertEqual(s.totalValue, ["EUR": 150])
        XCTAssertEqual(s.byCategory.first?.category, .tops)
        XCTAssertEqual(s.byCategory.first?.count, 2)
        XCTAssertEqual(s.byColor.first?.color, "blue")
        XCTAssertEqual(s.byColor.first?.count, 2)
    }

    func testSortsNoLongerOfferWears() {
        XCTAssertEqual(WardrobeSort.allCases, [.recent, .name, .price])
    }

    // MARK: Filter and sort

    func testFilterAndSort() {
        let tee = item("White tee", colors: ["white"], seasons: [.summer], created: Date(timeIntervalSince1970: 3))
        var jeans = item("Jeans", .bottoms, colors: ["blue"], created: Date(timeIntervalSince1970: 2))
        jeans.brand = "Levi's"
        jeans.favorite = true
        var coat = item("Coat", .outerwear, colors: ["black"], seasons: [.winter], created: Date(timeIntervalSince1970: 1))
        coat.archived = true
        let items = [tee, jeans, coat]

        var f = WardrobeFilter()
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["White tee", "Jeans"])
        f.includeArchived = true
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["White tee", "Jeans", "Coat"])
        f.text = "levi"
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["Jeans"])
        f = WardrobeFilter()
        f.season = .winter
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["Jeans"], "no seasons = all seasons")
        f = WardrobeFilter()
        f.color = "white"
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["White tee"])
        f = WardrobeFilter()
        f.category = .bottoms
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["Jeans"])
        f = WardrobeFilter()
        f.favoritesOnly = true
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["Jeans"])
        f = WardrobeFilter()
        f.sort = .name
        XCTAssertEqual(WardrobeStats.filter(items, f).map(\.name), ["Jeans", "White tee"])
    }

    // MARK: Looks

    func testAutoLayoutStacksAnOutfitTopToBottom() {
        let coat = item("Coat", .outerwear)
        let tee = item("Tee")
        let jeans = item("Jeans", .bottoms)
        let shoes = item("Shoes", .shoes)
        let bag = item("Bag", .bags)
        let pieces = LookLayout.arrange([shoes, bag, jeans, tee, coat])
        func piece(_ i: WardrobeItem) -> LookPiece { pieces.first { $0.itemId == i.id }! }
        XCTAssertEqual(pieces.count, 5)
        XCTAssertLessThan(piece(tee).y, piece(jeans).y)
        XCTAssertLessThan(piece(jeans).y, piece(shoes).y)
        XCTAssertGreaterThan(piece(bag).x, 0.6, "accessories go to the side")
        XCTAssertGreaterThan(piece(tee).z, piece(jeans).z, "the top sits over the bottoms' waist")
        XCTAssertGreaterThan(piece(coat).z, piece(tee).z)
        for p in pieces {
            XCTAssertTrue((0...1).contains(p.x) && (0...1).contains(p.y))
        }
    }

    // MARK: Search

    func testSearchItemsCoverItemsAndLooks() {
        var jeans = item("Jeans", .bottoms, colors: ["blue"])
        jeans.brand = "Levi's"
        jeans.notes = "Slim fit"
        let look = WardrobeLook(name: "Friday", pieces: [LookPiece(itemId: jeans.id, x: 0.5, y: 0.5, scale: 0.5, z: 0)])
        let items = WardrobeSearch.items(WardrobeSnapshot(items: [jeans], looks: [look], wears: []))
        XCTAssertEqual(items.map(\.id), ["wardrobe:item:\(jeans.id.uuidString)", "wardrobe:look:\(look.id.uuidString)"])
        XCTAssertEqual(items.first?.section, .wardrobe)
        XCTAssertEqual(items.first?.subtitle, "Levi's · Blue", "brand and colour: the type is the title")
        XCTAssertTrue(items.first?.body.contains("Bottoms") ?? false, "the category is still searchable")
        XCTAssertTrue(items.first?.body.contains("Slim fit") ?? false)
        XCTAssertEqual(items.last?.subtitle, "Look · Jeans")
    }
}
