import XCTest
@testable import NowfrogCore

final class ProfilePhotoTests: XCTestCase {
    let created = ISO8601DateFormatter().date(from: "2026-12-08T09:00:00Z")!

    func folders() throws -> LocalFolders {
        let root = try makeTempDir(self)
        return LocalFolders(documents: root.appendingPathComponent("Documents"), support: root.appendingPathComponent("Support"))
    }

    /// A tiny fake JPEG (SOI marker, a tag, EOI marker).
    func jpeg(_ tag: UInt8) -> Data { Data([0xFF, 0xD8, 0xFF, tag, 0xFF, 0xD9]) }

    // MARK: Profile model compatibility

    func testOldProfileFileWithoutPhotoDecodes() throws {
        let json = #"{"birth":"1990-05-10T10:00:00Z","birthTimeKnown":false,"timeZoneId":"Europe/Rome","createdAt":"2026-12-08T09:00:00Z","updatedAt":"2026-12-08T09:00:00Z","name":"Andrea"}"#
        let p = try JSONFileStore.makeDecoder().decode(Profile.self, from: Data(json.utf8))
        XCTAssertNil(p.photo)
        XCTAssertEqual(p.name, "Andrea")
    }

    func testNoPhotoIsNotWritten() throws {
        let p = Profile(birth: created, birthTimeKnown: true, timeZoneId: "Europe/Rome", createdAt: created)
        let text = String(decoding: try JSONFileStore.makeEncoder().encode(p), as: UTF8.self)
        XCTAssertFalse(text.contains("\"photo\""), text)
    }

    func testPhotoRoundTripsThroughTheStore() throws {
        let f = try folders()
        let store = ProfileStore(folders: f)
        let p = Profile(birth: created, birthTimeKnown: true, timeZoneId: "Europe/Rome", createdAt: created,
                        name: "Andrea Mazza", photo: ProfilePhotoStore.relativePath)
        try store.save(p)
        XCTAssertEqual(try store.load(), p)
        XCTAssertEqual(try store.load()?.photo, "Profile/photo.jpg")
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains(#""photo" : "Profile\/photo.jpg""#) || text.contains(#""photo" : "Profile/photo.jpg""#), text)
    }

    // MARK: Downscale

    func testFittedSizeKeepsSmallImages() {
        XCTAssertEqual(ProfilePhotoStore.fitted(.init(width: 500, height: 500)), .init(width: 500, height: 500))
        XCTAssertEqual(ProfilePhotoStore.fitted(.init(width: 1024, height: 1024)), .init(width: 1024, height: 1024))
    }

    func testFittedSizeCapsLongestSideAt1024() {
        XCTAssertEqual(ProfilePhotoStore.maxSide, 1024)
        XCTAssertEqual(ProfilePhotoStore.fitted(.init(width: 3000, height: 3000)), .init(width: 1024, height: 1024))
        XCTAssertEqual(ProfilePhotoStore.fitted(.init(width: 4000, height: 3000)), .init(width: 1024, height: 768))
        XCTAssertEqual(ProfilePhotoStore.fitted(.init(width: 3000, height: 4000)), .init(width: 768, height: 1024))
        XCTAssertEqual(ProfilePhotoStore.fitted(.init(width: 5000, height: 1)), .init(width: 1024, height: 1))
    }

    // MARK: Store

    func testSaveWritesJPEGInProfileFolderAtFittedSize() throws {
        let f = try folders()
        let store = ProfilePhotoStore(folders: f)
        var asked: ProfilePhotoStore.Size?
        let path = try store.save(sourceSize: .init(width: 3024, height: 3024)) { size in
            asked = size
            return jpeg(1)
        }
        XCTAssertEqual(asked, .init(width: 1024, height: 1024))
        XCTAssertEqual(path, "Profile/photo.jpg")
        XCTAssertEqual(store.fileURL.path, f.documents.appendingPathComponent("Profile/photo.jpg").path)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), jpeg(1))
        XCTAssertEqual(store.load(path), jpeg(1))
    }

    func testSaveReplacesThePreviousPhoto() throws {
        let store = ProfilePhotoStore(folders: try folders())
        let first = try store.save(sourceSize: .init(width: 800, height: 800)) { _ in jpeg(1) }
        let second = try store.save(sourceSize: .init(width: 800, height: 800)) { _ in jpeg(2) }
        XCTAssertEqual(first, second)
        XCTAssertEqual(store.load(second), jpeg(2))
        let files = try FileManager.default.contentsOfDirectory(atPath: store.fileURL.deletingLastPathComponent().path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".jpg") }, ["photo.jpg"])
    }

    func testSaveRejectsNonJPEGAndEmptySourceAndKeepsTheOldPhoto() throws {
        let store = ProfilePhotoStore(folders: try folders())
        let path = try store.save(sourceSize: .init(width: 10, height: 10)) { _ in jpeg(1) }
        XCTAssertThrowsError(try store.save(sourceSize: .init(width: 10, height: 10)) { _ in Data("png?".utf8) }) {
            XCTAssertEqual($0 as? ProfilePhotoError, .notJPEG)
        }
        XCTAssertThrowsError(try store.save(sourceSize: .init(width: 0, height: 10)) { _ in jpeg(3) }) {
            XCTAssertEqual($0 as? ProfilePhotoError, .emptyImage)
        }
        XCTAssertEqual(store.load(path), jpeg(1))
    }

    func testRemoveDeletesThePhotoAndIsIdempotent() throws {
        let store = ProfilePhotoStore(folders: try folders())
        let path = try store.save(sourceSize: .init(width: 10, height: 10)) { _ in jpeg(1) }
        try store.remove()
        XCTAssertFalse(fileExists(store.fileURL))
        XCTAssertNil(store.load(path))
        XCTAssertNoThrow(try store.remove())
    }

    func testOnlyPathsInsideTheProfileFolderResolve() throws {
        let f = try folders()
        let store = ProfilePhotoStore(folders: f)
        XCTAssertNil(store.url(for: nil))
        XCTAssertNil(store.url(for: ""))
        XCTAssertNil(store.url(for: "Journal/photo.jpg"))
        XCTAssertNil(store.url(for: "Profile/../Journal/x.jpg"))
        XCTAssertNil(store.url(for: "/etc/passwd"))
        XCTAssertNil(store.url(for: "Profile/profile.json"))
        XCTAssertEqual(store.url(for: "Profile/photo.jpg")?.path, f.documents.appendingPathComponent("Profile/photo.jpg").path)
        XCTAssertEqual(store.url(for: "Profile/old.jpeg")?.path, f.documents.appendingPathComponent("Profile/old.jpeg").path)
    }

    func testModificationDateChangesWhenReplaced() throws {
        let store = ProfilePhotoStore(folders: try folders())
        XCTAssertNil(store.modificationDate(ProfilePhotoStore.relativePath))
        let path = try store.save(sourceSize: .init(width: 10, height: 10)) { _ in jpeg(1) }
        XCTAssertNotNil(store.modificationDate(path))
    }
}
