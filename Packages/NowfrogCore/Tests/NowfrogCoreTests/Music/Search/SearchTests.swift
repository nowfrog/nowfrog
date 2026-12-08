import XCTest
@testable import NowfrogCore

/// SF `core/search/*.test.ts` and the cache rules of `state/search.ts`.
final class SearchTests: XCTestCase {
    private func track(_ id: String, _ title: String, _ artists: [String], _ album: String? = nil) -> Track {
        Track(id: id, title: title, artists: artists, album: album, durationSec: 200)
    }
    private func playlist(_ id: Int64, _ name: String) -> PlaylistSummary {
        PlaylistSummary(id: id, name: name, trackCount: 3, artworkUrls: [])
    }
    private var index: LibraryIndex {
        LibraryIndex(
            songs: [
                track("1", "Città vuota", ["Mina"]),
                track("2", "Vice City", ["XXXTENTACION"], "Vice City"),
                track("3", "Riot", ["XXXTENTACION"]),
                track("4", "Saint Pablo", ["Kanye West"], "The Life of Pablo"),
            ],
            albums: [AlbumSummary(id: "a1", title: "The Life of Pablo", artists: ["Kanye West"])],
            artists: [ArtistSummary(id: "r1", name: "Kanye West"), ArtistSummary(id: "r2", name: "XXXTENTACION")],
            playlists: [playlist(1, "Vice City"), playlist(2, "Allenamento")])
    }

    // MARK: librarySearch.test.ts

    func testFoldIgnoresCaseAccentsAndPunctuation() {
        XCTAssertEqual(LibrarySearch.fold("  Città, VUOTA! "), "citta vuota")
        XCTAssertEqual(LibrarySearch.search(index, "citta").songs.map(\.id), ["1"])
        XCTAssertEqual(LibrarySearch.search(index, "CITTÀ").songs.map(\.id), ["1"])
    }

    func testEveryWordMustAppearInAnyFieldAnyOrder() {
        XCTAssertEqual(LibrarySearch.search(index, "riot xxx").songs.map(\.id), ["3"])
        XCTAssertEqual(LibrarySearch.search(index, "life of pablo").songs.map(\.id), ["4"])
        XCTAssertEqual(LibrarySearch.search(index, "pablo kanye").songs.map(\.id), ["4"])
        XCTAssertEqual(LibrarySearch.search(index, "riot kanye").songs, [])
    }

    func testTitlesStartingWithTheQueryComeFirst() {
        XCTAssertEqual(LibrarySearch.search(index, "vice").songs.map(\.id), ["2"])
        XCTAssertEqual(LibrarySearch.search(index, "xxxtentacion").songs.map(\.id), ["2", "3"])
        var other = index
        other.songs = [track("a", "Bella ciao", ["X"]), track("b", "Ciao", ["Y"]), track("c", "Uno", ["Ciao band"])]
        XCTAssertEqual(LibrarySearch.search(other, "ciao").songs.map(\.id), ["b", "a", "c"])
    }

    func testAlbumsArtistsAndPlaylists() {
        XCTAssertEqual(LibrarySearch.search(index, "pablo").albums.map(\.id), ["a1"])
        XCTAssertEqual(LibrarySearch.search(index, "kanye").artists.map(\.id), ["r1"])
        XCTAssertEqual(LibrarySearch.search(index, "kanye").albums.map(\.id), ["a1"])
        XCTAssertEqual(LibrarySearch.search(index, "vice").playlists.map(\.id), [1])
    }

    func testEmptyOrPunctuationOnlyFindsNothing() {
        for q in ["", "   ", "?!"] { XCTAssertTrue(LibrarySearch.search(index, q).isEmpty) }
        XCTAssertTrue(LibrarySearch.search(index, "zzz").isEmpty)
        XCTAssertFalse(LibrarySearch.search(index, "riot").isEmpty)
    }

    // MARK: merge.test.ts

