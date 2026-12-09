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

    func testDeleteItemTrashesFilesAndRemovesItFromLooksButKeepsWears() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        let shirt = try await store.createItem(draft("Shirt"), photo: WardrobePhoto(original: Data("a".utf8), cutout: Data("b".utf8)))
        let jeans = try await store.createItem(draft("Jeans", .bottoms), photo: nil)
        let look = try await store.createLook(WardrobeLookDraft(name: "Friday", pieces: [
            LookPiece(itemId: shirt.id, x: 0.5, y: 0.3, scale: 0.5, z: 0),
            LookPiece(itemId: jeans.id, x: 0.5, y: 0.7, scale: 0.5, z: 1),
        ]))
        _ = try await store.wear(itemIds: [shirt.id, jeans.id], lookId: look.id, day: EventDay(2026, 12, 9), note: "")
        try await store.deleteItem(shirt.id)
        let snap = await store.snapshot()
        XCTAssertEqual(snap.items.map(\.name), ["Jeans"])
        XCTAssertEqual(snap.looks.first?.pieces.map(\.itemId), [jeans.id])
        XCTAssertEqual(snap.wears.first?.itemIds, [shirt.id, jeans.id])
        XCTAssertFalse(fileExists(dir.appendingPathComponent("Items/\(shirt.id.uuidString).json")))
        let trash = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Items/.trash").path)
        XCTAssertEqual(trash.count, 3, "\(trash)")
    }

    // MARK: Wearing and laundry

    func testWearingMarksDirtyAfterTheChosenNumberOfWears() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 8))
        let store = makeStore(dir, clock)
        var jeansDraft = draft("Jeans", .bottoms)
        jeansDraft.wearsBeforeWash = 3
        let jeans = try await store.createItem(jeansDraft, photo: nil)
        let tee = try await store.createItem(draft("Tee"), photo: nil)
        let wear = try await store.wear(itemIds: [jeans.id, tee.id], lookId: nil, day: EventDay(2026, 12, 9), note: "office")
        XCTAssertEqual(wear.at, at(2026, 12, 9, 8))
        var snap = await store.snapshot()
        XCTAssertEqual(snap.item(tee.id)?.laundry, .dirty)
        XCTAssertEqual(snap.item(jeans.id)?.laundry, .clean)
        XCTAssertEqual(snap.item(jeans.id)?.wearsSinceWash, 1)
        _ = try await store.wear(itemIds: [jeans.id], lookId: nil, day: EventDay(2026, 12, 10), note: "")
        _ = try await store.wear(itemIds: [jeans.id], lookId: nil, day: EventDay(2026, 12, 11), note: "")
        snap = await store.snapshot()
        XCTAssertEqual(snap.item(jeans.id)?.laundry, .dirty)

        try await store.setLaundry([jeans.id, tee.id], .washing)
        snap = await store.snapshot()
        XCTAssertEqual(snap.item(jeans.id)?.laundry, .washing)
        try await store.setLaundry([jeans.id], .clean)
        snap = await store.snapshot()
        XCTAssertEqual(snap.item(jeans.id)?.laundry, .clean)
        XCTAssertEqual(snap.item(jeans.id)?.wearsSinceWash, 0)

        // Activity: one "wore" event per outfit.
        let events = try store.activity.read().events
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events.first?.kind, .wore)
        XCTAssertEqual(events.first?.section, .wardrobe)
        XCTAssertEqual(events.first?.title, "Jeans, Tee")
        XCTAssertEqual(events.first?.value, 2)
    }

    func testWearsPersistInWornJSONAndRemovingOneUndoesTheWearCount() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 8))
        let store = makeStore(dir, clock)
        var d = draft("Jeans", .bottoms)
        d.wearsBeforeWash = 5
        let jeans = try await store.createItem(d, photo: nil)
        let look = try await store.createLook(WardrobeLookDraft(name: "Casual", pieces: [LookPiece(itemId: jeans.id, x: 0.5, y: 0.5, scale: 0.6, z: 0)]))
        let w = try await store.wear(look: look.id, day: EventDay(2026, 12, 8), note: "")
        XCTAssertEqual(w.itemIds, [jeans.id])
        XCTAssertTrue(fileExists(dir.appendingPathComponent("worn.json")))
        let again = makeStore(dir, clock)
        await again.load()
        let reloaded = await again.snapshot().wears
        XCTAssertEqual(reloaded, [w])
        try await again.removeWear(w.id)
        let snap = await again.snapshot()
        XCTAssertEqual(snap.wears, [])
        XCTAssertEqual(snap.item(jeans.id)?.wearsSinceWash, 0)
        let events = try again.activity.read().events
        XCTAssertEqual(events.map(\.kind), [.wore, .deleted])
        XCTAssertEqual(events.first?.title, "Casual")
        XCTAssertEqual(events.first?.itemId, look.id.uuidString)
    }

    func testWearNeedsItemsThatExist() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9)))
        do {
            _ = try await store.wear(itemIds: [], lookId: nil, day: EventDay(2026, 12, 9), note: "")
            XCTFail("expected an error")
        } catch LifeStoreError.invalid {}
        do {
            _ = try await store.wear(itemIds: [UUID()], lookId: nil, day: EventDay(2026, 12, 9), note: "")
            XCTFail("expected an error")
        } catch LifeStoreError.notFound {}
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
