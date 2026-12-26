import Foundation
import XCTest
@testable import NowfrogCore

/// The app's side of Claude's `music.*` commands, over a real (in-memory) library: canned YouTube results, recorded
/// downloads.
actor FakeMusic: MusicCommanding {
    private var lib: MusicLibrary?
    var songs: [String: [Track]] = [:]
    var albums: [AlbumSummary] = []
    var artists: [ArtistSummary] = []
    var albumSongs: [String: [Track]] = [:]
    private(set) var singleDownloads: [[Track]] = []
    private(set) var collections: [(CollectionKind, String, [String])] = []
    private(set) var queries: [String] = []

    func library() async throws -> MusicLibrary {
        if let lib { return lib }
        let made = try await MusicLibrary.open(path: ":memory:", now: { 1_000 })
        lib = made
        return made
    }

    func setSongs(_ query: String, _ list: [Track]) { songs[query] = list }
    func setAlbums(_ list: [AlbumSummary], tracks: [String: [Track]] = [:]) { albums = list; albumSongs = tracks }
    func setArtists(_ list: [ArtistSummary]) { artists = list }

    func searchSongs(_ query: String) async throws -> [Track] {
        queries.append(query)
        return songs[query] ?? []
    }

    func searchAlbums(_ query: String) async throws -> [AlbumSummary] { albums }
    func searchArtists(_ query: String) async throws -> [ArtistSummary] { artists }
    func albumTracks(_ albumId: String) async throws -> [Track] { albumSongs[albumId] ?? [] }
    func download(tracks: [Track]) async throws { singleDownloads.append(tracks) }
    func download(collection: CollectionKind, id: String, tracks: [Track]) async throws {
        collections.append((collection, id, tracks.map(\.id)))
    }

    /// The photos set, as (playlist id, the cover it replaced, the bytes); "IMG…" data is an image, anything else is not.
    private(set) var covers: [(Int64, String?, Data)] = []
    func setPlaylistCover(_ playlist: PlaylistSummary, photo: Data) async throws {
        guard String(decoding: photo, as: UTF8.self).hasPrefix("IMG") else {
            throw ClaudeCommandError.failed("the photo is not an image nowfrog can read")
        }
        covers.append((playlist.id, playlist.coverPath, photo))
        try await library().setPlaylistCover(playlist.id, "covers/playlist-\(playlist.id)-\(covers.count).jpg")
    }
}

final class ClaudeCommandMusicTests: XCTestCase {
    private let bohemian = Track(id: "fJ9rUzIMcZQ", title: "Bohemian Rhapsody", artists: ["Queen"], durationSec: 355)
    private let live = Track(id: "BSTsnWoslP4", title: "Bohemian Rhapsody (Live Aid)", artists: ["Queen"], durationSec: 300)
    private let cover = Track(id: "coverAAAAAA", title: "Bohemian Rhapsody", artists: ["Panic! At The Disco"], durationSec: 360)

    private func json(_ t: Track) -> String {
        #"{"id":"\#(t.id)","title":"\#(t.title)","artists":["\#(t.artists.joined(separator: "\",\""))"],"durationSec":\#(t.durationSec)}"#
    }

    // MARK: matching

    func testTheMatcherPrefersTheSameTitleByTheWantedArtist() {
        let results = [cover, live, bohemian]
        XCTAssertEqual(MusicCommandMatch.bestTrack(results, title: "Bohemian Rhapsody", artists: ["Queen"])?.id, bohemian.id)
        XCTAssertEqual(MusicCommandMatch.bestTrack(results, title: "bohemian rhapsody", artists: [])?.id, cover.id)
        XCTAssertEqual(MusicCommandMatch.bestTrack([live, cover], title: "Bohemian Rhapsody", artists: ["queen"])?.id, live.id)
        XCTAssertNil(MusicCommandMatch.bestTrack(results, title: "Bohemian Rhapsody", artists: ["Michael Jackson"]))
        XCTAssertNil(MusicCommandMatch.bestTrack(results, title: "Thriller", artists: []))
    }

