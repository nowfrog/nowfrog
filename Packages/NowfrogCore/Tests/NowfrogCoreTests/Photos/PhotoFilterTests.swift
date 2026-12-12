import Foundation
import XCTest
@testable import NowfrogCore

/// The grid's combinable filters (type, year, place, people, album, favorites, no date, camera) and their choices.
final class PhotoFilterTests: XCTestCase {
    private let photos = [
        PhotoEntry(id: "p1", path: "2023/a.jpg", taken: "2023-08-01T10:00:00", kind: "photo", place: "Taormina, IT",
                   faces: [PhotoFace(c: 1, b: [0.1, 0.1, 0.2, 0.2])], cam: "Apple iPhone 15 Pro", lens: "iPhone 15 Pro back camera"),
        PhotoEntry(id: "p2", path: "2023/b.mov", taken: "2023-02-01T10:00:00", kind: "video", place: "Palermo, IT", cam: "Apple iPhone 15 Pro"),
        PhotoEntry(id: "p3", path: "2019/c.jpg", taken: "2019-07-01T10:00:00", kind: "photo", place: "Nice, FR", cam: "LG Electronics LG-H870"),
        PhotoEntry(id: "p4", path: "Senza data/d.png", taken: nil, kind: "photo"),
    ]

    private func index() -> PhotoSearchIndex {
        PhotoSearchIndex(photos: photos, vectors: nil, vocab: [], vocabVectors: nil, dim: 4)
    }

    private func ids(_ f: PhotoFilter, query: String = "", library: PhotoLibraryState = PhotoLibraryState()) -> [String] {
        index().search(query, library: library, filter: f).map { photos[$0.index].id }
    }

    func testManifestCameraAndLensDecode() throws {
        let json = """
        {"photos":[{"id":"a","path":"2023/a.jpg","taken":"2023-08-01T10:00:00","kind":"photo","cam":"Apple iPhone 15 Pro","lens":"back"},
                   {"id":"b","path":"2023/b.jpg","kind":"photo"}]}
        """
        let m = try PhotoManifest.decode(Data(json.utf8))
        XCTAssertEqual(m.photos[0].cam, "Apple iPhone 15 Pro")
        XCTAssertEqual(m.photos[0].lens, "back")
        XCTAssertNil(m.photos[1].cam)
        XCTAssertEqual(photos[0].city, "Taormina")
        XCTAssertEqual(photos[0].country, "IT")
        XCTAssertNil(photos[3].country)
    }

    func testEachFilter() {
        XCTAssertEqual(ids(PhotoFilter(kind: "video")), ["p2"])
        XCTAssertEqual(ids(PhotoFilter(year: 2023)), ["p1", "p2"])
        XCTAssertEqual(ids(PhotoFilter(undated: true)), ["p4"])
        XCTAssertEqual(ids(PhotoFilter(country: "it")), ["p1", "p2"])
        XCTAssertEqual(ids(PhotoFilter(place: "Nice, FR")), ["p3"])
        XCTAssertEqual(ids(PhotoFilter(camera: "Apple iPhone 15 Pro")), ["p1", "p2"])
        XCTAssertEqual(ids(PhotoFilter(camera: "lg-h870")), ["p3"], "case-insensitive, part of the name")
        XCTAssertEqual(ids(PhotoFilter(person: 1)), ["p1"])
    }

    func testFiltersCombineAndApplyOnTopOfAQuery() {
        XCTAssertEqual(ids(PhotoFilter(kind: "photo", year: 2023, camera: "iPhone")), ["p1"])
        XCTAssertEqual(ids(PhotoFilter(year: 2019, undated: true)), [], "no date and a year exclude each other")
        XCTAssertEqual(ids(PhotoFilter(camera: "iPhone"), query: "palermo"), ["p2"])
        var lib = PhotoLibraryState()
        lib.setFavorite(["p3", "p2"], true)
        XCTAssertEqual(ids(PhotoFilter(favorites: true, country: "IT"), library: lib), ["p2"])
        XCTAssertTrue(PhotoFilter().isEmpty)
        XCTAssertFalse(PhotoFilter(camera: "x").isEmpty)
        XCTAssertFalse(PhotoFilter(undated: true).isEmpty)
        XCTAssertEqual(PhotoFilter(kind: "video", year: 2023).activeCount, 2)
    }

    func testFacetsListTheChoicesWithCounts() {
        let f = PhotoFacets(photos: photos)
        XCTAssertEqual(f.years.map(\.value), [2023, 2019])
        XCTAssertEqual(f.years.map(\.count), [2, 1])
        XCTAssertEqual(f.countries.map(\.value), ["IT", "FR"])
        XCTAssertEqual(f.places.map(\.value), ["Nice, FR", "Palermo, IT", "Taormina, IT"])
        XCTAssertEqual(f.cameras.map(\.value), ["Apple iPhone 15 Pro", "LG Electronics LG-H870"])
        XCTAssertEqual(f.cameras.map(\.count), [2, 1])
        XCTAssertEqual(f.undated, 1)
        XCTAssertEqual(f.videos, 1)
    }

    func testSectionsOfAFilteredList() {
        let s = PhotoGrid.sections(photos, indices: [0, 2, 3])
        XCTAssertEqual(s.map(\.title), ["August 2023", "July 2019", "Undated"])
        XCTAssertEqual(s.map(\.indices), [[0], [2], [3]])
    }
}
