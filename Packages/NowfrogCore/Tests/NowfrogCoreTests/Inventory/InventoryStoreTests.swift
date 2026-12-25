import XCTest
@testable import NowfrogCore

final class InventoryStoreTests: XCTestCase {
    func draft(_ name: String, price: Decimal? = 10) -> PossessionDraft {
        var d = PossessionDraft()
        d.name = name
        d.category = "tech"
        d.purchasePrice = price
        return d
    }

    func testCreateSaveReload() async throws {
        let dir = try makeTempDir(self)
        let store = PossessionStore(directory: dir, now: { at(2026, 12, 25) })
        let item = try await store.createItem(draft("Camera"), photos: [PossessionPhotoData(original: Data([1, 2]), cutout: Data([3]))])
        XCTAssertEqual(item.photos.count, 1)
        XCTAssertTrue(fileExists(store.photoURL(item.photos[0].original)))
        XCTAssertTrue(fileExists(store.photoURL(item.photos[0].cutout!)))
        let again = PossessionStore(directory: dir)
        let s = await again.snapshot()
        XCTAssertTrue(s.available)
        XCTAssertEqual(s.file.items.map(\.name), ["Camera"])
        XCTAssertEqual(s.file.items[0].purchasePrice, 10)
        XCTAssertEqual(s.file.categories.map(\.id), PossessionCategory.defaults.map(\.id))
    }

    func testDeleteRemovesPhotos() async throws {
        let dir = try makeTempDir(self)
        let store = PossessionStore(directory: dir)
        let item = try await store.createItem(draft("Lamp"), photos: [PossessionPhotoData(original: Data([1]))])
        try await store.deleteItem(item.id)
        XCTAssertFalse(fileExists(store.photoURL(item.photos[0].original)))
        let s = await store.snapshot()
        XCTAssertTrue(s.file.items.isEmpty)
    }

    /// A file that exists but can't be read (locked phone) must never become an empty list that a save overwrites.
    func testLockedFileIsNeverOverwritten() async throws {
        let dir = try makeTempDir(self)
        let seeded = PossessionStore(directory: dir)
        try await seeded.createItem(draft("Piano", price: 3000))
        let before = try Data(contentsOf: seeded.fileURL)

        let locked = LockFlag(true)
        let store = PossessionStore(directory: dir, reader: { url in
            if locked.value { throw CocoaError(.fileReadNoPermission) }
            return try Data(contentsOf: url)
        })
        let s = await store.snapshot()
        XCTAssertFalse(s.available)
        XCTAssertTrue(s.file.items.isEmpty)
        do {
            try await store.createItem(draft("Guitar"))
            XCTFail("a write while locked must be refused")
        } catch {
            XCTAssertEqual(error as? PossessionError, .unavailable)
        }
        do {
            _ = try await store.mutate { f in try f.addPlace("Attic") }
            XCTFail("a write while locked must be refused")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: store.fileURL), before)