    func testAppendUniqueAddsOnlyNewIds() {
        let a = [ArtistSummary(id: "1", name: ""), ArtistSummary(id: "2", name: "")]
        let more = ["2", "3", "3", "4"].map { ArtistSummary(id: $0, name: "") }
        XCTAssertEqual(SearchMerge.appendUnique(a, more, id: \.id).map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(SearchMerge.appendUnique(a, [ArtistSummary(id: "1", name: "")], id: \.id).map(\.id), ["1", "2"])
    }

    // MARK: normalize.test.ts

    func testNormalizeQuery() {
        XCTAssertNil(SearchQuery.normalize(""))
        XCTAssertNil(SearchQuery.normalize("  "))
        XCTAssertNil(SearchQuery.normalize(" \t\n "))
        XCTAssertEqual(SearchQuery.normalize("  calcutta   paracetamolo "), "calcutta paracetamolo")
        XCTAssertEqual(SearchQuery.normalize("calcutta\t\tparacetamolo"), "calcutta paracetamolo")
        XCTAssertEqual(SearchQuery.normalize("Måneskin"), "Måneskin")
        XCTAssertEqual(SearchQuery.normalize(" Perché  è così "), "Perché è così")
    }

    // MARK: recent.test.ts

    func testRecentSearches() {
        XCTAssertEqual(RecentSearches.add(["a", "b"], "c"), ["c", "a", "b"])
        XCTAssertEqual(RecentSearches.add(["a", "Calcutta", "b"], "calcutta"), ["calcutta", "a", "b"])
        let list = (0..<RecentSearches.max).map { "q\($0)" }
        let next = RecentSearches.add(list, "nuova")
        XCTAssertEqual(next.count, RecentSearches.max)
        XCTAssertEqual(next.first, "nuova")
        XCTAssertFalse(next.contains("q\(RecentSearches.max - 1)"))
        XCTAssertEqual(RecentSearches.add(["a"], "  calcutta   paracetamolo "), ["calcutta paracetamolo", "a"])
        XCTAssertEqual(RecentSearches.add(["a"], "   "), ["a"])
    }

    // MARK: state/search.ts cache

    private func results(_ songs: [String]) -> SearchResults {
        SearchResults(songs: songs.map { track($0, $0, ["x"]) }, albums: [], artists: [], playlists: [])
    }

    func testCacheKeepsTheLast30Queries() {
        var cache = SearchCache()
        for i in 0..<31 { cache.remember("q\(i)", results(["\(i)"])) }
        XCTAssertNil(cache.results("q0"))
        XCTAssertEqual(cache.results("q30")?.songs.map(\.id), ["30"])
        // a hit moves the query to the newest place
        _ = cache.results("q1")
        cache.remember("q31", results([]))
        XCTAssertNotNil(cache.results("q1"))
        XCTAssertNil(cache.results("q2"))
    }

    func testMorePagesMergeWithoutDuplicatesAndRememberHasMore() {
        var cache = SearchCache()
        cache.remember("q", results(["1", "2"]))
        XCTAssertTrue(cache.canLoadMore("q", .songs))
        XCTAssertFalse(cache.canLoadMore("q", .albums), "nothing to continue for an empty category")
        XCTAssertFalse(cache.canLoadMore("other", .songs))
        let merged = cache.addPage("q", .songs, SearchResults(songs: [track("2", "", []), track("3", "", [])], albums: [], artists: [], playlists: []), hasMore: false)
        XCTAssertEqual(merged?.songs.map(\.id), ["1", "2", "3"])
        XCTAssertFalse(cache.canLoadMore("q", .songs))
    }

    func testSearchResultsDecodeFromTheBridge() throws {
        let json = #"{"songs":[{"id":"v","title":"T","artists":["A"],"durationSec":3}],"albums":[{"id":"a","title":"Al","artists":["A"],"year":"2020"}],"artists":[{"id":"r","name":"A"}],"playlists":[{"id":"VLp","title":"P","subtitle":"YouTube Music"}]}"#
        let r = try JSONDecoder().decode(SearchResults.self, from: Data(json.utf8))
        XCTAssertEqual(r.songs.first?.id, "v")
        XCTAssertEqual(r.albums.first?.year, "2020")
        XCTAssertEqual(r.artists.first?.name, "A")
        XCTAssertEqual(r.playlists.first?.subtitle, "YouTube Music")
        let page = #"{"items":[{"id":"r2","name":"B"}],"hasMore":true}"#
        let p = try JSONDecoder().decode(SearchResults.Page.self, from: Data(page.utf8))
        XCTAssertTrue(p.hasMore)
        XCTAssertEqual(p.items, .artists([ArtistSummary(id: "r2", name: "B")]))
    }
}
