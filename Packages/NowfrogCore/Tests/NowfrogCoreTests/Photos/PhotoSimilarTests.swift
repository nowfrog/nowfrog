import XCTest
@testable import NowfrogCore

final class PhotoSimilarTests: XCTestCase {
    private func groups(_ similar: [[String]], _ library: PhotoLibraryState = PhotoLibraryState(),
                        listed: Set<String> = ["a", "b", "c", "d"]) -> [PhotoSimilarGroup] {
        PhotoSimilarGroup.groups(similar, library: library) { listed.contains($0) }
    }

    func testBestIsThePCsUnlessOneIsAFavorite() {
        XCTAssertEqual(groups([["a", "b", "c"]]).map(\.best), ["a"])
        XCTAssertEqual(groups([["a", "b", "c"]], PhotoLibraryState(favorites: ["c"])).map(\.best), ["c"])
    }

    func testDeletedAndUnknownPhotosLeaveTheGroup() {
        XCTAssertEqual(groups([["a", "b", "c"], ["d", "x"]], PhotoLibraryState(deleted: ["a"])).map(\.ids), [["b", "c"]])
    }

    func testKeptGroupsComeBackOnlyWithANewPhoto() {
        var s = PhotoLibraryState()
        s.keepSimilar(["a", "b"])
        XCTAssertEqual(groups([["b", "a"]], s), [])
        XCTAssertEqual(groups([["a", "b", "c"]], s).count, 1)
        s.keepSimilar(["a", "b", "c"])
        XCTAssertEqual(s.keptSimilar, [["a", "b", "c"]])
        XCTAssertEqual(groups([["a", "c"]], s), [])
    }

    func testTheKeptPhotoInheritsFromTheDeletedOnes() throws {
        var s = PhotoLibraryState(favorites: ["b"], meta: ["b": PhotoMeta(title: "Sunset"), "a": PhotoMeta(caption: "Mine")])
        try s.createAlbum(id: "t", name: "Trip", photos: ["b", "d"], createdAt: nil)
        try s.setCover("t", "b")
        let before = s
        s.markDeleted(["b", "c"])
        s.setFavorite(["d"], true)
        s.inherit(["b", "c"], by: "a", from: before)
        XCTAssertEqual(Set(s.favorites), ["a", "d"])
        XCTAssertEqual(s.meta["a"], PhotoMeta(title: "Sunset", caption: "Mine"))
        XCTAssertNil(s.meta["b"])
        XCTAssertEqual(Set(s.albums[0].photos), ["a", "d"])
        XCTAssertEqual(s.albums[0].cover, "a")
        XCTAssertEqual(s.deleted, ["b", "c"])
    }

    func testManifestAndLibraryDecodeWithAndWithoutGroups() throws {
        let m = try PhotoManifest.decode(Data(#"{"photos":[],"similar":[["a","b"]]}"#.utf8))
        XCTAssertEqual(m.similar, [["a", "b"]])
        XCTAssertEqual(try PhotoManifest.decode(Data(#"{"photos":[]}"#.utf8)).similar, [])
        XCTAssertEqual(try JSONDecoder().decode(PhotoLibraryState.self, from: Data("{}".utf8)).keptSimilar, [])
        var s = PhotoLibraryState()
        s.keepSimilar(["a", "b"])
        XCTAssertEqual(try JSONDecoder().decode(PhotoLibraryState.self, from: JSONEncoder().encode(s)), s)
    }
}