        locked.value = false
        try await store.createItem(draft("Guitar"))
        let after = await store.snapshot()
        XCTAssertTrue(after.available)
        XCTAssertEqual(Set(after.file.items.map(\.name)), ["Piano", "Guitar"])
    }

    func testCorruptFileIsKeptAside() async throws {
        let dir = try makeTempDir(self)
        let store = PossessionStore(directory: dir)
        try Data("{not json".utf8).write(to: store.fileURL)
        let s = await store.snapshot()
        XCTAssertTrue(s.available)
        XCTAssertTrue(s.file.items.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("inventory.unreadable-") })
    }

    func testAcceptEbayTracksAndManualValueStops() async throws {
        let clock = TestClock(at(2026, 12, 1))
        let dir = try makeTempDir(self)
        let store = PossessionStore(directory: dir, now: clock.closure)
        let item = try await store.createItem(draft("Switch", price: 300))
        let e = PossessionEbayEstimate(median: 180, p25: 160, p75: 200, count: 30, currency: "EUR", query: "Nintendo Switch", at: clock.now)
        let match = PossessionEbayMatch(query: "Nintendo Switch", categoryId: "139971", exclude: ["joycon"], condition: .used)
        try await store.acceptEbay(item.id, e, match: match)
        var got = await store.snapshot().file.item(item.id)!
        XCTAssertEqual(got.currentValue?.source, .ebay)
        XCTAssertEqual(got.currentValue?.amount, 180)
        XCTAssertEqual(got.ebayTracking?.match, match)
        XCTAssertEqual(got.ebayTracking?.riseReference, 180)
        XCTAssertEqual(got.ebayTracking?.notifyRises, true)
        let watch = await store.snapshot().file.ebayWatchList
        XCTAssertEqual(watch.map(\.q), ["Nintendo Switch"])
        XCTAssertEqual(watch.first?.condition, "used")

        clock.now = at(2026, 12, 10)
        try await store.setManualValue(item.id, 200)
        got = await store.snapshot().file.item(item.id)!
        XCTAssertEqual(got.currentValue?.source, .manual)
        XCTAssertEqual(got.currentValue?.at, at(2026, 12, 10))
        XCTAssertNil(got.ebayTracking)
        let none = await store.snapshot().file.ebayWatchList
        XCTAssertTrue(none.isEmpty)
        try await store.setManualValue(item.id, nil)
        got = await store.snapshot().file.item(item.id)!
        XCTAssertNil(got.currentValue)
    }

    func testBookPlacesAndExclusions() async throws {
        let dir = try makeTempDir(self)
        let store = PossessionStore(directory: dir)
        let shelf = try await store.mutate { f in try f.addPlace("Shelf") }
        try await store.setBookPlace("b1", shelf.id)
        try await store.setBookIncluded("b1", false)
        var f = await store.snapshot().file
        XCTAssertEqual(f.bookPlaces["b1"], shelf.id)
        XCTAssertEqual(f.excludedBooks, ["b1"])
        try await store.mutate { f in try f.deletePlace(shelf.id) }
        f = await store.snapshot().file
        XCTAssertNil(f.bookPlaces["b1"])
    }

    func testOlderFileDecodesLeniently() throws {
        let json = #"{"items":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Desk","category":"gone"}]}"#
        let f = try JSONFileStore.makeDecoder().decode(PossessionFile.self, from: Data(json.utf8))
        XCTAssertEqual(f.items[0].currency, "EUR")
        XCTAssertTrue(f.items[0].includeInNetWorth)
        XCTAssertEqual(f.category(f.items[0].category).id, "other")
        XCTAssertTrue(f.categories.contains(where: \.isOther))
        XCTAssertTrue(f.notifyEbayRises)
    }
}

final class LockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ v: Bool) { _value = v }
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

final class InventoryOrganizingTests: XCTestCase {
    func testNestedPlacesPathsAndSubtree() throws {
        var f = PossessionFile()
        let home = try f.addPlace("Home")
        let bed = try f.addPlace("Bedroom", parent: home.id)
        let wardrobe = try f.addPlace("Wardrobe", parent: bed.id)
        let parents = try f.addPlace("Parents' house")
        XCTAssertEqual(f.path(of: wardrobe.id), "Home › Bedroom › Wardrobe")
        XCTAssertEqual(f.subtree(of: home.id), [home.id, bed.id, wardrobe.id])
        XCTAssertEqual(f.placeTree().map(\.place.name), ["Home", "Bedroom", "Wardrobe", "Parents' house"])
        XCTAssertEqual(f.placeTree().map(\.depth), [0, 1, 2, 0])
        XCTAssertThrowsError(try f.movePlace(home.id, under: wardrobe.id))
        try f.movePlace(wardrobe.id, under: parents.id)
        XCTAssertEqual(f.path(of: wardrobe.id), "Parents' house › Wardrobe")
        try f.renamePlace(parents.id, to: "Mum's")
        XCTAssertEqual(f.path(of: wardrobe.id), "Mum's › Wardrobe")
        XCTAssertThrowsError(try f.addPlace("   "))
    }

