import XCTest
@testable import NowfrogCore

/// SF `core/music/credit.ts` and the release subtitle of `discography/[id].tsx`.
final class CreditTests: XCTestCase {
    private let artist = (id: "UC1", name: "Calcutta")

    func testAnAlbumWithoutArtistsTakesThePageArtist() {
        let a = AlbumSummary(id: "a", title: "Evergreen", artists: [])
        let c = a.withArtistCredit(id: artist.id, name: artist.name)
        XCTAssertEqual(c.artists, ["Calcutta"])
        XCTAssertEqual(c.artistId, "UC1")
    }

    func testTheIdIsAddedOnlyWhenTheNameMatches() {
        let same = AlbumSummary(id: "a", title: "T", artists: ["Calcutta"])
        XCTAssertEqual(same.withArtistCredit(id: artist.id, name: artist.name).artistId, "UC1")
        let other = AlbumSummary(id: "a", title: "T", artists: ["Altro"])
        XCTAssertEqual(other.withArtistCredit(id: artist.id, name: artist.name), other)
        let known = AlbumSummary(id: "a", title: "T", artists: ["Calcutta"], artistId: "UC9")
        XCTAssertEqual(known.withArtistCredit(id: artist.id, name: artist.name), known)
    }

    func testWithoutANameNothingChanges() {
        let a = AlbumSummary(id: "a", title: "T", artists: [])
        XCTAssertEqual(a.withArtistCredit(id: "UC1", name: nil), a)
        XCTAssertEqual(a.withArtistCredit(id: "UC1", name: ""), a)
    }

    func testReleaseSubtitle() {
        let tr = italian
        XCTAssertEqual(AlbumSummary(id: "a", title: "", artists: [], year: "2018", kind: .single).releaseSubtitle(tr), "Singolo · 2018")
        XCTAssertEqual(AlbumSummary(id: "a", title: "", artists: [], kind: .ep).releaseSubtitle(tr), "EP")
        XCTAssertEqual(AlbumSummary(id: "a", title: "", artists: [], year: "2020", kind: .album).releaseSubtitle(tr), "2020")
        XCTAssertNil(AlbumSummary(id: "a", title: "", artists: []).releaseSubtitle(tr))
    }
}
