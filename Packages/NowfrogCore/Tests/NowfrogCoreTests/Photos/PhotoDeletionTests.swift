import Foundation
import XCTest
@testable import NowfrogCore

/// Deleting photos: the originals go to the Google Drive trash, the phone hides them at once (`library.json`
/// `deleted`) until the PC publishes a manifest without them.
final class PhotoDeletionTests: XCTestCase {
    // MARK: library.json

    func testMarkDeletedDropsTheirFavoritesTitlesAndAlbumPlaces() throws {
        var s = PhotoLibraryState()
        s.setFavorite(["a", "b", "c"], true)
        s.setMeta("a", title: "Boat", caption: nil)
        s.setMeta("c", title: "Sea", caption: nil)
        try s.createAlbum(id: "al", name: "Trip", photos: ["a", "b", "c"], createdAt: nil)
        try s.setCover("al", "a")
        s.setPersonName(3, "Maria")
        s.markDeleted(["a", "b", "a"])
        XCTAssertEqual(s.deleted, ["a", "b"])
        XCTAssertTrue(s.isDeleted("a"))
        XCTAssertFalse(s.isDeleted("c"))
        XCTAssertEqual(s.favorites, ["c"])
        XCTAssertNil(s.meta["a"])
        XCTAssertEqual(s.meta["c"]?.title, "Sea")
        XCTAssertEqual(s.albums[0].photos, ["c"])
        XCTAssertNil(s.albums[0].cover, "a deleted cover is cleared")
        XCTAssertEqual(s.personName(3), "Maria", "people names are not touched")
        s.markDeleted(["b"])
        XCTAssertEqual(s.deleted, ["a", "b"], "marking twice keeps one entry")
    }

    func testPruneKeepsOnlyIdsTheManifestStillLists() {
        var s = PhotoLibraryState()
        s.markDeleted(["a", "b", "c"])
        XCTAssertFalse(s.pruneDeleted(manifestIDs: ["a", "b", "c", "d"]), "all still published: nothing to prune")
        XCTAssertTrue(s.pruneDeleted(manifestIDs: ["b", "d"]))
        XCTAssertEqual(s.deleted, ["b"])
    }

