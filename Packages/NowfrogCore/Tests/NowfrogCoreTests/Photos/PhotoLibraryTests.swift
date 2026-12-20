import Foundation
import XCTest
@testable import NowfrogCore

final class PhotoLibraryTests: XCTestCase {
    func testManifestDecodesP1Format() throws {
        let json = """
        {"version":1,"generated":"2026-12-12T10:00:00+00:00","photos":[
          {"id":"aa11","path":"2019/2019-08-14_183205.jpg","taken":"2019-08-14T18:32:05","kind":"photo","w":4032,"h":3024,
           "pack":"p0001.bin","off":0,"len":1200,"place":"Taormina, IT","gps":[37.85,15.28],"text":"LIDO","faces":[{"c":3,"b":[0.1,0.2,0.3,0.4]}]},
          {"id":"bb22","path":"Senza data/IMG_1.mov","taken":null,"kind":"video","w":null,"h":null,"pack":null,"off":0,"len":0,"faces":[]}
        ],"clusters":[{"c":3,"n":1,"cover":"aa11"}]}
        """
        let m = try PhotoManifest.decode(Data(json.utf8))
        XCTAssertEqual(m.photos.count, 2)
        XCTAssertEqual(m.photos[0].faces.first?.c, 3)
        XCTAssertEqual(m.photos[0].year, 2019)
        XCTAssertEqual(m.photos[0].month, 8)
        XCTAssertNil(m.photos[1].year)
        XCTAssertTrue(m.photos[1].isVideo)
        XCTAssertEqual(m.photos[0].fileName, "2019-08-14_183205.jpg")
        XCTAssertEqual(m.clusters.first?.cover, "aa11")
        XCTAssertEqual(m.photos[0].aspect, 4032.0 / 3024.0, accuracy: 0.001)
        XCTAssertEqual(m.photos[1].aspect, 1)
    }

