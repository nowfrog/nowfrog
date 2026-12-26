import Foundation
import XCTest
@testable import NowfrogCore

/// New Object's pipeline stand-in: "CUT…" data has a subject, "PLAIN…" has none, anything else is unreadable.
struct FakeInventoryPhotos: PossessionPhotoPreparing {
    func prepare(_ data: Data) async -> PossessionPhotoData? {
        let text = stagedTag(data)
        if text.hasPrefix("CUT") { return PossessionPhotoData(original: Data("jpeg:\(text)".utf8), cutout: Data("png:\(text)".utf8)) }
        if text.hasPrefix("PLAIN") { return PossessionPhotoData(original: Data("jpeg:\(text)".utf8)) }
        return nil
    }
}

final class ClaudeCommandInventoryTests: XCTestCase {
    private struct Env {
        let base: CommandEnv
        let store: PossessionStore
        let applier: ClaudeCommandApplier
    }

    private func makeEnv(photos: (any PossessionPhotoPreparing)? = FakeInventoryPhotos()) throws -> Env {
        let base = try makeCommandEnv(self)
        let store = base.inventory
        var stores = base.stores
        stores.inventoryPhotos = photos
        let applier = ClaudeCommandApplier(ledgerDirectory: base.root.appendingPathComponent("InvState", isDirectory: true),
                                           stores: stores, calendar: base.cal, now: base.clock.closure)
        return Env(base: base, store: store, applier: applier)
    }

    private func run(_ env: Env, _ type: String, _ args: String, files: FakeCommandFiles? = nil) async -> ClaudeCommandResult {
        await env.applier.apply([command(type, args)], files: files).results[0]
    }

    private func photoText(_ env: Env, _ name: String) throws -> String {
        String(decoding: try Data(contentsOf: env.store.photoURL(name)), as: UTF8.self)
    }

    func testCreateWithEveryFieldAndANewPlace() async throws {
        let env = try makeEnv()
        let id = UUID()
        let r = await run(env, "inventory.item_create", """
            {"itemId":"\(id)","name":"Dining chair","brand":"IKEA","model":"Ekedalen","category":"furniture","place":"Home › Dining room",
             "purchasePrice":"79.90","currency":"eur","quantity":4,"purchaseDay":"2025-03-14","barcode":"8001234567890","notes":"oak"}
            """)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let file = await env.store.snapshot().file
        let item = try XCTUnwrap(file.item(id))
        XCTAssertEqual(item.name, "Dining chair")
        XCTAssertEqual(item.brand, "IKEA")
        XCTAssertEqual(item.model, "Ekedalen")
        XCTAssertEqual(item.category, "furniture")
        XCTAssertEqual(item.purchasePrice, Decimal(string: "79.90"))
        XCTAssertEqual(item.currency, "EUR")
        XCTAssertEqual(item.quantity, 4)
        XCTAssertEqual(item.purchaseDate, EventDay(2025, 3, 14))
        XCTAssertEqual(item.barcode, "8001234567890")
        XCTAssertEqual(item.notes, "oak")
        XCTAssertEqual(file.path(of: item.placeId), "Home › Dining room")
        XCTAssertEqual(file.places.count, 2, "Home and Dining room inside it were added")
        XCTAssertTrue(item.photos.isEmpty)
    }

