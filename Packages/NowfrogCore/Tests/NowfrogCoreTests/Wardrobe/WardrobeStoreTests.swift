import XCTest
@testable import NowfrogCore

final class WardrobeStoreTests: XCTestCase {
    let cal = calendar()

    private func makeStore(_ dir: URL, _ clock: TestClock) -> WardrobeStore {
        WardrobeStore(directory: dir, now: clock.closure, calendar: cal)
    }

    private func draft(_ name: String, _ category: WardrobeCategory = .tops) -> WardrobeItemDraft {
        var d = WardrobeItemDraft()
        d.name = name
        d.category = category
        return d
    }

    // MARK: Items

    func testCreateItemWritesJSONAndPhotosAndReloads() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        var d = draft(" White shirt ")
        d.colors = ["white"]
        d.seasons = [.spring, .summer]
        d.brand = "Uniqlo"
        d.size = "M"
        d.price = Decimal(string: "29.90")
        d.purchaseDate = EventDay(2026, 3, 2)
        let photo = WardrobePhoto(original: Data("jpg".utf8), cutout: Data("png".utf8))
        let item = try await store.createItem(d, photo: photo)
        XCTAssertEqual(item.name, "White shirt")
        XCTAssertEqual(item.createdAt, at(2026, 12, 9, 10))
        XCTAssertEqual(item.laundry, .clean)

