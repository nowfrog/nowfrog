import XCTest
@testable import NowfrogCore

/// Ports of SF `src/core/library/library.test.ts` (likes, playlists, follows, saved albums, dislikes).
final class LibraryM2Tests: XCTestCase {
    final class Tick: @unchecked Sendable { var ms: Int64 = 1_000; func next() -> Int64 { ms += 1; return ms } }

    func lib() async throws -> MusicLibrary {
        let tick = Tick()
        return try await MusicLibrary.open(path: ":memory:", now: { tick.next() })
    }

    func track(_ id: String, artworkUrl: String? = nil, artistId: String? = nil, artists: [String] = ["Artista"]) -> Track {
        Track(id: id, title: "T\(id)", artists: artists, durationSec: 180, artworkUrl: artworkUrl, artistId: artistId)
    }

    func ids(_ t: [Track]) -> [String] { t.map(\.id) }

    func testSetPlaylistCoverAndGetPlaylist() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Viaggio")
        try await l.addToPlaylist(id, [track("a", artworkUrl: "https://img/a")])
        let p0 = try await l.playlist(id)
        XCTAssertEqual(p0, PlaylistSummary(id: id, name: "Viaggio", trackCount: 1, artworkUrls: ["https://img/a"]))
        try await l.setPlaylistCover(id, "covers/playlist-1.jpg")
        let p1 = try await l.playlist(id), list = try await l.listPlaylists()
        XCTAssertEqual(p1?.coverPath, "covers/playlist-1.jpg")
        XCTAssertEqual(list.first?.coverPath, "covers/playlist-1.jpg")
        try await l.setPlaylistCover(id, nil)
        let p2 = try await l.playlist(id), none = try await l.playlist(id + 100)
        XCTAssertNil(p2?.coverPath)
        XCTAssertNil(none)
    }

    func testLikeSavesAndListsFirst() async throws {
        let l = try await lib()
        try await l.like(track("a")); try await l.like(track("b"))
        var liked = try await l.likedTracks()
        XCTAssertEqual(ids(liked), ["b", "a"])
        var isA = try await l.isLiked("a")
        XCTAssertTrue(isA)
        try await l.unlike("a")
        liked = try await l.likedTracks()
        isA = try await l.isLiked("a")
        let likedIds = try await l.likedIds()
        XCTAssertEqual(ids(liked), ["b"]); XCTAssertFalse(isA); XCTAssertEqual(likedIds, ["b"])
    }

    func testLikeTwiceKeepsFirstLikedAt() async throws {
        let l = try await lib()
        try await l.like(track("a")); try await l.like(track("b")); try await l.like(track("a"))
        let liked = try await l.likedTracks()
        XCTAssertEqual(ids(liked), ["b", "a"])
    }

    func testLibrarySongsOnce() async throws {
        let l = try await lib()
        try await l.like(track("b"))
        let p = try await l.createPlaylist("P")
        try await l.addToPlaylist(p, [track("a"), track("b")])
        let songs = try await l.librarySongs()
        XCTAssertEqual(ids(songs).sorted(), ["a", "b"])
        XCTAssertEqual(Set(ids(songs)).count, songs.count)
    }

    func testCreatePlaylistRejectsBlankName() async throws {
        let l = try await lib()
        for name in ["", "   "] {
            do { _ = try await l.createPlaylist(name); XCTFail("accepted \(name.debugDescription)") }
            catch { XCTAssertEqual(error as? LibraryError, .emptyName) }
        }
        let list = try await l.listPlaylists()
        XCTAssertEqual(list, [])
    }

    func testCreatePlaylistTrimsName() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("  Estate  ")
        let p = try await l.playlist(id)
        XCTAssertEqual(p?.name, "Estate")
    }

    func testAddToPlaylistAppendsAndCounts() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Mix")
        try await l.addToPlaylist(id, [track("a", artworkUrl: "u1"), track("b", artworkUrl: "u1"), track("c", artworkUrl: "u2")])
        let tracks = try await l.playlistTracks(id), list = try await l.listPlaylists()
        XCTAssertEqual(ids(tracks), ["a", "b", "c"])
        XCTAssertEqual(list.first?.trackCount, 3)
        XCTAssertEqual(list.first?.name, "Mix")
        XCTAssertEqual(list.first?.artworkUrls, ["u1", "u2"])
    }

    func testArtworkUrlsAtMostFourDistinct() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Mix")
        try await l.addToPlaylist(id, ["1", "2", "3", "4", "5"].map { track($0, artworkUrl: "u\($0)") })
        let list = try await l.listPlaylists()
        XCTAssertEqual(list.first?.artworkUrls, ["u1", "u2", "u3", "u4"])
    }

    func testRemoveSecondOccurrenceOfDuplicate() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Mix")
        try await l.addToPlaylist(id, [track("a"), track("b"), track("a")])
        try await l.removeFromPlaylist(id, position: 2)
        var t = try await l.playlistTracks(id)
        XCTAssertEqual(ids(t), ["a", "b"])
        try await l.movePlaylistTrack(id, from: 1, to: 0)
        t = try await l.playlistTracks(id)
        XCTAssertEqual(ids(t), ["b", "a"])
    }

    func testMovePlaylistTrackForwardAndBack() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Mix")
        try await l.addToPlaylist(id, [track("a"), track("b"), track("c"), track("d")])
        try await l.movePlaylistTrack(id, from: 0, to: 2)
        var t = try await l.playlistTracks(id)
        XCTAssertEqual(ids(t), ["b", "c", "a", "d"])
        try await l.movePlaylistTrack(id, from: 3, to: 0)
        t = try await l.playlistTracks(id)
        XCTAssertEqual(ids(t), ["d", "b", "c", "a"])
    }

    func testOutOfRangeEditsChangeNothing() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Mix")
        try await l.addToPlaylist(id, [track("a"), track("b")])
        try await l.removeFromPlaylist(id, position: 5)
        try await l.movePlaylistTrack(id, from: 0, to: 9)
        let t = try await l.playlistTracks(id)
        XCTAssertEqual(ids(t), ["a", "b"])
    }

    func testDeletePlaylistDeletesItsTracks() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Mix")
        try await l.addToPlaylist(id, [track("a")])
        try await l.deletePlaylist(id)
        let t = try await l.playlistTracks(id), list = try await l.listPlaylists()
        XCTAssertEqual(t, []); XCTAssertEqual(list, [])
    }

    func testRenamePlaylist() async throws {
        let l = try await lib()
        let id = try await l.createPlaylist("Mix")
        try await l.renamePlaylist(id, "Nuovo")
        let list = try await l.listPlaylists()
        XCTAssertEqual(list.first?.name, "Nuovo")
    }

    func testFollowedArtistsAndSavedAlbums() async throws {
        let l = try await lib()
        try await l.followArtist(ArtistSummary(id: "ar1", name: "Uno"))
        try await l.followArtist(ArtistSummary(id: "ar2", name: "Due", artworkUrl: "x"))
        var following = try await l.isFollowing("ar1")
        XCTAssertTrue(following)
        let artists = try await l.followedArtists()
        XCTAssertEqual(artists.map(\.id), ["ar2", "ar1"])
        try await l.unfollowArtist("ar1")
        following = try await l.isFollowing("ar1")
        XCTAssertFalse(following)

        try await l.saveAlbum(AlbumSummary(id: "al1", title: "A1", artists: ["X"]))
        try await l.saveAlbum(AlbumSummary(id: "al2", title: "A2", artists: ["Y", "Z"], artistId: "ar", year: "2020", artworkUrl: "u"))
        let albums = try await l.savedAlbums()
        XCTAssertEqual(albums.map(\.id), ["al2", "al1"])
        XCTAssertEqual(albums.first, AlbumSummary(id: "al2", title: "A2", artists: ["Y", "Z"], artistId: "ar", year: "2020", artworkUrl: "u"))
        var saved = try await l.isAlbumSaved("al1")
        XCTAssertTrue(saved)
        try await l.unsaveAlbum("al1")
        saved = try await l.isAlbumSaved("al1")
        XCTAssertFalse(saved)
    }

    func testDislikeSavesArtistKey() async throws {
        let l = try await lib()
        try await l.dislike(track("a", artistId: "ar9"))
        try await l.dislike(track("b", artists: ["Mina"]))
        let rows = try await l.db.query("SELECT track_id, artist_key FROM dislikes ORDER BY rowid")
        XCTAssertEqual(rows.map { $0["artist_key"]?.string }, ["ar9", "mina"])
        let saved = try await l.track("b")
        XCTAssertNotNil(saved)
    }

    func testDislikeCountAndClear() async throws {
        let l = try await lib()
        try await l.dislike(track("a")); try await l.dislike(track("b"))
        var n = try await l.dislikeCount()
        XCTAssertEqual(n, 2)
        try await l.undislike("a")
        n = try await l.dislikeCount()
        XCTAssertEqual(n, 1)
        try await l.clearDislikes()
        n = try await l.dislikeCount()
        XCTAssertEqual(n, 0)
    }

    func testChangesBumpAfterWrite() async throws {
        let l = try await lib()
        let stream = await l.changes()
        var it = stream.makeAsyncIterator()
        let first = await it.next()
        try await l.like(track("a"))
        let second = await it.next()
        XCTAssertGreaterThan(second ?? 0, first ?? 0)
    }

    func testCollectionCountsDoesNotNeedPlays() async throws {
        let l = try await lib()
        try await l.db.transaction { db in
            for i in 0..<300 {
                try db.execute("INSERT INTO tracks (id, title, artists_json, duration_sec, updated_at) VALUES (?, 't', '[]', 0, 1)", [.text("t\(i)")])
                try db.execute("INSERT INTO liked_tracks (track_id, liked_at) VALUES (?, ?)", [.text("t\(i)"), .int(Int64(i))])
            }
            for i in 0..<5_000 {
                try db.execute("INSERT INTO plays (track_id, started_at, listened_sec, counted, skipped) VALUES (?, ?, 60, 1, 0)", [.text("t\(i % 300)"), .int(Int64(i))])
            }
        }
        _ = try await l.createPlaylist("A")
        let start = Date()
        let c = try await l.collectionCounts()
        XCTAssertEqual(c, CollectionCounts(likes: 300, playlists: 1))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
    }
}

/// Review fixes C1/I4: playlist photo size and the name check the prompts run before closing.
final class PlaylistInputTests: XCTestCase {
    func testPlaylistNameTrimmedOrNil() {
        XCTAssertEqual(MusicLibrary.normalizedPlaylistName("  Estate  "), "Estate")
        XCTAssertNil(MusicLibrary.normalizedPlaylistName("   \n"))
        XCTAssertNil(MusicLibrary.normalizedPlaylistName(""))
    }
    func testCoverPixelSideCapsAt1024() {
        XCTAssertEqual(PlaylistCoverSize.pixelSide(width: 4032, height: 3024), 1024)
        XCTAssertEqual(PlaylistCoverSize.pixelSide(width: 500, height: 800), 500)
        XCTAssertEqual(PlaylistCoverSize.pixelSide(width: 0, height: 800), 1)
    }
}