    func testCategoryByNameAndPlaceByNameOrPath() async throws {
        let env = try makeEnv()
        let (home, attic) = try await env.store.mutate { f -> (UUID, UUID) in
            let h = try f.addPlace("Home")
            let a = try f.addPlace("Attic", parent: h.id)
            return (h.id, a.id)
        }
        let id = UUID()
        let r = await run(env, "inventory.item_create", #"{"itemId":"\#(id)","name":"Tent","category":"Sports","place":"attic"}"#)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        var item = try unwrapped(await env.store.snapshot().file.item(id))
        XCTAssertEqual(item.category, "sports")
        XCTAssertEqual(item.placeId, attic)
        // By path with another separator, then cleared with "".
        let u1 = await run(env, "inventory.item_update", #"{"itemId":"\#(id)","place":"home > attic"}"#)
        XCTAssertEqual(u1.status, .applied, u1.message ?? "")
        let now1 = try unwrapped(await env.store.snapshot().file.item(id))
        XCTAssertEqual(now1.placeId, attic)
        let u2 = await run(env, "inventory.item_update", #"{"itemId":"\#(id)","place":"\#(home)"}"#)
        XCTAssertEqual(u2.status, .applied, u2.message ?? "")
        let now2 = try unwrapped(await env.store.snapshot().file.item(id))
        XCTAssertEqual(now2.placeId, home)
        let u3 = await run(env, "inventory.item_update", #"{"itemId":"\#(id)","place":""}"#)
        XCTAssertEqual(u3.status, .applied, u3.message ?? "")
        item = try unwrapped(await env.store.snapshot().file.item(id))
        XCTAssertNil(item.placeId)
        let placeCount = await env.store.snapshot().file.places.count
        XCTAssertEqual(placeCount, 2, "no place added for existing ones")

        let bad = await run(env, "inventory.item_update", #"{"itemId":"\#(id)","category":"Spaceships"}"#)
        XCTAssertEqual(bad.status, .failed)
        XCTAssertTrue(bad.message?.contains("no category \"Spaceships\"") == true, bad.message ?? "")
        XCTAssertTrue(bad.message?.contains("Furniture") == true)
    }

    func testAmbiguousPlaceNameFails() async throws {
        let env = try makeEnv()
        try await env.store.mutate { f in
            let a = try f.addPlace("Home")
            let b = try f.addPlace("Office")
            try f.addPlace("Desk", parent: a.id)
            try f.addPlace("Desk", parent: b.id)
        }
        let r = await run(env, "inventory.item_create", #"{"itemId":"\#(UUID())","name":"Lamp","place":"Desk"}"#)
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message?.contains("Home › Desk; Office › Desk") == true, r.message ?? "")
    }

    func testUpdateChangesOnlyTheGivenFieldsAndKeepsTheValue() async throws {
        let env = try makeEnv()
        var d = PossessionDraft()
        d.name = "Lens"
        d.brand = "Canon"
        d.purchasePrice = 300
        let item = try await env.store.createItem(d)
        let e = PossessionEbayEstimate(median: 250, p25: 240, p75: 260, count: 9, currency: "EUR", query: "canon lens", at: at(2026, 12, 1))
        try await env.store.acceptEbay(item.id, e, match: PossessionEbayMatch(query: "canon lens"))
        let r = await run(env, "inventory.item_update", #"{"itemId":"\#(item.id)","quantity":2,"barcode":"4549292010015","brand":""}"#)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let after = try unwrapped(await env.store.snapshot().file.item(item.id))
        XCTAssertEqual(after.quantity, 2)
        XCTAssertEqual(after.barcode, "4549292010015")
        XCTAssertNil(after.brand, "\"\" clears")
        XCTAssertEqual(after.name, "Lens")
        XCTAssertEqual(after.purchasePrice, 300)
        XCTAssertEqual(after.currentValue?.source, .ebay, "the accepted eBay value stays")
        XCTAssertNotNil(after.ebayTracking, "and so does its weekly check")

        let none = await run(env, "inventory.item_update", #"{"itemId":"\#(item.id)"}"#)
        XCTAssertEqual(none.status, .failed)
        for bad in [#"{"itemId":"\#(item.id)","quantity":0}"#, #"{"itemId":"\#(item.id)","quantity":100}"#,
                    #"{"itemId":"\#(item.id)","purchasePrice":"-1"}"#, #"{"itemId":"\#(item.id)","name":"  "}"#] {
            let f = await run(env, "inventory.item_update", bad)
            XCTAssertEqual(f.status, .failed, bad)
        }
        let now3 = try unwrapped(await env.store.snapshot().file.item(item.id))
        XCTAssertEqual(now3.quantity, 2)
        let missing = await run(env, "inventory.item_update", #"{"itemId":"\#(UUID())","quantity":2}"#)
        XCTAssertEqual(missing.status, .failed)
        XCTAssertEqual(missing.message, "object not found")
    }

    func testCreateNeedsAName() async throws {
        let env = try makeEnv()
        let r = await run(env, "inventory.item_create", #"{"itemId":"\#(UUID())","brand":"x"}"#)
        XCTAssertEqual(r.status, .failed)
        let items = await env.store.snapshot().file.items
        XCTAssertTrue(items.isEmpty)
    }

    func testCreateWithAPhotoRunsThePipelineAndDeletesTheStagedFile() async throws {
        let env = try makeEnv()
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: stagedJPEG("CUT speaker")])
        let id = UUID()
        let r = await run(env, "inventory.item_create", """
            {"itemId":"\(id)","name":"Speaker","photo":{"fileId":"\(file)","mime":"image/jpeg","bytes":7}}
            """, files: files)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        XCTAssertNil(r.message)
        let item = try unwrapped(await env.store.snapshot().file.item(id))
        XCTAssertEqual(item.photos.count, 1)
        XCTAssertEqual(try photoText(env, item.photos[0].original), "jpeg:CUT speaker")
        XCTAssertEqual(try photoText(env, try XCTUnwrap(item.photos[0].cutout)), "png:CUT speaker")
        XCTAssertEqual(files.deleted, [file])
        XCTAssertTrue(files.waiting.isEmpty)
    }

    func testAPhotoThatCannotBeHadLeavesTheObjectAddedWithANote() async throws {
        let env = try makeEnv()
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: Data("GIF89a not a photo".utf8)])
        let id = UUID()
        let r = await run(env, "inventory.item_create", #"{"itemId":"\#(id)","name":"Speaker","photo":{"fileId":"\#(file)"}}"#, files: files)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        XCTAssertTrue(r.message?.hasPrefix("added without its photo") == true, r.message ?? "")
        let now4 = try unwrapped(await env.store.snapshot().file.item(id))
        XCTAssertTrue(now4.photos.isEmpty)
        XCTAssertEqual(files.deleted, [file], "the refused file is deleted from the Worker too")
    }

    func testPhotoIsAddedAfterTheOthersAndRefusesBombs() async throws {
        let env = try makeEnv()
        var d = PossessionDraft()
        d.name = "Guitar"
        let item = try await env.store.createItem(d, photos: [PossessionPhotoData(original: Data("first".utf8))])
        let ok = UUID().uuidString, plain = UUID().uuidString, bomb = UUID().uuidString
        let files = FakeCommandFiles([ok: stagedJPEG("CUT back"), plain: stagedJPEG("PLAIN side"),
                                      bomb: stagedJPEG("CUT huge", width: 20_000, height: 20_000)])
        let r1 = await run(env, "inventory.item_photo", #"{"itemId":"\#(item.id)","photo":{"fileId":"\#(ok)"}}"#, files: files)
        XCTAssertEqual(r1.status, .applied, r1.message ?? "")
        let r2 = await run(env, "inventory.item_photo", #"{"itemId":"\#(item.id)","photo":{"fileId":"\#(plain)"}}"#, files: files)
        XCTAssertEqual(r2.status, .applied, r2.message ?? "")
        XCTAssertEqual(r2.message, "no subject found: the photo is shown as sent")
        let photos = try unwrapped(await env.store.snapshot().file.item(item.id)).photos
        XCTAssertEqual(photos.count, 3)
        XCTAssertEqual(try photoText(env, photos[0].original), "first", "the cover stays first")
        XCTAssertEqual(try photoText(env, photos[1].original), "jpeg:CUT back")
        XCTAssertNil(photos[2].cutout)

        let r3 = await run(env, "inventory.item_photo", #"{"itemId":"\#(item.id)","photo":{"fileId":"\#(bomb)"}}"#, files: files)
        XCTAssertEqual(r3.status, .failed)
        XCTAssertTrue(r3.message?.contains("too large") == true, r3.message ?? "")
        let now5 = try unwrapped(await env.store.snapshot().file.item(item.id))
        XCTAssertEqual(now5.photos.count, 3)
        XCTAssertTrue(files.waiting.isEmpty)

        let gone = await run(env, "inventory.item_photo", #"{"itemId":"\#(UUID())","photo":{"fileId":"\#(UUID().uuidString)"}}"#, files: files)
        XCTAssertEqual(gone.status, .failed)
        XCTAssertEqual(gone.message, "object not found")
    }

    func testWithoutThePipelinePhotosFailWithAReason() async throws {
        let env = try makeEnv(photos: nil)
        var d = PossessionDraft()
        d.name = "Guitar"
        let item = try await env.store.createItem(d)
        let file = UUID().uuidString
        let r = await run(env, "inventory.item_photo", #"{"itemId":"\#(item.id)","photo":{"fileId":"\#(file)"}}"#,
                          files: FakeCommandFiles([file: stagedJPEG("CUT x")]))
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "this nowfrog cannot prepare inventory photos")
    }

    func testDeleteRemovesTheObjectAndItsPhotos() async throws {
        let env = try makeEnv()
        var d = PossessionDraft()
        d.name = "Old phone"
        let item = try await env.store.createItem(d, photos: [PossessionPhotoData(original: Data("p".utf8))])
        let url = env.store.photoURL(item.photos[0].original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let r = await run(env, "inventory.item_delete", #"{"itemId":"\#(item.id)"}"#)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let gone = await env.store.snapshot().file.item(item.id)
        XCTAssertNil(gone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let again = await run(env, "inventory.item_delete", #"{"itemId":"\#(item.id)"}"#)
        XCTAssertEqual(again.status, .failed)
    }

    func testRemovePhotoDeletesEachOneByNameWithItsFiles() async throws {
        let env = try makeEnv()
        var d = PossessionDraft()
        d.name = "Guitar"
        let item = try await env.store.createItem(d, photos: [
            PossessionPhotoData(original: Data("front".utf8), cutout: Data("front-cut".utf8)),
            PossessionPhotoData(original: Data("back".utf8)),
            PossessionPhotoData(original: Data("side".utf8)),
        ])
        let urls = item.photos.flatMap { [$0.original] + ($0.cutout.map { [$0] } ?? []) }.map(env.store.photoURL)
        XCTAssertTrue(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        // The cover (with its cut-out), then one in the middle: each one can go.
        let r1 = await run(env, "inventory.item_photo_remove", #"{"itemId":"\#(item.id)","photoName":"\#(item.photos[0].original)"}"#)
        XCTAssertEqual(r1.status, .applied, r1.message ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: urls[0].path), "the photo's file is deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: urls[1].path), "and its cut-out")
        let r2 = await run(env, "inventory.item_photo_remove", #"{"itemId":"\#(item.id)","photoName":"\#(item.photos[2].original)"}"#)
        XCTAssertEqual(r2.status, .applied, r2.message ?? "")
        let left = try unwrapped(await env.store.snapshot().file.item(item.id)).photos
        XCTAssertEqual(left.map(\.original), [item.photos[1].original])
        XCTAssertTrue(FileManager.default.fileExists(atPath: env.store.photoURL(item.photos[1].original).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.store.photoURL(item.photos[2].original).path))

        // A photo already gone fails and changes nothing.
        let again = await run(env, "inventory.item_photo_remove", #"{"itemId":"\#(item.id)","photoName":"\#(item.photos[0].original)"}"#)
        XCTAssertEqual(again.status, .failed)
        XCTAssertEqual(again.message, "photo not found")
        let r3 = await run(env, "inventory.item_photo_remove", #"{"itemId":"\#(item.id)","photoName":"\#(item.photos[1].original)"}"#)
        XCTAssertEqual(r3.status, .applied, r3.message ?? "")
        let none = try unwrapped(await env.store.snapshot().file.item(item.id)).photos
        XCTAssertTrue(none.isEmpty)
    }

    func testStoreRemovesSeveralPhotosAtOnceOrNone() async throws {
        let env = try makeEnv()
        var d = PossessionDraft()
        d.name = "Desk"
        let item = try await env.store.createItem(d, photos: [PossessionPhotoData(original: Data("a".utf8)),
                                                             PossessionPhotoData(original: Data("b".utf8))])
        do {
            try await env.store.removePhotos(item.id, named: [item.photos[0].original, "missing.jpg"])
            XCTFail("a name the item lacks removes nothing")
        } catch {
            XCTAssertEqual(error as? PossessionError, .notFound)
        }
        let kept = try unwrapped(await env.store.snapshot().file.item(item.id)).photos
        XCTAssertEqual(kept.count, 2)
        try await env.store.removePhotos(item.id, named: item.photos.map(\.original))
        let gone = try unwrapped(await env.store.snapshot().file.item(item.id)).photos
        XCTAssertTrue(gone.isEmpty)
        for p in item.photos { XCTAssertFalse(FileManager.default.fileExists(atPath: env.store.photoURL(p.original).path)) }
    }

    func testCommandTypesAreRegisteredOnlyWithTheStore() throws {
        let base = try makeCommandEnv(self)
        var stores = base.stores
        stores.inventory = nil
        XCTAssertNil(ClaudeCommandHandlers.all(stores)["inventory.item_create"])
        let h = ClaudeCommandHandlers.all(base.stores)
        for t in ["inventory.item_create", "inventory.item_update", "inventory.item_photo", "inventory.item_photo_remove", "inventory.item_delete"] {
            XCTAssertNotNil(h[t], t)
        }
    }
}
