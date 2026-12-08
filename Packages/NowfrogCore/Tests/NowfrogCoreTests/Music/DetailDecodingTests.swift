import XCTest
@testable import NowfrogCore

/// Shapes returned by the JS bridge (SF `types.ts`): optional fields may be missing, `similar` may be absent.
final class DetailDecodingTests: XCTestCase {
    func decode<T: Decodable>(_ json: String, _ type: T.Type) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

    func testAlbumDetailMinimal() throws {
        let a = try decode(#"{"id":"MPREb_1","title":"Album","artists":["X"],"tracks":[{"id":"v1","title":"S","artists":["X"],"durationSec":200}]}"#, AlbumDetail.self)
        XCTAssertEqual(a.summary, AlbumSummary(id: "MPREb_1", title: "Album", artists: ["X"]))
        XCTAssertEqual(a.tracks.map(\.id), ["v1"])
    }

    func testAlbumDetailFull() throws {
        let a = try decode(#"{"id":"a","title":"T","artists":["X","Y"],"artistId":"UC1","year":"2024","artworkUrl":"u","kind":"ep","tracks":[]}"#, AlbumDetail.self)
        XCTAssertEqual(a.summary.kind, .ep); XCTAssertEqual(a.summary.year, "2024"); XCTAssertEqual(a.tracks, [])
    }

    func testArtistDetailWithoutSimilarAndMore() throws {
        let a = try decode(#"{"id":"UC1","name":"N","topTracks":[],"albums":[{"id":"a","title":"A","artists":["N"]}],"singles":[]}"#, ArtistDetail.self)
        XCTAssertEqual(a.similar, []); XCTAssertNil(a.albumsMore); XCTAssertNil(a.artworkUrl)
        XCTAssertEqual(a.albums.first?.title, "A")
        XCTAssertEqual(a.summary, ArtistSummary(id: "UC1", name: "N"))
    }

    func testArtistDetailFull() throws {
        let a = try decode(#"{"id":"UC1","name":"N","artworkUrl":"p","topTracks":[{"id":"v","title":"t","artists":["N"],"durationSec":0}],"albums":[],"singles":[],"similar":[{"id":"UC2","name":"M"}],"albumsMore":"ref1","singlesMore":"ref2"}"#, ArtistDetail.self)
        XCTAssertEqual(a.similar.map(\.id), ["UC2"]); XCTAssertEqual(a.albumsMore, "ref1"); XCTAssertEqual(a.singlesMore, "ref2")
        XCTAssertEqual(a.topTracks.first?.durationSec, 0)
    }

    func testRemotePlaylist() throws {
        let p = try decode(#"{"id":"PL1","title":"Hits","subtitle":"YouTube Music","tracks":[]}"#, RemotePlaylistDetail.self)
        XCTAssertEqual(p.summary, RemotePlaylistSummary(id: "PL1", title: "Hits", subtitle: "YouTube Music"))
        let q = try decode(#"{"id":"PL2","title":"X","tracks":[]}"#, RemotePlaylistDetail.self)
        XCTAssertNil(q.summary.subtitle); XCTAssertNil(q.summary.artworkUrl)
    }

    func testCharts() throws {
        let c = try decode(#"{"playlists":[{"id":"PL1","title":"Top 100","artworkUrl":"u"}],"topArtists":[{"id":"UC1","name":"N","artworkUrl":"p"}]}"#, Charts.self)
        XCTAssertEqual(c.playlists, [RemotePlaylistSummary(id: "PL1", title: "Top 100", artworkUrl: "u")])
        XCTAssertEqual(c.topArtists, [ArtistSummary(id: "UC1", name: "N", artworkUrl: "p")])
        let empty = try decode("{}", Charts.self)
        XCTAssertEqual(empty, Charts())
    }

    func testMoodCategoriesAndShelves() throws {
        let m = try decode(#"[{"title":"Chill","params":"p1","group":"mood"},{"title":"Latin","params":"p2","group":"genre"}]"#, [MoodCategory].self)
        XCTAssertEqual(m, [MoodCategory(title: "Chill", params: "p1", group: .mood), MoodCategory(title: "Latin", params: "p2", group: .genre)])
        let s = try decode(#"[{"title":"Featured","playlists":[{"id":"PL1","title":"A","subtitle":"YouTube Music"}]},{"title":"","playlists":[]}]"#, [MoodShelf].self)
        XCTAssertEqual(s, [MoodShelf(title: "Featured", playlists: [RemotePlaylistSummary(id: "PL1", title: "A", subtitle: "YouTube Music")]),
                           MoodShelf(title: "", playlists: [])])
    }
}