    func testDeletedCopiesPassTheirDataToThePhotoThatStays() throws {
        let m = try PhotoManifest.decode(Data(#"{"photos":[{"id":"keep"}],"merged":{"copy":"keep","copy2":"keep"}}"#.utf8))
        XCTAssertEqual(m.merged, ["copy": "keep", "copy2": "keep"])
        var s = PhotoLibraryState(favorites: ["x", "copy", "copy2"],
                                  meta: ["copy": PhotoMeta(title: "Sea", caption: "July"), "keep": PhotoMeta(title: "Mine")])
        try s.createAlbum(id: "1", name: "A", photos: ["copy", "keep", "x"], createdAt: nil)
        try s.setCover("1", "copy")
        XCTAssertTrue(s.applyMerged(m.merged))
        XCTAssertEqual(s.favorites, ["x", "keep"])
        XCTAssertEqual(s.meta, ["keep": PhotoMeta(title: "Mine", caption: "July")])
        XCTAssertEqual(s.albums[0].photos, ["keep", "x"])
        XCTAssertEqual(s.albums[0].cover, "keep")
        XCTAssertFalse(s.applyMerged(m.merged), "nothing left to move")
        XCTAssertFalse(s.applyMerged([:]))
    }

    func testFavoritesTitlesAlbumsPeople() throws {
        var s = PhotoLibraryState()
        s.setFavorite(["a", "b", "a"], true)
        XCTAssertEqual(s.favorites, ["a", "b"])
        s.setFavorite(["a"], false)
        XCTAssertFalse(s.isFavorite("a"))
        XCTAssertTrue(s.isFavorite("b"))

        s.setMeta("a", title: "  Sea  ", caption: nil)
        XCTAssertEqual(s.meta["a"]?.title, "Sea")
        s.setMeta("a", title: nil, caption: "Long day")
        XCTAssertEqual(s.meta["a"], PhotoMeta(title: "Sea", caption: "Long day"))
        s.setMeta("a", title: "", caption: "")
        XCTAssertNil(s.meta["a"])

        try s.createAlbum(id: "AL1", name: "Trip", photos: ["a", "b"], createdAt: "2026-12-12T10:00:00Z")
        XCTAssertThrowsError(try s.createAlbum(id: "al1", name: "Again", photos: [], createdAt: nil))
        try s.addToAlbum("al1", ["c", "a"])
        XCTAssertEqual(s.album("AL1")?.photos, ["a", "b", "c"])
        try s.setCover("AL1", "b")
        try s.removeFromAlbum("AL1", ["b"])
        XCTAssertNil(s.album("AL1")?.cover, "a cover that leaves the album is cleared")
        try s.renameAlbum("AL1", "Sicily")
        XCTAssertEqual(s.albums(containing: "a").map(\.name), ["Sicily"])
        XCTAssertThrowsError(try s.renameAlbum("nope", "x"))
        try s.deleteAlbum("AL1")
        XCTAssertTrue(s.albums.isEmpty)

        s.setPersonName(1, "Maria")
        s.merge(2, into: 1)
        s.merge(3, into: 2)
        XCTAssertEqual(s.effectiveCluster(3), 1)
        XCTAssertEqual(s.personName(3), "Maria")
        s.merge(1, into: 3) // would make a cycle: ignored
        XCTAssertEqual(s.effectiveCluster(1), 1)
        s.setPersonName(3, "Mary")
        XCTAssertEqual(s.personName(1), "Mary", "naming a merged cluster names its target")
        s.setPersonName(1, "")
        XCTAssertNil(s.personName(2))
    }

    func testLenientDecodeAndRoundTrip() throws {
        let s = try JSONDecoder().decode(PhotoLibraryState.self, from: Data(#"{"favorites":["x"]}"#.utf8))
        XCTAssertEqual(s.favorites, ["x"])
        XCTAssertEqual(s.version, 1)
        var t = s
        try t.createAlbum(id: "A", name: "N", photos: ["x"], createdAt: nil)
        t.merge(5, into: 4)
        let back = try JSONDecoder().decode(PhotoLibraryState.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
    }

    func testStorePersistsToLibraryJSON() async throws {
        let dir = try makeTempDir(self)
        let store = PhotoLibraryStore(directory: dir)
        try await store.update { try $0.createAlbum(id: "A", name: "Trip", photos: [], createdAt: nil) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("library.json").path))
        let again = PhotoLibraryStore(directory: dir)
        let state = await again.state()
        XCTAssertEqual(state.albums.map(\.name), ["Trip"])
    }

    func testMonthSections() {
        let photos = [
            PhotoEntry(id: "1", path: "", taken: "2020-07-02T10:00:00", kind: "photo"),
            PhotoEntry(id: "2", path: "", taken: "2020-07-01T10:00:00", kind: "photo"),
            PhotoEntry(id: "3", path: "", taken: "2019-12-31T10:00:00", kind: "photo"),
            PhotoEntry(id: "4", path: "", taken: nil, kind: "photo"),
        ]
        let s = PhotoGrid.sections(photos)
        XCTAssertEqual(s.map(\.title), ["July 2020", "December 2019", "Undated"])
        XCTAssertEqual(s.map(\.indices), [[0, 1], [2], [3]])
        XCTAssertEqual(s[0].year, 2020)
    }

    func testRangesCoalesce() {
        let r = PhotoRanges.coalesce([(off: 0, len: 10), (off: 10, len: 5), (off: 100, len: 10), (off: 2000, len: 10)], maxGap: 200, maxSpan: 1000)
        XCTAssertEqual(r.map(\.start), [0, 2000])
        XCTAssertEqual(r.map(\.end), [110, 2010])
        XCTAssertEqual(r[0].members, [0, 1, 2])
        let capped = PhotoRanges.coalesce([(off: 0, len: 600), (off: 600, len: 600)], maxGap: 200, maxSpan: 1000)
        XCTAssertEqual(capped.count, 2)
        let unordered = PhotoRanges.coalesce([(off: 50, len: 10), (off: 0, len: 10)], maxGap: 100, maxSpan: 1000)
        XCTAssertEqual(unordered.first?.members, [0, 1])
        XCTAssertEqual(unordered.first?.start, 0)
    }

    func testLRUEvictionPlan() {
        let now = Date()
        let files = [
            LRUDiskCache.Entry(name: "old", size: 40, lastUse: now.addingTimeInterval(-300)),
            LRUDiskCache.Entry(name: "mid", size: 40, lastUse: now.addingTimeInterval(-200)),
            LRUDiskCache.Entry(name: "new", size: 40, lastUse: now),
        ]
        XCTAssertEqual(LRUDiskCache.evictionPlan(files, cap: 100), ["old"])
        XCTAssertEqual(LRUDiskCache.evictionPlan(files, cap: 40), ["old", "mid"])
        XCTAssertEqual(LRUDiskCache.evictionPlan(files, cap: 500), [])
    }

    func testLRUDiskCacheStoresAndEvicts() throws {
        let dir = try makeTempDir(self)
        let cache = LRUDiskCache(directory: dir, capBytes: 25)
        try cache.store(Data(repeating: 1, count: 10), key: "a")
        try cache.store(Data(repeating: 2, count: 10), key: "b")
        XCTAssertNotNil(cache.url(for: "a"))
        try cache.store(Data(repeating: 3, count: 10), key: "c")
        XCTAssertEqual(cache.totalBytes(), 20)
        XCTAssertNotNil(cache.url(for: "c"))
        cache.removeAll()
        XCTAssertEqual(cache.totalBytes(), 0)
    }
}
