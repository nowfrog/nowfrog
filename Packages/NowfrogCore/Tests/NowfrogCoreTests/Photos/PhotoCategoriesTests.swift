import Foundation
import XCTest
@testable import NowfrogCore

final class PhotoCategoriesTests: XCTestCase {
    static let json = """
    {"version":1,"photos":[
     {"id":"a","path":"2020/a.jpg","taken":"2020-01-01T10:00:00","kind":"photo","faces":[],
      "tags":[{"t":"spiaggia","s":0.81},{"t":"cane","s":0.6}],"colors":["azzurro","beige"],"flags":["animale"]},
     {"id":"b","path":"2021/b.jpg","taken":"2021-01-01T10:00:00","kind":"photo","faces":[],
      "tags":[{"t":"spiaggia","s":0.92}],"colors":["azzurro"]},
     {"id":"c","path":"2019/c.mp4","taken":"2019-01-01T10:00:00","kind":"video","faces":[],"flags":["video breve","animale"]},
     {"id":"d","path":"2018/d.jpg","taken":"2018-01-01T10:00:00","kind":"photo","faces":[]}
    ],"clusters":[],
    "categories":[{"t":"spiaggia","n":2,"cover":"b","group":"places"},{"t":"azzurro","n":2,"cover":"a","group":"colors"},
                  {"t":"animale","n":2,"cover":"c","group":"animals"}]}
    """

    func manifest() throws -> PhotoManifest { try PhotoManifest.decode(Data(Self.json.utf8)) }

    func testManifestDecodesLabelsAndCategories() throws {
        let m = try manifest()
        XCTAssertEqual(m.photos[0].tags, [PhotoTag(t: "spiaggia", s: 0.81), PhotoTag(t: "cane", s: 0.6)])
        XCTAssertEqual(m.photos[0].colors, ["azzurro", "beige"])
        XCTAssertEqual(m.photos[2].flags, ["video breve", "animale"])
        XCTAssertEqual(m.photos[3].tags, [])
        XCTAssertEqual(m.photos[3].labels, [])
        XCTAssertTrue(m.photos[0].carries("Spiaggia"))
        XCTAssertFalse(m.photos[3].carries("spiaggia"))
        XCTAssertEqual(m.categories.count, 3)
    }

    func testTagsDecodeLenientlyAndBestFirst() throws {
        let json = #"{"id":"x","path":"a.jpg","kind":"photo","tags":[{"t":"cane","s":0.4},"barca",{"t":""},7,{"t":"mare"},{"s":0.9},{"t":"sole","s":0.7}]}"#
        let p = try JSONDecoder().decode(PhotoEntry.self, from: Data(json.utf8))
        XCTAssertEqual(p.tags, [PhotoTag(t: "barca", s: 1), PhotoTag(t: "mare", s: 1), PhotoTag(t: "sole", s: 0.7),
                                PhotoTag(t: "cane", s: 0.4)])
    }

    func testEmptyLabelsAreOmittedWhenEncoding() throws {
        let m = try manifest()
        let d = try JSONEncoder().encode(m.photos[3])
        let o = try JSONSerialization.jsonObject(with: d) as! [String: Any]
        XCTAssertNil(o["tags"])
        XCTAssertNil(o["colors"])
        XCTAssertNil(o["flags"])
        let back = try JSONDecoder().decode(PhotoEntry.self, from: JSONEncoder().encode(m.photos[0]))
        XCTAssertEqual(back, m.photos[0])
    }

    func testGroupsInDisplayOrder() throws {
        let c = PhotoCategories(manifest: try manifest())
        XCTAssertEqual(c.all.map(\.t), ["animale", "azzurro", "spiaggia"])
        XCTAssertEqual(c.groups.map(\.id), ["places", "colors", "animals"])
        XCTAssertEqual(c.group("colors").map(\.t), ["azzurro"])
        XCTAssertEqual(c.category("SPIAGGIA")?.cover, "b")
    }

    func testOlderManifestCountsTheLabels() throws {
        var m = try manifest()
        m.categories = []
        let c = PhotoCategories(manifest: m)
        XCTAssertEqual(c.all.map(\.t), ["animale", "azzurro", "spiaggia"])
        XCTAssertEqual(c.category("spiaggia")?.cover, "b")
        XCTAssertEqual(c.category("animale")?.group, "animals")
        XCTAssertEqual(PhotoCategories(manifest: m, minPhotos: 1).all.count, 6)
    }

    func testPhotosCarryingALabel() throws {
        let p = try manifest().photos
        XCTAssertEqual(PhotoCategories.photos(carrying: "spiaggia", in: p).map { p[$0].id }, ["b", "a"])
        XCTAssertEqual(PhotoCategories.photos(carrying: "Animale", in: p).map { p[$0].id }, ["a", "c"])
        XCTAssertEqual(PhotoCategories.photos(carrying: "giraffa", in: p), [])
    }

    func testSearchingACategoryNameFindsItsPhotos() throws {
        let m = try manifest()
        let idx = PhotoSearchIndex(photos: m.photos, vectors: nil, vocab: [], vocabVectors: nil, dim: 512)
        for cat in PhotoCategories(manifest: m).all {
            let got = Set(idx.search(cat.t, library: PhotoLibraryState()).map { m.photos[$0.index].id })
            let want = Set(PhotoCategories.photos(carrying: cat.t, in: m.photos).map { m.photos[$0].id })
            XCTAssertEqual(got, want, cat.t)
        }
    }
}