    func testTheMatcherReadsArtistListsAndVersionTails() {
        XCTAssertEqual(MusicCommandMatch.artistNames("Queen & David Bowie"), ["queen", "david bowie"])
        XCTAssertEqual(MusicCommandMatch.artistNames("A feat. B, C"), ["a", "b", "c"])
        XCTAssertTrue(MusicCommandMatch.artistMatches(["David Bowie"], ["Queen", "David Bowie"]))
        XCTAssertTrue(MusicCommandMatch.artistMatches(["Queen & David Bowie"], ["Queen"]))
        XCTAssertEqual(MusicCommandMatch.titleScore("Under Pressure", "Under Pressure"), 3)
        XCTAssertEqual(MusicCommandMatch.titleScore("Under Pressure", "Under Pressure - Remastered 2011"), 2)
        XCTAssertEqual(MusicCommandMatch.titleScore("Pressure", "Under Pressure (Live)"), 1)
        XCTAssertEqual(MusicCommandMatch.titleScore("Pressure", "Radio Ga Ga"), 0)
        let artists = [ArtistSummary(id: "UC1", name: "Queen Naija"), ArtistSummary(id: "UC2", name: "Queen")]
        XCTAssertEqual(MusicCommandMatch.bestArtist(artists, name: "queen")?.id, "UC2")
    }

    // MARK: commands