    func testDeletedDecodesAbsentAndRoundTrips() throws {
        let old = try JSONDecoder().decode(PhotoLibraryState.self, from: Data(#"{"version":1,"favorites":["x"]}"#.utf8))
        XCTAssertEqual(old.deleted, [])
        var s = PhotoLibraryState()
        s.markDeleted(["z"])
        let back = try JSONDecoder().decode(PhotoLibraryState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        XCTAssertTrue(String(data: try JSONEncoder().encode(s), encoding: .utf8)!.contains(#""deleted":["z"]"#))
    }

    // MARK: Manifest without the deleted photos

    private func manifest() -> PhotoManifest {
        PhotoManifest(photos: [
            PhotoEntry(id: "p1", path: "2024/a.jpg", taken: "2024-05-01T10:00:00", kind: "photo",
                       faces: [PhotoFace(c: 1, b: [0, 0, 0.5, 0.5]), PhotoFace(c: 2, b: [0, 0, 0.1, 0.1])],
                       tags: [PhotoTag(t: "mare", s: 0.9)], colors: ["blu"]),
            PhotoEntry(id: "p2", path: "2023/b.jpg", taken: "2023-05-01T10:00:00", kind: "photo",
                       faces: [PhotoFace(c: 1, b: [0, 0, 0.2, 0.2])], tags: [PhotoTag(t: "mare", s: 0.7)], colors: ["blu"]),
            PhotoEntry(id: "p3", path: "2022/c.jpg", taken: "2022-05-01T10:00:00", kind: "photo",
                       faces: [PhotoFace(c: 1, b: [0, 0, 0.3, 0.3])], tags: [PhotoTag(t: "mare", s: 0.8)], flags: ["selfie"]),
            PhotoEntry(id: "p4", path: "2021/d.jpg", taken: "2021-05-01T10:00:00", kind: "photo", flags: ["selfie"]),
        ], clusters: [PhotoCluster(c: 1, n: 3, cover: "p1"), PhotoCluster(c: 2, n: 1, cover: "p1")], categories: [
            PhotoCategory(t: "mare", n: 3, cover: "p1", group: "nature"),
            PhotoCategory(t: "blu", n: 2, cover: "p1", group: "colors"),
            PhotoCategory(t: "selfie", n: 2, cover: "p3", group: "types"),
        ])
    }

    func testHidingDropsPhotosAndRecountsPeopleAndCategories() {
        let m = manifest().hiding(["p1", "zz"])
        XCTAssertEqual(m.photos.map(\.id), ["p2", "p3", "p4"])
        XCTAssertEqual(m.clusters, [PhotoCluster(c: 1, n: 2, cover: "p3")],
                       "the cover moves to the largest remaining face; a cluster left with no face is dropped; ids never change")
        XCTAssertEqual(m.categories, [
            PhotoCategory(t: "mare", n: 2, cover: "p3", group: "nature"),
            PhotoCategory(t: "blu", n: 1, cover: "p2", group: "colors"),
            PhotoCategory(t: "selfie", n: 2, cover: "p3", group: "types"),
        ], "counts drop; a deleted cover moves to the best remaining photo; groups stay")
        let none = manifest().hiding(["p2", "p4"]).hiding(["p3"])
        XCTAssertEqual(none.categories.map(\.t), ["mare", "blu"], "a category with no photo left is dropped")
        XCTAssertEqual(none.categories.map(\.cover), ["p1", "p1"])
        XCTAssertEqual(manifest().hiding([]).photos.count, 4)
    }

    func testHidingVectorsKeepsTheRowsOfTheRemainingPhotos() {
        let m = manifest()
        let v: [Float] = [1, 1, 2, 2, 3, 3, 4, 4]
        XCTAssertEqual(m.vectors(v, hiding: ["p2"], dim: 2), [1, 1, 3, 3, 4, 4])
        XCTAssertEqual(m.vectors(v, hiding: [], dim: 2), v)
        XCTAssertNil(m.vectors(nil, hiding: ["p2"], dim: 2))
        XCTAssertNil(m.vectors([1, 2, 3], hiding: ["p2"], dim: 2), "vectors from another manifest are not used")
    }

    // MARK: Deleter

    func testDeleterTrashesMarksAndReportsEachPhoto() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        try await store.update { $0.setFavorite(["p1", "p2"], true) }
        let drive = FakeTrash()
        drive.trashFailures["2023/b.jpg"] = GoogleDriveError.http(500)
        drive.resolveFailures["2021/d.jpg"] = GoogleDriveError.ambiguous("2021/d.jpg")
        let paths = ["p1": "2024/a.jpg", "p2": "2023/b.jpg", "p3": "2022/c.jpg", "p4": "2021/d.jpg"]
        let deleter = PhotoDeleter(store: store, trash: drive) { paths[$0] }
        let out = await deleter.delete(["p1", "p2", "p3", "nope", "p4", "p1"])
        XCTAssertEqual(drive.trashed, ["2024/a.jpg", "2022/c.jpg"])
        XCTAssertEqual(out.deleted, ["p1", "p3"])
        XCTAssertEqual(out.failed, [PhotoDeletionOutcome.Failure(id: "nope", reason: "not in the archive"),
                                    PhotoDeletionOutcome.Failure(id: "p4", reason: "several files on Google Drive are named 2021/d.jpg"),
                                    PhotoDeletionOutcome.Failure(id: "p2", reason: "Google Drive answered 500")])
        XCTAssertEqual(out.summary, "Moved 2 of 5 to the Google Drive trash. Not deleted: nope (not in the archive), "
                       + "p4 (several files on Google Drive are named 2021/d.jpg), p2 (Google Drive answered 500)")
        let s = await store.state()
        XCTAssertEqual(s.deleted, ["p1", "p3"])
        XCTAssertEqual(s.favorites, ["p2"])

        let again = await deleter.delete(["p1"])
        XCTAssertEqual(again.deleted, ["p1"], "an already deleted photo counts as deleted")
        XCTAssertEqual(drive.calls, 7, "and Drive is not asked again")
        XCTAssertEqual(again.summary, "Moved 1 photo to the Google Drive trash")
    }

    func testStopWhileCheckingOrDeletingLeavesTheRestAlone() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        let drive = FakeTrash()
        let deleter = PhotoDeleter(store: store, trash: drive) { "x/\($0).jpg" }
        let seen = Steps()
        let checked = await deleter.prepare(["p1", "p2", "p3"]) { done, total in await seen.add(done, total); return done < 1 }
        XCTAssertEqual(checked.targets.map(\.id), ["p1"])
        XCTAssertEqual(checked.outcome.stopped, 2)
        let steps = await seen.all
        XCTAssertEqual(steps.map(\.0), [0, 1])
        XCTAssertEqual(steps.map(\.1), [3, 3])

        let plan = await deleter.prepare(["p1", "p2", "p3"])
        XCTAssertEqual(plan.outcome.stopped, 0)
        let out = await deleter.delete(plan) { done, _ in done < 2 }
        XCTAssertEqual(out.deleted, ["p1", "p2"])
        XCTAssertEqual(out.stopped, 1)
        XCTAssertEqual(drive.trashed, ["x/p1.jpg", "x/p2.jpg"])
        let s = await store.state()
        XCTAssertEqual(s.deleted, ["p1", "p2"], "only those that went")
    }

    func testPlanIsResolvedOnceAndTrashedByFileID() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        let drive = FakeTrash()
        let deleter = PhotoDeleter(store: store, trash: drive) { "x/\($0).jpg" }
        let plan = await deleter.prepare(["p1", "p2"])
        XCTAssertEqual(plan.targets, [.init(id: "p1", fileID: "id:x/p1.jpg"), .init(id: "p2", fileID: "id:x/p2.jpg")])
        XCTAssertEqual(plan.count, 2)
        let s0 = await store.state()
        XCTAssertEqual(s0.deleted, [], "preparing changes nothing")
        drive.resolveFailures["x/p1.jpg"] = GoogleDriveError.http(500)  // resolving again would fail: it is not done
        let out = await deleter.delete(plan)
        XCTAssertEqual(out.deleted, ["p1", "p2"])
        XCTAssertEqual(drive.trashedIDs, ["id:x/p1.jpg", "id:x/p2.jpg"])
    }

    func testDeleterStopsWhenDriveNeedsAReconnect() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        let drive = FakeTrash()
        drive.allowed = false
        let deleter = PhotoDeleter(store: store, trash: drive) { "x/\($0).jpg" }
        let out = await deleter.delete(["p1", "p2"])
        XCTAssertEqual(out.deleted, [])
        XCTAssertEqual(out.blocking, .needsReconnect)
        XCTAssertEqual(out.failed.map(\.reason), ["Reconnect Google Drive to delete photos", "Reconnect Google Drive to delete photos"])
        XCTAssertEqual(out.summary, "Reconnect Google Drive to delete photos")
        XCTAssertEqual(drive.calls, 1, "the batch stops at the first refusal")

        drive.allowed = true
        drive.trashFailures["x/p1.jpg"] = GoogleDriveError.notConnected
        let off = await deleter.delete(["p1", "p2"])
        XCTAssertEqual(off.blocking, .notConnected)
        XCTAssertEqual(off.failed.map(\.id), ["p1", "p2"], "a lost connection stops the batch too")
        XCTAssertEqual(drive.trashed, [])
        let s = await store.state()
        XCTAssertEqual(s.deleted, [])
    }

    func testAFileAlreadyGoneFromDriveCountsAsDeleted() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        let drive = FakeTrash()
        drive.resolveFailures["x/p1.jpg"] = GoogleDriveError.notFound("x/p1.jpg")
        let out = await PhotoDeleter(store: store, trash: drive) { "x/\($0).jpg" }.delete(["p1"])
        XCTAssertEqual(out.deleted, ["p1"], "deleted from Drive already (by hand): the app hides it too")
        let s = await store.state()
        XCTAssertEqual(s.deleted, ["p1"])
    }
}