        let json = dir.appendingPathComponent("Items/\(item.id.uuidString).json")
        let text = try String(contentsOf: json, encoding: .utf8)
        XCTAssertTrue(text.contains("\"purchaseDate\" : \"2026-03-02\""), text)
        XCTAssertTrue(text.contains("\"price\" : 29.9"), text)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("Items/\(item.id.uuidString).png")), Data("png".utf8))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("Items/\(item.id.uuidString)-original.jpg")), Data("jpg".utf8))
        XCTAssertEqual(store.photoURL(item)?.lastPathComponent, "\(item.id.uuidString).png")

        let again = makeStore(dir, clock)
        let report = await again.load()
        XCTAssertEqual(report, LoadReport(loaded: 1, skipped: []))
        let items = await again.snapshot().items
        XCTAssertEqual(items, [item])
    }

    func testEmptyNameFallsBackToSubcategoryThenCategory() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9)))
        var d = draft("  ", .shoes)
        let a = try await store.createItem(d, photo: nil)
        XCTAssertEqual(a.name, "Shoes")
        d.subcategory = "Sneakers"
        let b = try await store.createItem(d, photo: nil)
        XCTAssertEqual(b.name, "Sneakers")
    }

    func testHandWrittenItemNeedsOnlyIdAndNameAndKeepsUnknownCategory() async throws {
        let dir = try makeTempDir(self)
        let items = dir.appendingPathComponent("Items", isDirectory: true)
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
        let id = UUID()
        try Data("{\"id\":\"\(id.uuidString)\",\"name\":\"Kimono\",\"category\":\"kimonos\"}".utf8)
            .write(to: items.appendingPathComponent("kimono.json"))
        try Data("not json".utf8).write(to: items.appendingPathComponent("broken.json"))
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        let report = await store.load()
        XCTAssertEqual(report.loaded, 1)
        XCTAssertEqual(report.skipped.map(\.name), ["Items/broken.json"])
        let loadedItems = await store.snapshot().items
        let item = try XCTUnwrap(loadedItems.first)
        XCTAssertEqual(item.category.rawValue, "kimonos")
        XCTAssertEqual(item.laundry, .clean)
        XCTAssertEqual(item.wearsBeforeWash, 1)
        // Editing keeps the hand-made file name.
        var d = WardrobeItemDraft(item)
        d.brand = "Muji"
        try await store.updateItem(id, d)
        XCTAssertTrue(fileExists(items.appendingPathComponent("kimono.json")))
        XCTAssertFalse(fileExists(items.appendingPathComponent("\(id.uuidString).json")))
    }

    func testReplacingThePhotoMovesTheOldFilesToTrash() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        let item = try await store.createItem(draft("Coat", .outerwear),
                                              photo: WardrobePhoto(original: Data("a".utf8), cutout: Data("b".utf8)))
        let updated = try await store.setPhoto(item.id, WardrobePhoto(original: Data("c".utf8), cutout: nil))
        XCTAssertNil(updated.cutoutPhoto)
        XCTAssertEqual(store.photoURL(updated)?.lastPathComponent, "\(item.id.uuidString)-original.jpg")
        XCTAssertEqual(try Data(contentsOf: store.photoURL(updated)!), Data("c".utf8))
        let trash = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Items/.trash").path)
        XCTAssertEqual(trash.count, 2, "\(trash)")
    }

    func testOriginalOrCutoutChoice() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9)))
        let item = try await store.createItem(draft("Bag", .bags),
                                              photo: WardrobePhoto(original: Data("a".utf8), cutout: Data("b".utf8)))
        let plain = try await store.setUsesCutout(item.id, false)
        XCTAssertEqual(store.photoURL(plain)?.lastPathComponent, "\(item.id.uuidString)-original.jpg")
        let lifted = try await store.setUsesCutout(item.id, true)
        XCTAssertEqual(store.photoURL(lifted)?.lastPathComponent, "\(item.id.uuidString).png")
    }

    func testDeleteItemTrashesFilesAndRemovesItFromLooks() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        let shirt = try await store.createItem(draft("Shirt"), photo: WardrobePhoto(original: Data("a".utf8), cutout: Data("b".utf8)))
        let jeans = try await store.createItem(draft("Jeans", .bottoms), photo: nil)
        _ = try await store.createLook(WardrobeLookDraft(name: "Friday", pieces: [
            LookPiece(itemId: shirt.id, x: 0.5, y: 0.3, scale: 0.5, z: 0),
            LookPiece(itemId: jeans.id, x: 0.5, y: 0.7, scale: 0.5, z: 1),
        ]))
        try await store.deleteItem(shirt.id)
        let snap = await store.snapshot()
        XCTAssertEqual(snap.items.map(\.name), ["Jeans"])
        XCTAssertEqual(snap.looks.first?.pieces.map(\.itemId), [jeans.id])
        XCTAssertFalse(fileExists(dir.appendingPathComponent("Items/\(shirt.id.uuidString).json")))
        let trash = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Items/.trash").path)
        XCTAssertEqual(trash.count, 3, "\(trash)")
    }

    // MARK: Worn days and laundry (no longer tracked)

    /// Files from when wears and laundry were tracked still load, and nothing rewrites or drops them: worn.json is
    /// left as it is and an item keeps its laundry fields when edited.
    func testOldWornDaysAndLaundryStillDecodeAndAreKept() async throws {
        let dir = try makeTempDir(self)
        let items = dir.appendingPathComponent("Items", isDirectory: true)
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
        let id = UUID(), wearId = UUID()
        try Data(#"{"id":"\#(id.uuidString)","name":"Jeans","category":"bottoms","laundry":"dirty","wearsBeforeWash":3,"wearsSinceWash":2}"#.utf8)
            .write(to: items.appendingPathComponent("\(id.uuidString).json"))
        let worn = Data(#"[{"id":"\#(wearId.uuidString)","day":"2026-12-08","itemIds":["\#(id.uuidString)"],"note":"office"}]"#.utf8)
        try worn.write(to: dir.appendingPathComponent(WardrobeStore.wornFileName))

        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        let report = await store.load()
        XCTAssertEqual(report.skipped, [])
        var snap = await store.snapshot()
        XCTAssertEqual(snap.wears.map(\.id), [wearId])
        XCTAssertEqual(snap.wears.first?.day, EventDay(2026, 12, 8))
        let item = try XCTUnwrap(snap.item(id))
        XCTAssertEqual(item.laundry, .dirty)
        XCTAssertEqual(item.wearsBeforeWash, 3)
        XCTAssertEqual(item.wearsSinceWash, 2)

        var d = WardrobeItemDraft(item)
        d.notes = "Dark wash"
        try await store.updateItem(id, d)
        try await store.setFavorite(id, true)
        snap = await store.snapshot()
        XCTAssertEqual(snap.item(id)?.laundry, .dirty)
        XCTAssertEqual(snap.item(id)?.wearsBeforeWash, 3)
        XCTAssertEqual(snap.item(id)?.wearsSinceWash, 2)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(WardrobeStore.wornFileName)), worn)
    }

    // MARK: Looks

    func testLooksAreFilesAndCanBeEditedAndDeleted() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9))
        let store = makeStore(dir, clock)
        let tee = try await store.createItem(draft("Tee"), photo: nil)
        var ld = WardrobeLookDraft(name: " Weekend ", pieces: [LookPiece(itemId: tee.id, x: 2, y: -1, scale: 9, z: 0)])
        ld.seasons = [.summer]
        let look = try await store.createLook(ld)
        XCTAssertEqual(look.name, "Weekend")
        // Positions are kept on the canvas and sizes within reason.
        XCTAssertEqual(look.pieces.first, LookPiece(itemId: tee.id, x: 1, y: 0, scale: LookPiece.maxScale, z: 0))
        XCTAssertTrue(fileExists(dir.appendingPathComponent("Looks/\(look.id.uuidString).json")))
        try await store.setLookPreview(look.id, Data("png".utf8))
        XCTAssertTrue(fileExists(dir.appendingPathComponent("Looks/\(look.id.uuidString).png")))

        clock.now = at(2026, 12, 10)
        ld.name = "Sunday"
        let edited = try await store.updateLook(look.id, ld)
        XCTAssertEqual(edited.name, "Sunday")
        XCTAssertEqual(edited.createdAt, at(2026, 12, 9))
        XCTAssertEqual(edited.updatedAt, at(2026, 12, 10))

        let again = makeStore(dir, clock)
        await again.load()
        let reloaded = await again.snapshot().looks
        XCTAssertEqual(reloaded, [edited])
        try await again.deleteLook(look.id)
        let afterDelete = await again.snapshot().looks
        XCTAssertEqual(afterDelete, [])
        XCTAssertFalse(fileExists(dir.appendingPathComponent("Looks/\(look.id.uuidString).json")))
        XCTAssertFalse(fileExists(dir.appendingPathComponent("Looks/\(look.id.uuidString).png")))
    }

    func testLookNeedsAtLeastOneExistingItem() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9)))
        do {
            _ = try await store.createLook(WardrobeLookDraft(name: "Empty", pieces: []))
            XCTFail("expected an error")
        } catch LifeStoreError.invalid {}
    }

    func testChangesStreamSendsSnapshots() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9)))
        let stream = await store.changes()
        var it = stream.makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first?.items.count, 0)
        _ = try await store.createItem(draft("Tee"), photo: nil)
        let second = await it.next()
        XCTAssertEqual(second?.items.map(\.name), ["Tee"])
    }

    func testFavoriteAndArchive() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9)))
        let tee = try await store.createItem(draft("Tee"), photo: nil)
        try await store.setFavorite(tee.id, true)
        try await store.setArchived(tee.id, true)
        let item = await store.snapshot().item(tee.id)
        XCTAssertEqual(item?.favorite, true)
        XCTAssertEqual(item?.archived, true)
    }
}