    func testLikeByIdAndByNameRecordsWhatWasPicked() async throws {
        let env = try makeCommandEnv(self)
        await env.music.setSongs("Bohemian Rhapsody Queen", [cover, bohemian])
        await env.applied(command("music.like", #"{"tracks":[\#(json(live))]}"#))
        let r = await env.applied(command("music.like", #"{"tracks":[{"title":"Bohemian Rhapsody","artists":["Queen"]},{"title":"Nope","artists":[]}]}"#))
        XCTAssertEqual(r.message, "picked “Bohemian Rhapsody” by Queen → “Bohemian Rhapsody” by Queen (id fJ9rUzIMcZQ). not found: “Nope”")
        let lib = try await env.music.library()
        let liked = try await lib.likedTracks().map(\.id)
        XCTAssertEqual(Set(liked), [live.id, bohemian.id])
        let again = await env.applied(command("music.like", #"{"tracks":[\#(json(live))]}"#))
        XCTAssertEqual(again.message, "1 already liked")
        let none = await env.apply(command("music.like", #"{"tracks":[{"title":"Nope"}]}"#))
        XCTAssertEqual(none.status, .failed)
        XCTAssertEqual(none.message, "No song found for “Nope”")

        await env.applied(command("music.unlike", #"{"trackIds":["\#(live.id)"]}"#))
        let left = try await lib.likedIds()
        XCTAssertEqual(left, [bohemian.id])
    }

    func testPlaylistsCreatedByClaudeAreFoundByTheirRef() async throws {
        let env = try makeCommandEnv(self)
        let ref = UUID().uuidString.lowercased()
        let create = command("music.playlist_create", #"{"playlistRef":"\#(ref)","name":" Gym ","tracks":[\#(json(bohemian))]}"#)
        await env.applied(create)
        // the same command again (ledger lost): no second playlist
        var replay = create
        replay.id = UUID().uuidString
        let r = await env.applied(replay)
        XCTAssertEqual(r.message, "already created")
        await env.applied(command("music.playlist_add", #"{"playlistRef":"\#(ref)","tracks":[\#(json(live)),\#(json(bohemian))]}"#))
        await env.applied(command("music.playlist_rename", #"{"playlistRef":"\#(ref)","name":"Gym 2"}"#))
        let lib = try await env.music.library()
        let lists = try await lib.listPlaylists()
        XCTAssertEqual(lists.map(\.name), ["Gym 2"])
        let id = lists[0].id
        let tracks = try await lib.playlistTracks(id).map(\.id)
        XCTAssertEqual(tracks, [bohemian.id, live.id, bohemian.id])
        // every copy goes
        await env.applied(command("music.playlist_remove", #"{"playlistId":\#(id),"trackIds":["\#(bohemian.id)"]}"#))
        let after = try await lib.playlistTracks(id).map(\.id)
        XCTAssertEqual(after, [live.id])
        let unknown = await env.apply(command("music.playlist_add", #"{"playlistRef":"\#(UUID())","tracks":[\#(json(live))]}"#))
        XCTAssertEqual(unknown.status, .failed)
        XCTAssertEqual(unknown.message, "That playlist was never created on this iPhone")
        let gone = await env.apply(command("music.playlist_rename", #"{"playlistId":999,"name":"x"}"#))
        XCTAssertEqual(gone.message, "playlist not found")
    }

    func testDeleteOnlyThePlaylistAndreaConfirmed() async throws {
        let env = try makeCommandEnv(self)
        let lib = try await env.music.library()
        let id = try await lib.createPlaylist("Road trip")
        let r = await env.apply(command("music.playlist_delete", #"{"playlistId":\#(id),"name":"Old name"}"#))
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "The playlist is now called “Road trip”, not “Old name”: not deleted")
        await env.applied(command("music.playlist_delete", #"{"playlistId":\#(id),"name":"road trip"}"#))
        let left = try await lib.listPlaylists()
        XCTAssertEqual(left.count, 0)
    }

    func testArtistsAndAlbumsByIdOrName() async throws {
        let env = try makeCommandEnv(self)
        await env.music.setArtists([ArtistSummary(id: "UCnaija", name: "Queen Naija"), ArtistSummary(id: "UCqueen", name: "Queen")])
        let f = await env.applied(command("music.artist_follow", #"{"artist":{"name":"queen"}}"#))
        XCTAssertEqual(f.message, "picked “queen” → Queen (id UCqueen)")
        await env.applied(command("music.artist_follow", #"{"artist":{"id":"UCbowie","name":"David Bowie"}}"#))
        let lib = try await env.music.library()
        let followed = try await lib.followedArtists().map(\.id)
        XCTAssertEqual(Set(followed), ["UCqueen", "UCbowie"])
        await env.applied(command("music.artist_unfollow", #"{"artistId":"UCqueen","name":"Queen"}"#))
        let u = await env.applied(command("music.artist_unfollow", #"{"artistId":"UCqueen"}"#))
        XCTAssertEqual(u.message, "already not followed")

        await env.music.setAlbums([AlbumSummary(id: "MPREjazz", title: "Jazz", artists: ["Queen"], year: "1978")])
        let s = await env.applied(command("music.album_save", #"{"album":{"title":"Jazz","artists":["Queen"]}}"#))
        XCTAssertEqual(s.message, "picked “Jazz” by Queen → “Jazz” by Queen (id MPREjazz)")
        let years = try await lib.savedAlbums().map(\.year)
        XCTAssertEqual(years, ["1978"])
        let miss = await env.apply(command("music.album_save", #"{"album":{"title":"Innuendo","artists":["Queen"]}}"#))
        XCTAssertEqual(miss.message, "No album found for “Innuendo” by Queen")
        await env.applied(command("music.album_remove", #"{"albumId":"MPREjazz","title":"Jazz"}"#))
        let savedLeft = try await lib.savedAlbums()
        XCTAssertEqual(savedLeft.count, 0)
    }

    func testDownloads() async throws {
        let env = try makeCommandEnv(self)
        let lib = try await env.music.library()
        try await lib.like(bohemian)
        let id = try await lib.createPlaylist("Road trip")
        try await lib.addToPlaylist(id, [live])
        await env.music.setAlbums([AlbumSummary(id: "MPREopera", title: "A Night at the Opera", artists: ["Queen"])],
                                  tracks: ["MPREopera": [bohemian]])
        await env.applied(command("music.download", #"{"liked":true}"#))
        await env.applied(command("music.download", #"{"playlistId":\#(id)}"#))
        await env.applied(command("music.download", #"{"album":{"id":"MPREopera","title":"A Night at the Opera","artists":["Queen"]}}"#))
        await env.applied(command("music.download", #"{"tracks":[\#(json(cover))]}"#))
        let c = await env.music.collections
        XCTAssertEqual(c.map(\.0), [.liked, .playlist, .album])
        XCTAssertEqual(c.map(\.1), [DownloadView.likedCollectionId, String(id), "MPREopera"])
        XCTAssertEqual(c.map(\.2), [[bohemian.id], [live.id], [bohemian.id]])
        // as the album page: the downloaded album is saved first
        let saved = try await lib.isAlbumSaved("MPREopera")
        XCTAssertTrue(saved)
        let singles = await env.music.singleDownloads
        XCTAssertEqual(singles.map { $0.map(\.id) }, [[cover.id]])
        let empty = await env.apply(command("music.download", "{}"))
        XCTAssertEqual(empty.message, "Nothing to download")
    }
}
