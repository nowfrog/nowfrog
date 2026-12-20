import XCTest
@testable import NowfrogCore

/// Recently Deleted: what the phone keeps of a deleted photo, and bringing it back.
final class PhotoTrashTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_766_000_000)

    private func entry(_ id: String, _ taken: String? = "2024-05-01T10:00:00", face: Int? = nil) -> PhotoEntry {
        PhotoEntry(id: id, path: "2024/\(id).jpg", taken: taken, kind: "photo", faces: face.map { [PhotoFace(c: $0, b: [0, 0, 1, 1])] } ?? [])
    }

    private func library(_ t: PhotoTrashed...) -> PhotoLibraryState {
        var s = PhotoLibraryState(favorites: ["a", "b"], meta: ["a": PhotoMeta(title: "Frog")],
                                  albums: [PhotoAlbum(id: "al", name: "Pond", photos: ["x", "a", "b"], cover: "a")])
        s.trash = t
        return s
    }

    func testDeleteAndRestoreGivesEverythingBack() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        let before = library()
        try await store.update { $0 = before }
        let drive = FakeTrash(), now = t0, a = entry("a")
        let deleter = PhotoDeleter(store: store, trash: drive, record: { _ in PhotoTrashRecord(entry: a) }, now: { now }) { "2024/\($0).jpg" }
        _ = await deleter.delete(["a"])
        let gone = await store.state()
        XCTAssertEqual(gone.deleted, ["a"])
        XCTAssertEqual(gone.favorites, ["b"])
        XCTAssertEqual(gone.albums[0].photos, ["x", "b"])
        XCTAssertEqual(gone.trash.map(\.id), ["a"])
        XCTAssertEqual(gone.trash[0].fileID, "id:2024/a.jpg")

        // Saved and read again: nothing is lost on the way.
        await store.reload()
        let can = FakeTrashCan()
        let out = await PhotoTrashKeeper(store: store, drive: can, now: { now }).restore(["a"])
        XCTAssertEqual(out.done.map(\.id), ["a"])
        XCTAssertEqual(can.calls, ["restore id:2024/a.jpg"])
        let back = await store.state()
        XCTAssertEqual(back.deleted, [])
        XCTAssertEqual(back.trash, [])
        XCTAssertEqual(Set(back.favorites), ["a", "b"])
        XCTAssertEqual(back.meta, before.meta)
        XCTAssertEqual(back.albums, before.albums)
        XCTAssertEqual(back.restored.map(\.entry.id), ["a"])
    }

    func testStopRestoringLeavesTheRestInTheTrash() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        let s = library(PhotoTrashed(entry: entry("p"), fileID: "P", deletedAt: t0), PhotoTrashed(entry: entry("q"), fileID: "Q", deletedAt: t0))
        try await store.update { $0 = s }
        let can = FakeTrashCan()
        let seen = Steps()
        let out = await PhotoTrashKeeper(store: store, drive: can).restore(["p", "q"]) { done, total in
            await seen.add(done, total)
            return done < 1
        }
        XCTAssertEqual(out.done.map(\.id), ["p"])
        XCTAssertEqual(out.stopped, 1)
        XCTAssertEqual(can.calls, ["restore P"])
        let left = await store.state().trash.map(\.id)
        XCTAssertEqual(left, ["q"])
        let steps = await seen.all
        XCTAssertEqual(steps.map(\.0), [0, 1])
    }

    func testAFailedRestoreKeepsThePhotoInTheTrash() async throws {
        let store = PhotoLibraryStore(directory: try makeTempDir(self))
        let s = library(PhotoTrashed(entry: entry("p"), fileID: "P", deletedAt: t0), PhotoTrashed(entry: entry("q"), fileID: "Q", deletedAt: t0))
        try await store.update { $0 = s }
        let can = FakeTrashCan()
        can.failures = ["P": .notFound("P")]
        let out = await PhotoTrashKeeper(store: store, drive: can).restore(["p", "q"])
        XCTAssertEqual(out.done.map(\.id), ["q"])
        XCTAssertEqual(out.failed, [.init(id: "p", reason: "no longer in the Google Drive trash")])
        var left = await store.state().trash.map(\.id)
        XCTAssertEqual(left, ["p"])

        can.failures = [:]
        _ = await PhotoTrashKeeper(store: store, drive: can).deleteForever(["p"])
        XCTAssertEqual(can.calls.last, "delete P")
        left = await store.state().trash.map(\.id)
        XCTAssertEqual(left, [])
    }

    func testThirtyDays() {
        var s = library(PhotoTrashed(entry: entry("p"), fileID: "P", deletedAt: t0))
        XCTAssertEqual(s.trash[0].daysLeft(now: t0), 30)
        XCTAssertEqual(s.trash[0].daysLeft(now: t0.addingTimeInterval(29.5 * 86400)), 1)
        XCTAssertEqual(s.expireTrash(now: t0.addingTimeInterval(29.5 * 86400)), [])
        XCTAssertEqual(s.expireTrash(now: t0.addingTimeInterval(30 * 86400)).map(\.id), ["p"])
        XCTAssertEqual(s.trash, [])
    }

    func testARestoredPhotoIsShownUntilANewerManifestListsIt() {
        var s = library(PhotoTrashed(entry: entry("p"), fileID: "P", deletedAt: t0))
        s.restoreFromTrash(["p"], now: t0)
        XCTAssertFalse(s.pruneRestored(manifestIDs: ["p"], generated: t0.addingTimeInterval(-60), now: t0),
                       "listed by a manifest from before: the next one may not have it")
        XCTAssertFalse(s.pruneRestored(manifestIDs: [], generated: t0.addingTimeInterval(60), now: t0))
        XCTAssertTrue(s.pruneRestored(manifestIDs: ["p"], generated: t0.addingTimeInterval(60), now: t0))
        XCTAssertEqual(s.restored, [])
    }

    func testAddingPutsThePhotoAtItsDateAndKeepsVectorsInLine() {
        let m = PhotoManifest(generated: "2026-12-20T18:56:17+00:00",
                              photos: [entry("n", "2025-01-01T00:00:00"), entry("o", "2020-01-01T00:00:00"), entry("u", nil)],
                              clusters: [PhotoCluster(c: 1, n: 2, cover: nil)])
        XCTAssertNotNil(m.generatedDate)
        let (out, rows) = m.adding([entry("p", "2022-01-01T00:00:00", face: 1), entry("o")])
        XCTAssertEqual(out.photos.map(\.id), ["n", "p", "o", "u"])
        XCTAssertEqual(rows, [0, nil, 1, 2])
        XCTAssertEqual(out.clusters.first?.n, 3)
        XCTAssertEqual(PhotoManifest.vectors([1, 1, 2, 2, 3, 3], rows: rows, dim: 2), [1, 1, 0, 0, 2, 2, 3, 3])
        XCTAssertNil(m.adding([entry("o")]).rows)
        XCTAssertEqual(m.adding([entry("z", nil)]).manifest.photos.map(\.id), ["n", "o", "u", "z"])
    }
}

final class FakeTrashCan: PhotoTrashCan, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var failures: [String: GoogleDriveError] = [:]
    var calls: [String] { lock.withLock { _calls } }

    func untrash(fileID: String) async throws {
        if let e = failures[fileID] { throw e }
        lock.withLock { _calls.append("restore " + fileID) }
    }

    func deleteForever(fileID: String) async throws {
        if let e = failures[fileID] { throw e }
        lock.withLock { _calls.append("delete " + fileID) }
    }
}