    func testDeletingAPlaceKeepsItsItems() throws {
        var f = PossessionFile()
        let home = try f.addPlace("Home")
        let bed = try f.addPlace("Bedroom", parent: home.id)
        let drawer = try f.addPlace("Drawer", parent: bed.id)
        f.items = [PossessionItem(name: "Watch", placeId: bed.id, createdAt: Date())]
        try f.deletePlace(bed.id)
        XCTAssertEqual(f.items.count, 1)
        XCTAssertNil(f.items[0].placeId)
        XCTAssertEqual(f.place(drawer.id)?.parentId, home.id)
    }

    func testReorderSiblings() throws {
        var f = PossessionFile()
        let a = try f.addPlace("A"), b = try f.addPlace("B")
        _ = try f.addPlace("A1", parent: a.id)
        let c = try f.addPlace("C")
        f.movePlaces(under: nil, from: [2], to: 0)
        XCTAssertEqual(f.children(of: nil).map(\.id), [c.id, a.id, b.id])
        XCTAssertEqual(f.children(of: a.id).map(\.name), ["A1"])
    }

    func testCategories() throws {
        var f = PossessionFile()
        let vinyl = try f.addCategory("Vinyl", symbol: "opticaldisc")
        XCTAssertEqual(f.categories.last?.id, "other")
        XCTAssertEqual(f.categories[f.categories.count - 2].id, vinyl.id)
        XCTAssertEqual(vinyl.depreciation, .custom)
        XCTAssertFalse(vinyl.depreciates)
        XCTAssertThrowsError(try f.addCategory("vinyl"))
        var renamed = vinyl
        renamed.name = "Records"
        renamed.depreciates = true
        try f.updateCategory(renamed)
        XCTAssertEqual(f.category(vinyl.id).name, "Records")
        XCTAssertTrue(f.category(vinyl.id).depreciates)
        f.items = [PossessionItem(name: "LP", category: vinyl.id, createdAt: Date())]
        try f.deleteCategory(vinyl.id)
        XCTAssertEqual(f.items[0].category, "other")
        XCTAssertThrowsError(try f.deleteCategory("other"))
        f.moveCategories(from: [0], to: 2)
        XCTAssertEqual(f.categories.prefix(2).map(\.id), ["furniture", "tech"])
    }
}

final class InventoryQueryTests: XCTestCase {
    let cal = calendar()
    let today = EventDay(2026, 12, 25)