/// A fake Drive for the deleter: a path resolves to "id:<path>"; failures by path; `allowed` = the tokens' scope.
final class FakeTrash: PhotoTrashing, @unchecked Sendable {
    private let lock = NSLock()
    private var _trashed: [String] = []
    private var _calls = 0
    var resolveFailures: [String: GoogleDriveError] = [:]
    var trashFailures: [String: GoogleDriveError] = [:]
    var allowed = true
    var trashedIDs: [String] { lock.withLock { _trashed } }
    var trashed: [String] { trashedIDs.map { String($0.dropFirst(3)) } }
    var calls: Int { lock.withLock { _calls } }

    func resolveForTrash(path: String) async throws -> String {
        lock.withLock { _calls += 1 }
        if !allowed { throw GoogleDriveError.needsReconnect }
        if let e = resolveFailures[path] { throw e }
        return "id:" + path
    }

    func trash(fileID: String) async throws {
        lock.withLock { _calls += 1 }
        if !allowed { throw GoogleDriveError.needsReconnect }
        if let e = trashFailures[String(fileID.dropFirst(3))] { throw e }
        lock.withLock { _trashed.append(fileID) }
    }
}

/// The progress a loop reports.
actor Steps {
    private(set) var all: [(Int, Int)] = []
    func add(_ done: Int, _ total: Int) { all.append((done, total)) }
}
