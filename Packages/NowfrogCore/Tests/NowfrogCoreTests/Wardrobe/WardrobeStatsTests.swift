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

    private func wear(_ day: EventDay, _ items: [WardrobeItem], look: UUID? = nil) -> WardrobeWear {
        WardrobeWear(day: day, lookId: look, itemIds: items.map(\.id), note: "", at: day.start(in: calendar()))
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

    // MARK: Per item

    func testWearCountsLastWornAndCostPerWear() {
        let tee = item("Tee", price: "20")
        let jeans = item("Jeans", .bottoms, price: "90")
        let wears = [wear(EventDay(2026, 12, 1), [tee, jeans]), wear(EventDay(2026, 12, 5), [tee]),
                     wear(EventDay(2026, 11, 20), [tee])]
        let usage = WardrobeStats.usage(wears)
        XCTAssertEqual(usage[tee.id]?.count, 3)
        XCTAssertEqual(usage[tee.id]?.lastWorn, EventDay(2026, 12, 5))
        XCTAssertEqual(usage[tee.id]?.firstWorn, EventDay(2026, 11, 20))
        XCTAssertEqual(usage[jeans.id]?.count, 1)
        XCTAssertEqual(WardrobeStats.costPerWear(tee, usage: usage), Decimal(string: "6.67"))
        XCTAssertEqual(WardrobeStats.costPerWear(jeans, usage: usage), 90)
        XCTAssertNil(WardrobeStats.costPerWear(item("Gift"), usage: usage))
        // Never worn: the full price.
        XCTAssertEqual(WardrobeStats.costPerWear(item("New", price: "50"), usage: usage), 50)
    }

    func testTheSameItemTwiceInADayCountsOnce() {
        let tee = item("Tee")
        let day = EventDay(2026, 12, 1)
        let usage = WardrobeStats.usage([wear(day, [tee]), wear(day, [tee])])
        XCTAssertEqual(usage[tee.id]?.count, 1)
    }

    // MARK: Summary

    func testSummary() {
        let tee = item("Tee", colors: ["white"], price: "20")
        let shirt = item("Shirt", colors: ["white", "blue"], price: "40")
        let jeans = item("Jeans", .bottoms, colors: ["blue"], price: "90")
        var old = item("Old coat", .outerwear, price: "200")
        old.archived = true
        var dirty = item("Socks", .underwear)
        dirty.laundry = .dirty
        let unworn = item("Scarf", .accessories)
        let items = [tee, shirt, jeans, old, dirty, unworn]
        let wears = [
            wear(EventDay(2026, 12, 9), [tee, jeans]),
            wear(EventDay(2026, 12, 8), [tee, jeans]),
            wear(EventDay(2026, 12, 7), [shirt]),
            wear(EventDay(2026, 12, 5), [shirt]),
            wear(EventDay(2026, 8, 1), [dirty]),
        ]
        let s = WardrobeStats.summary(items: items, wears: wears, today: EventDay(2026, 12, 9))
        XCTAssertEqual(s.itemCount, 5, "archived items are not counted")
        XCTAssertEqual(s.archivedCount, 1)
        XCTAssertEqual(s.totalValue, ["EUR": 150])
        XCTAssertEqual(s.outfitDaysThisMonth, 4)
        XCTAssertEqual(s.outfitsThisYear, 5)
        XCTAssertEqual(s.currentStreak, 3)
        XCTAssertEqual(s.bestStreak, 3)
        XCTAssertEqual(s.neverWorn.map(\.name), ["Scarf"])
        XCTAssertEqual(s.notWornLately.map(\.name), ["Socks"], "not worn in 90 days")
        // Ties by name; archived and never-worn items are left out.
        XCTAssertEqual(s.mostWorn.map(\.item.name), ["Jeans", "Shirt", "Tee", "Socks"])
        XCTAssertEqual(s.mostWorn.first?.count, 2)
        XCTAssertEqual(s.byCategory.first?.category, .tops)
        XCTAssertEqual(s.byCategory.first?.count, 2)
        XCTAssertEqual(s.byColor.first?.color, "blue")
        XCTAssertEqual(s.byColor.first?.count, 2)
        XCTAssertEqual(s.laundry[.dirty], 1)
        XCTAssertEqual(s.monthly.count, 12)
        XCTAssertEqual(s.monthly.last?.month, 12)
        XCTAssertEqual(s.monthly.last?.outfits, 4)
        XCTAssertEqual(s.monthly.first?.month, 1)
        XCTAssertEqual(s.monthly.first(where: { $0.month == 8 })?.outfits, 1)
        XCTAssertEqual(s.bestValue.first?.item.name, "Tee", "lowest cost per wear first")
    }

    func testStreakEndingYesterdayStillCounts() {
        let tee = item("Tee")
        let wears = [wear(EventDay(2026, 12, 8), [tee]), wear(EventDay(2026, 12, 7), [tee])]
        let s = WardrobeStats.summary(items: [tee], wears: wears, today: EventDay(2026, 12, 9))
        XCTAssertEqual(s.currentStreak, 2)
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
        let usage = WardrobeStats.usage([wear(EventDay(2026, 12, 1), [jeans]), wear(EventDay(2026, 12, 2), [jeans]),
                                         wear(EventDay(2026, 12, 3), [tee])])

        var f = WardrobeFilter()
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["White tee", "Jeans"])
        f.includeArchived = true
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["White tee", "Jeans", "Coat"])
        f.text = "levi"
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["Jeans"])
        f = WardrobeFilter()
        f.season = .winter
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["Jeans"], "no seasons = all seasons")
        f = WardrobeFilter()
        f.color = "white"
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["White tee"])
        f = WardrobeFilter()
        f.category = .bottoms
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["Jeans"])
        f = WardrobeFilter()
        f.favoritesOnly = true
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["Jeans"])
        f = WardrobeFilter()
        f.sort = .mostWorn
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["Jeans", "White tee"])
        f.sort = .name
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["Jeans", "White tee"])
        f.sort = .lastWorn
        XCTAssertEqual(WardrobeStats.filter(items, f, usage: usage).map(\.name), ["White tee", "Jeans"])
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

    // MARK: Search and calendar

    func testSearchItemsCoverItemsAndLooks() {
        var jeans = item("Jeans", .bottoms, colors: ["blue"])
        jeans.brand = "Levi's"
        jeans.notes = "Slim fit"
        let look = WardrobeLook(name: "Friday", pieces: [LookPiece(itemId: jeans.id, x: 0.5, y: 0.5, scale: 0.5, z: 0)])
        let items = WardrobeSearch.items(WardrobeSnapshot(items: [jeans], looks: [look], wears: []))
        XCTAssertEqual(items.map(\.id), ["wardrobe:item:\(jeans.id.uuidString)", "wardrobe:look:\(look.id.uuidString)"])
        XCTAssertEqual(items.first?.section, .wardrobe)
        XCTAssertEqual(items.first?.subtitle, "Bottoms · Levi's · blue")
        XCTAssertTrue(items.first?.body.contains("Slim fit") ?? false)
        XCTAssertEqual(items.last?.subtitle, "Look · Jeans")
    }

    func testWearsByDay() {
        let tee = item("Tee")
        let a = wear(EventDay(2026, 12, 1), [tee])
        let b = wear(EventDay(2026, 12, 1), [tee])
        let c = wear(EventDay(2026, 12, 3), [tee])
        let days = WardrobeStats.byDay([c, a, b])
        XCTAssertEqual(days[EventDay(2026, 12, 1)]?.count, 2)
        XCTAssertEqual(days[EventDay(2026, 12, 3)], [c])
    }
}