    func testSearchFilterSortAndGroups() throws {
        var f = PossessionFile()
        let home = try f.addPlace("Home")
        let bed = try f.addPlace("Bedroom", parent: home.id)
        f.items = [
            PossessionItem(name: "Guitar", category: "instruments", brand: "Fender", purchasePrice: 900, placeId: bed.id, createdAt: at(2026, 1, 1)),
            PossessionItem(name: "Laptop", category: "tech", purchasePrice: 1500, purchaseDate: EventDay(2025, 3, 1), createdAt: at(2026, 2, 1)),
            PossessionItem(name: "Mystery box", createdAt: at(2026, 3, 1)),
        ]
        var book = Book(id: "b"); book.title = "Dune"; book.format = "Paperback"; book.setText("purchasePrice", "9")
        f.bookPlaces["b"] = home.id
        let all = PossessionQuery.entries(f, books: [book], today: today, calendar: cal)
        XCTAssertEqual(all.count, 4)

        XCTAssertEqual(PossessionQuery.filter(all, PossessionFilter(sort: .value), in: f).map(\.name), ["Laptop", "Guitar", "Dune", "Mystery box"])
        XCTAssertEqual(PossessionQuery.filter(all, PossessionFilter(sort: .date), in: f).first?.name, "Mystery box")
        XCTAssertEqual(PossessionQuery.filter(all, PossessionFilter(search: "bedroom"), in: f).map(\.name), ["Guitar"])
        XCTAssertEqual(PossessionQuery.filter(all, PossessionFilter(search: "fender gui"), in: f).map(\.name), ["Guitar"])
        XCTAssertEqual(Set(PossessionQuery.filter(all, PossessionFilter(place: home.id), in: f).map(\.name)), ["Guitar", "Dune"])
        XCTAssertEqual(Set(PossessionQuery.filter(all, PossessionFilter(unplaced: true), in: f).map(\.name)), ["Laptop", "Mystery box"])
        XCTAssertEqual(PossessionQuery.filter(all, PossessionFilter(category: "books"), in: f).map(\.name), ["Dune"])

        let byCategory = PossessionQuery.groups(all, by: .category, in: f)
        XCTAssertEqual(byCategory.map(\.title), ["Tech", "Instruments", "Other", "Books"])
        XCTAssertEqual(byCategory.first?.totals.byCurrency, ["EUR": 1500])
        let byPlace = PossessionQuery.groups(all, by: .place, in: f)
        XCTAssertEqual(byPlace.map(\.title), ["Home", "Home › Bedroom", "No Place"])
    }
}

final class InventoryFinanceTests: XCTestCase {
    func testDerivedRowsCountAndCanBeExcluded() async throws {
        let dir = try makeTempDir(self)
        let store = FinanceStore(directory: dir, now: { at(2026, 12, 25) }, calendar: calendar())
        let derived = [
            FinanceDerivedAsset(id: FinanceDerivedAsset.wardrobeID, name: "Wardrobe", byCurrency: ["EUR": 400], counted: 4, unpriced: 1),
            FinanceDerivedAsset(id: FinanceDerivedAsset.physicalItemsID, name: "Physical items", byCurrency: ["EUR": 1000], counted: 2, unpriced: 0),
        ]
        var nw = try await store.recordNetWorth(inventory: nil, derived: derived)
        XCTAssertEqual(nw.total, 1400)
        XCTAssertEqual(nw.derived, 1400)
        XCTAssertEqual(nw.lines.filter { $0.kind == .derived }.map(\.id), ["derived:wardrobe", "derived:physical"])
        try await store.updateSettings { $0.setCounts(FinanceDerivedAsset.wardrobeID, false) }
        nw = try await store.recordNetWorth(inventory: nil, derived: derived)
        XCTAssertEqual(nw.total, 1000)
        let s = await store.snapshot()
        XCTAssertEqual(s.history.last?.total, 1000)
        XCTAssertEqual(s.file.settings.excludedDerivedAssets, ["wardrobe"])
        XCTAssertFalse(s.file.settings.counts("wardrobe"))
    }

    func testMissingRateLeavesTheRowOut() {
        let d = FinanceDerivedAsset(id: "physical", name: "Physical items", byCurrency: ["EUR": 10, "CHF": 5], counted: 2, unpriced: 0)
        let nw = FinanceMath.netWorth(accounts: [], transactions: [], holdings: [], rates: nil, inventory: nil, derived: [d], asOf: nil)
        XCTAssertEqual(nw.total, 0)
        XCTAssertEqual(nw.missingRates, ["CHF"])
    }

    func testOlderSettingsDecode() throws {
        let s = try JSONFileStore.makeDecoder().decode(FinanceSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s.excludedDerivedAssets, [])
        XCTAssertTrue(s.counts("wardrobe"))
    }
}

final class InventoryPrivacyTests: XCTestCase {
    func testNeverSearchedOrExposed() {
        XCTAssertTrue(SearchIndex.neverIndexed.contains(.inventory))
        XCTAssertFalse(AssistantRoutes.exposes(.inventory))
        XCTAssertNil(ItemRoute(section: .inventory, id: "x").kind)
    }
}
