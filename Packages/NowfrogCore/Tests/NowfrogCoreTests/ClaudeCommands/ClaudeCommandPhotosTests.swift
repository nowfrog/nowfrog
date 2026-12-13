import Foundation
import XCTest
@testable import NowfrogCore

/// Library › Photos commands (`photos.*`): app-held favorites, titles, albums, people names, and sending.
final class ClaudeCommandPhotosTests: XCTestCase {
    func testFavoritesAndTitles() async throws {
        let env = try makeCommandEnv(self)
        await env.photos.setKnownIDs(["p1", "p2"])
        let r = await env.applied(command("photos.favorite", #"{"photoIds":["p1","zz"],"favorite":true}"#))
        XCTAssertEqual(r.message, "skipped unknown photos: zz")
        var s = await env.photos.state()
        XCTAssertEqual(s.favorites, ["p1"])
        await env.applied(command("photos.favorite", #"{"photoIds":["p1"],"favorite":false}"#))
        s = await env.photos.state()
        XCTAssertEqual(s.favorites, [])

        await env.applied(command("photos.set_title", #"{"photoId":"p2","title":"Boat","caption":"Summer"}"#))
        s = await env.photos.state()
        XCTAssertEqual(s.meta["p2"], PhotoMeta(title: "Boat", caption: "Summer"))
        await env.applied(command("photos.set_title", #"{"photoId":"p2","caption":""}"#))
        s = await env.photos.state()
        XCTAssertEqual(s.meta["p2"], PhotoMeta(title: "Boat", caption: nil))
        let bad = await env.apply(command("photos.set_title", #"{"photoId":"nope","title":"x"}"#))
        XCTAssertEqual(bad.status, .failed)
        XCTAssertEqual(bad.message, "photo not found")
    }

    func testAlbumsLifecycle() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID().uuidString.lowercased()
        await env.applied(command("photos.album_create", #"{"albumId":"\#(id)","name":"Sicily","photoIds":["p1"]}"#))
        await env.applied(command("photos.album_add", #"{"albumId":"\#(id)","photoIds":["p2","p1"]}"#))
        await env.applied(command("photos.album_cover", #"{"albumId":"\#(id)","photoId":"p2"}"#))
        await env.applied(command("photos.album_rename", #"{"albumId":"\#(id.uppercased())","name":"Sicilia"}"#))
        await env.applied(command("photos.album_remove", #"{"albumId":"\#(id)","photoIds":["p1"]}"#))
        var s = await env.photos.state()
        XCTAssertEqual(s.albums.first?.name, "Sicilia")
        XCTAssertEqual(s.albums.first?.photos, ["p2"])
        XCTAssertEqual(s.albums.first?.cover, "p2")
        XCTAssertEqual(s.albums.first?.createdAt, "2026-12-10T09:00:00Z")
        let missing = await env.apply(command("photos.album_add", #"{"albumId":"x","photoIds":["p1"]}"#))
        XCTAssertEqual(missing.status, .failed)
        await env.applied(command("photos.album_delete", #"{"albumId":"\#(id)"}"#))
        s = await env.photos.state()
        XCTAssertTrue(s.albums.isEmpty)
    }

    func testReplayIsANoOp() async throws {
        let env = try makeCommandEnv(self)
        let c = command("photos.album_create", #"{"albumId":"a1","name":"Once"}"#)
        await env.applied(c)
        let again = await env.apply(c)
        XCTAssertEqual(again.status, .applied)
        let s = await env.photos.state()
        XCTAssertEqual(s.albums.count, 1)
    }

    func testPersonName() async throws {
        let env = try makeCommandEnv(self)
        await env.applied(command("photos.person_name", #"{"cluster":4,"name":"Maria"}"#))
        var s = await env.photos.state()
        XCTAssertEqual(s.personName(4), "Maria")
        await env.applied(command("photos.person_name", #"{"cluster":4,"name":""}"#))
        s = await env.photos.state()
        XCTAssertNil(s.personName(4))
    }

    func testSendGoesThroughTheSender() async throws {
        let env = try makeCommandEnv(self)
        await env.applied(command("photos.send", #"{"target":"smileai","photoIds":["p1","p2"]}"#))
        XCTAssertEqual(env.sender.calls, [PhotoSendRequest(photoIDs: ["p1", "p2"], target: .smileai, text: nil)])
        let bad = await env.apply(command("photos.send", #"{"target":"tiktok","photoIds":["p1"]}"#))
        XCTAssertEqual(bad.status, .failed)
        env.sender.failure = "Connect Google Drive in Settings › Photos to send originals"
        let failed = await env.apply(command("photos.send", #"{"target":"exploreit","photoIds":["p1"]}"#))
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.message, "Connect Google Drive in Settings › Photos to send originals")
    }

    func testSendToSavedGoesThroughTheSaver() async throws {
        let env = try makeCommandEnv(self)
        await env.photos.setKnownIDs(["p1", "p2"])
        let r = await env.applied(command("photos.send", #"{"target":"saved","photoIds":["p1","zz","p2"]}"#))
        XCTAssertEqual(env.sender.saved, [["p1", "p2"]])
        XCTAssertEqual(env.sender.calls, [], "not one of the sender's targets")
        XCTAssertEqual(r.message, "skipped unknown photos: zz; Saved 2")
        env.sender.failure = "Connect Google Drive in Settings › Photos to send originals"
        let failed = await env.apply(command("photos.send", #"{"target":"saved","photoIds":["p1"]}"#))
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.message, "Connect Google Drive in Settings › Photos to send originals")
    }

    func testDeleteTrashesOnDriveAndHidesThePhotos() async throws {
        let env = try makeCommandEnv(self)
        await env.photos.setKnownIDs(["p1", "p2", "p3"])
        try await env.photos.update { $0.setFavorite(["p1"], true) }
        env.trash.trashFailures["x/p2.jpg"] = GoogleDriveError.http(500)
        let r = await env.applied(command("photos.delete", #"{"photoIds":["p1","p2","zz"]}"#))
        XCTAssertEqual(r.message, "skipped unknown photos: zz; Moved 1 of 2 to the Google Drive trash. Not deleted: p2 (Google Drive answered 500)")
        XCTAssertEqual(env.trash.trashed, ["x/p1.jpg"])
        let s = await env.photos.state()
        XCTAssertEqual(s.deleted, ["p1"])
        XCTAssertEqual(s.favorites, [])

        let twice = await env.apply(command("photos.delete", #"{"photoIds":["p1"]}"#))
        XCTAssertEqual(twice.status, .failed, "an already deleted photo is not in the archive any more")
        XCTAssertEqual(twice.message, "photo not found")

        env.trash.allowed = false
        let refused = await env.apply(command("photos.delete", #"{"photoIds":["p3"]}"#))
        XCTAssertEqual(refused.status, .failed)
        XCTAssertEqual(refused.message, "Reconnect Google Drive to delete photos")
        let none = await env.apply(command("photos.delete", #"{"photoIds":["zz"]}"#))
        XCTAssertEqual(none.status, .failed)
        XCTAssertEqual(none.message, "photo not found")
    }

    func testDeleteNeedsTheManifestAndAtMost50Photos() async throws {
        let env = try makeCommandEnv(self)
        let unloaded = await env.apply(command("photos.delete", #"{"photoIds":["p1"]}"#))
        XCTAssertEqual(unloaded.status, .failed)
        XCTAssertEqual(unloaded.message, "Photos has not loaded the archive yet; open Library › Photos and try again")
        let many = (1...51).map { "p\($0)" }
        await env.photos.setKnownIDs(Set(many))
        let ids = many.map { "\"\($0)\"" }.joined(separator: ",")
        let tooMany = await env.apply(command("photos.delete", #"{"photoIds":[\#(ids)]}"#))
        XCTAssertEqual(tooMany.status, .failed)
        XCTAssertEqual(tooMany.message, "at most 50 photos per delete")
        XCTAssertTrue(env.trash.trashed.isEmpty)
    }

    func testDeleteWithoutDriveFailsWithAReason() async throws {
        let env = try makeCommandEnv(self)
        var stores = env.stores
        stores.photoDeleter = nil
        await env.photos.setKnownIDs(["p1"])
        let applier = ClaudeCommandApplier(ledgerDirectory: env.root.appendingPathComponent("Other"), stores: stores,
                                           calendar: env.cal, now: env.clock.closure)
        let r = await applier.apply([command("photos.delete", #"{"photoIds":["p1"]}"#)]).results[0]
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "Deleting photos is not available on this device")
    }
}

/// Records what the photos.send handler asks for.
final class FakePhotoSender: PhotoSending, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [PhotoSendRequest] = []
    private var _failure: String?
    var calls: [PhotoSendRequest] { lock.withLock { _calls } }
    var failure: String? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }

    func send(_ request: PhotoSendRequest) async throws -> String? {
        if let failure { throw ClaudeCommandError.failed(failure) }
        lock.withLock { _calls.append(request) }
        return nil
    }

    private var _saved: [[String]] = []
    var saved: [[String]] { lock.withLock { _saved } }
}

extension FakePhotoSender: PhotoSaving {
    func save(photoIDs: [String]) async throws -> String? {
        if let failure { throw ClaudeCommandError.failed(failure) }
        lock.withLock { _saved.append(photoIDs) }
        return "Saved \(photoIDs.count)"
    }
}
