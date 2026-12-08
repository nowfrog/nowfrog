import XCTest
@testable import NowfrogCore

/// SF `library.test.ts` (v4 lyrics cache, v5 downloads, v6 excluded tracks) and `downloads/sync.test.ts`.
final class LibraryDownloadsTests: XCTestCase {
    final class Tick: @unchecked Sendable { var ms: Int64; init(_ ms: Int64) { self.ms = ms }; func next() -> Int64 { ms += 1; return ms } }

    func lib(start: Int64 = 10_000) async throws -> MusicLibrary {
        let tick = Tick(start)
        return try await MusicLibrary.open(path: ":memory:", now: { tick.next() })
    }

    func track(_ id: String, album: String? = nil, albumId: String? = nil) -> Track {
        Track(id: id, title: "Titolo \(id)", artists: ["Artista \(id)"], album: album, durationSec: 200, albumId: albumId)
    }

    // MARK: lyrics cache

    func testNoCacheIsNil() async throws {
        let l = try await lib()
        let none = try await l.cachedLyrics("x")
        XCTAssertNil(none)
    }

    func testSavesAndReadsEveryKind() async throws {
        let fixed = try await MusicLibrary.open(path: ":memory:", now: { 5_000 })
        let cases: [Lyrics] = [
            .synced([LyricLine(timeMs: 1000, text: "a"), LyricLine(timeMs: 2000, text: "")]),
            .plain("riga 1\nriga 2"), .instrumental, .none,
        ]
        for (i, lyrics) in cases.enumerated() {
            try await fixed.saveLyrics("t\(i)", lyrics)
            let got = try await fixed.cachedLyrics("t\(i)")
            XCTAssertEqual(got, CachedLyrics(lyrics: lyrics, fetchedAt: 5_000))
        }
    }

    func testSavingAgainReplaces() async throws {
        let l = try await lib()
        try await l.saveLyrics("t", .none)
        try await l.saveLyrics("t", .plain("x"))
        let got = try await l.cachedLyrics("t")
        XCTAssertEqual(got?.lyrics, .plain("x"))
        XCTAssertEqual(got?.fetchedAt, 10_002)
    }

    func testCorruptRowsAreAbsent() async throws {
        let l = try await lib()
        let rows: [(String, String, String?)] = [
            ("a", "synced", "{non json"), ("b", "synced", "{\"x\":1}"), ("c", "synced", "[{\"timeMs\":\"1\",\"text\":\"a\"}]"),
            ("d", "synced", nil), ("h", "synced", "[{\"timeMs\":1e300,\"text\":\"a\"}]"), ("e", "plain", "123"), ("f", "plain", nil), ("g", "boh", nil),
        ]
        for (id, kind, payload) in rows {
            try await l.db.execute("INSERT INTO lyrics_cache (track_id, kind, payload, fetched_at) VALUES (?, ?, ?, 1)",
                                   [.text(id), .text(kind), payload.map { .text($0) } ?? .null])
        }
        for (id, _, _) in rows {
            let got = try await l.cachedLyrics(id)
            XCTAssertNil(got, id)
        }
        try await l.saveLyrics("a", .plain("ok"))
        let fixed = try await l.cachedLyrics("a")
        XCTAssertEqual(fixed?.lyrics, .plain("ok"))
    }

    func testSyncedPayloadIsSFJson() async throws {
        let l = try await lib()
        try await l.saveLyrics("t", .synced([LyricLine(timeMs: 1500, text: "ciao")]))
        let row = try await l.db.query("SELECT kind, payload FROM lyrics_cache").first
        XCTAssertEqual(row?["kind"]?.string, "synced")
        let decoded = try JSONSerialization.jsonObject(with: Data((row?["payload"]?.string ?? "").utf8)) as? [[String: Any]]
        XCTAssertEqual(decoded?.first?["timeMs"] as? Double, 1500)
        XCTAssertEqual(decoded?.first?["text"] as? String, "ciao")
        try await l.saveLyrics("p", .plain("x\"y"))
        let plain = try await l.db.query("SELECT payload FROM lyrics_cache WHERE track_id = 'p'").first
        XCTAssertEqual(plain?["payload"]?.string, "\"x\\\"y\"")
    }

    // MARK: downloads

    func testAddDownloadsQueuesAndGetDownloadReads() async throws {
        let l = try await lib()
        try await l.addDownloads([track("a"), track("b")], single: true)
        let saved = try await l.track("a")
        XCTAssertEqual(saved?.title, "Titolo a")
        let a = try await l.download("a")
        XCTAssertEqual(a, DownloadRecord(track: track("a"), status: .queued, single: true, addedAt: 10_002))
        let none = try await l.download("zz")
        XCTAssertNil(none)
        let queued = try await l.downloads(status: .queued)
        XCTAssertEqual(queued.map(\.track.id), ["a", "b"])
    }

    func testSetDownloadStatusAndBytes() async throws {
        let l = try await lib()
        try await l.addDownloads([track("a"), track("b"), track("c")], single: false)
        try await l.setDownloadStatus("a", .downloading)
        try await l.setDownloadStatus("a", .done, fileName: "a.m4a", bytes: 1_000)
        try await l.setDownloadStatus("b", .done, fileName: "b.m4a", bytes: 500)
        try await l.setDownloadStatus("c", .failed)
        var bytes = try await l.downloadedBytes()
        XCTAssertEqual(bytes, 1_500)
        let a = try await l.download("a")
        XCTAssertEqual(a?.status, .done)
        XCTAssertEqual(a?.fileName, "a.m4a")
        XCTAssertEqual(a?.bytes, 1_000)
        XCTAssertGreaterThan(a?.finishedAt ?? 0, a?.addedAt ?? .max)
        let done = try await l.downloads(status: .done)
        XCTAssertEqual(done.map(\.track.id), ["a", "b"])
        let all = try await l.downloads()
        XCTAssertEqual(all.map(\.status), [.done, .done, .failed])
        try await l.setDownloadStatus("a", .queued)
        let requeued = try await l.download("a")
        XCTAssertNil(requeued?.finishedAt)
        try await l.setDownloadStatus("zz", .done, fileName: "zz.m4a", bytes: 1)
        let zz = try await l.download("zz")
        XCTAssertNil(zz)
        bytes = try await l.downloadedBytes()
        XCTAssertEqual(bytes, 500)
    }

    func testAddDownloadsOnExistingRows() async throws {
        let l = try await lib()
        try await l.addDownloads([track("a"), track("b"), track("c")], single: true)
        try await l.setDownloadStatus("b", .failed)
        try await l.setDownloadStatus("c", .done, fileName: "c.m4a", bytes: 3)
        try await l.addDownloads([track("a"), track("b"), track("c")], single: false)
        let a = try await l.download("a"), b = try await l.download("b"), c = try await l.download("c")
        XCTAssertEqual(a?.single, true)
        XCTAssertEqual(b?.status, .queued)
        XCTAssertEqual(c?.status, .done)
        try await l.addDownloads([track("d")], single: false)
        try await l.addDownloads([track("d")], single: true)
        let d = try await l.download("d")
        XCTAssertEqual(d?.single, true)
    }

    func testUnknownStatusReadsAsQueued() async throws {
        let l = try await lib()
        try await l.addDownloads([track("a")], single: true)
        try await l.db.execute("UPDATE downloads SET status = 'boh'")
        let a = try await l.download("a")
        XCTAssertEqual(a?.status, .queued)
    }

    func testRemoveDownload() async throws {
        let l = try await lib()
        try await l.addDownloads([track("a")], single: true)
        try await l.removeDownload("a")
        let a = try await l.download("a")
        XCTAssertNil(a)
        try await l.removeDownload("a")
    }

    // MARK: collections

    func testMarkCollectionsAndUnmark() async throws {
        let l = try await lib()
        var marked = try await l.isCollectionDownloaded(.playlist, "3")
        XCTAssertFalse(marked)
        try await l.markCollectionDownloaded(.playlist, "3", [track("a"), track("b")])
        try await l.markCollectionDownloaded(.album, "X", [track("b")])
        marked = try await l.isCollectionDownloaded(.playlist, "3")
        XCTAssertTrue(marked)
        let saved = try await l.track("a")
        XCTAssertEqual(saved?.id, "a")
        var cols = try await l.downloadedCollections()
        XCTAssertEqual(cols, [
            DownloadedCollection(kind: "playlist", id: "3", trackIds: ["a", "b"], excludedTrackIds: []),
            DownloadedCollection(kind: "album", id: "X", trackIds: ["b"], excludedTrackIds: []),
        ])
        try await l.markCollectionDownloaded(.playlist, "3", [track("c"), track("a")])
        cols = try await l.downloadedCollections()
        XCTAssertEqual(cols.first, DownloadedCollection(kind: "playlist", id: "3", trackIds: ["c", "a"], excludedTrackIds: []))
        try await l.unmarkCollection(.playlist, "3")
        marked = try await l.isCollectionDownloaded(.playlist, "3")
        XCTAssertFalse(marked)
        let left = try await l.db.query("SELECT * FROM collection_download_tracks WHERE kind = 'playlist'")
        XCTAssertEqual(left.count, 0)
        cols = try await l.downloadedCollections()
        XCTAssertEqual(cols, [DownloadedCollection(kind: "album", id: "X", trackIds: ["b"], excludedTrackIds: [])])
    }

    func testRepeatedTrackCountsOnceAtFirstPosition() async throws {
        let l = try await lib()
        try await l.markCollectionDownloaded(.playlist, "1", [track("a"), track("b"), track("a")])
        let cols = try await l.downloadedCollections()
        XCTAssertEqual(cols.first?.trackIds, ["a", "b"])
    }

    func testDownloadedAlbumDetail() async throws {
        let l = try await lib()
        let album = AlbumSummary(id: "X", title: "Disco", artists: ["Gruppo"], artistId: "UC1", year: "2020", artworkUrl: "https://img/x")
        var detail = try await l.downloadedAlbumDetail("X")
        XCTAssertNil(detail)
        try await l.saveAlbum(album)
        detail = try await l.downloadedAlbumDetail("X")
        XCTAssertNil(detail)
        let c = track("c", album: "Disco", albumId: "X"), a = track("a", album: "Disco", albumId: "X")
        try await l.markCollectionDownloaded(.album, "X", [c, a])
        detail = try await l.downloadedAlbumDetail("X")
        XCTAssertEqual(detail, AlbumDetail(summary: album, tracks: [c, a]))
        try await l.unsaveAlbum("X")
        detail = try await l.downloadedAlbumDetail("X")
        XCTAssertNil(detail)
        detail = try await l.downloadedAlbumDetail("nessuno")
        XCTAssertNil(detail)
    }

    func testSetTrackExcludedEverywhere() async throws {
        let l = try await lib()
        try await l.markCollectionDownloaded(.album, "X", [track("a"), track("b")])
        try await l.markCollectionDownloaded(.playlist, "1", [track("b"), track("c")])
        try await l.setTrackExcluded("b", true)
        var cols = try await l.downloadedCollections()
        XCTAssertEqual(cols, [
            DownloadedCollection(kind: "album", id: "X", trackIds: ["a", "b"], excludedTrackIds: ["b"]),
            DownloadedCollection(kind: "playlist", id: "1", trackIds: ["b", "c"], excludedTrackIds: ["b"]),
        ])
        try await l.setTrackExcluded("b", false)
        cols = try await l.downloadedCollections()
        XCTAssertEqual(cols.map(\.excludedTrackIds), [[], []])
        try await l.setTrackExcluded("nessuno", true)
    }

    func testMarkKeepsExclusionsOfRemainingTracks() async throws {
        let l = try await lib()
        try await l.markCollectionDownloaded(.playlist, "1", [track("a"), track("b"), track("c")])
        try await l.setTrackExcluded("b", true)
        try await l.setTrackExcluded("c", true)
        try await l.markCollectionDownloaded(.playlist, "1", [track("n"), track("b"), track("a")])
        var cols = try await l.downloadedCollections()
        XCTAssertEqual(cols, [DownloadedCollection(kind: "playlist", id: "1", trackIds: ["n", "b", "a"], excludedTrackIds: ["b"])])
        try await l.markCollectionDownloaded(.playlist, "1", [track("n"), track("b"), track("a"), track("c")])
        cols = try await l.downloadedCollections()
        XCTAssertEqual(cols.first?.excludedTrackIds, ["b"])
    }

    func testUnmarkDropsExclusions() async throws {
        let l = try await lib()
        try await l.markCollectionDownloaded(.album, "X", [track("a"), track("b")])
        try await l.setTrackExcluded("a", true)
        try await l.unmarkCollection(.album, "X")
        let left = try await l.db.query("SELECT * FROM collection_download_tracks")
        XCTAssertEqual(left.count, 0)
        try await l.markCollectionDownloaded(.album, "X", [track("a"), track("b")])
        let cols = try await l.downloadedCollections()
        XCTAssertEqual(cols.first?.excludedTrackIds, [])
    }
}

/// SF `downloads/sync.test.ts` (syncDownloadedCollections).
final class SyncDownloadedCollectionsTests: XCTestCase {
    final class Recorder: SyncDownloader, @unchecked Sendable {
        let lib: MusicLibrary
        var calls: [String] = []
        var syncCount = 0
        var failNextSync = false
        init(_ lib: MusicLibrary) { self.lib = lib }
        func syncCollection(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws {
            syncCount += 1
            if failNextSync { failNextSync = false; throw DownloadError(kind: .error, message: "disco pieno") }
            calls.append("sync \(kind.rawValue):\(id) \(tracks.map(\.id).joined(separator: ","))")
            try await lib.markCollectionDownloaded(kind, id, tracks)
        }
        func removeCollection(_ kind: CollectionKind, _ id: String) async throws {
            calls.append("remove \(kind.rawValue):\(id)")
            try await lib.unmarkCollection(kind, id)
        }
    }

    func setup() async throws -> (MusicLibrary, Recorder) {
        let l = try await MusicLibrary.open(path: ":memory:")
        return (l, Recorder(l))
    }

    func track(_ id: String) -> Track { Track(id: id, title: "Titolo \(id)", artists: ["Artista \(id)"], durationSec: 200) }

    func testNothingDownloaded() async throws {
        let (l, d) = try await setup()
        try await l.like(track("a"))
        await syncDownloadedCollections(l, d)
        XCTAssertEqual(d.calls, [])
    }

    func testLikedNewTrackIsQueuedNoWriteWithoutChanges() async throws {
        let (l, d) = try await setup()
        try await l.like(track("a"))
        try await l.markCollectionDownloaded(.liked, "liked", try await l.likedTracks())
        await syncDownloadedCollections(l, d)
        XCTAssertEqual(d.calls, [])
        try await l.like(track("b"))
        await syncDownloadedCollections(l, d)
        XCTAssertEqual(d.calls, ["sync liked:liked b,a"])
        await syncDownloadedCollections(l, d)
        XCTAssertEqual(d.calls.count, 1)
    }

    func testPlaylistAddedRemovedDuplicatesDoNotCount() async throws {
        let (l, d) = try await setup()
        let id = try await l.createPlaylist("Viaggio")
        try await l.addToPlaylist(id, [track("a"), track("b")])
        try await l.markCollectionDownloaded(.playlist, String(id), try await l.playlistTracks(id))
        try await l.addToPlaylist(id, [track("a")])
        await syncDownloadedCollections(l, d)
        XCTAssertEqual(d.calls, [])
        try await l.addToPlaylist(id, [track("c")])
        try await l.removeFromPlaylist(id, position: 0)
        await syncDownloadedCollections(l, d)
        XCTAssertEqual(d.calls, ["sync playlist:\(id) b,a,c"])
    }

    func testDeletedPlaylistAndUnsavedAlbumLoseDownload() async throws {
        let (l, d) = try await setup()
        let id = try await l.createPlaylist("Vecchia")
        try await l.addToPlaylist(id, [track("a")])
        try await l.markCollectionDownloaded(.playlist, String(id), [track("a")])
        try await l.saveAlbum(AlbumSummary(id: "X", title: "Album", artists: ["Artista"]))
        try await l.markCollectionDownloaded(.album, "X", [track("b")])
        try await l.markCollectionDownloaded(.album, "Y", [track("c")])
        try await l.saveAlbum(AlbumSummary(id: "Y", title: "Altro", artists: ["Artista"]))
        try await l.deletePlaylist(id)
        try await l.unsaveAlbum("X")
        await syncDownloadedCollections(l, d)
        XCTAssertEqual(d.calls.sorted(), ["remove album:X", "remove playlist:\(id)"])
    }

    func testErrorOnOneDoesNotStopOthers() async throws {
        let (l, d) = try await setup()
        try await l.like(track("a"))
        try await l.markCollectionDownloaded(.liked, "liked", [])
        let id = try await l.createPlaylist("P")
        try await l.addToPlaylist(id, [track("b")])
        try await l.markCollectionDownloaded(.playlist, String(id), [])
        d.failNextSync = true
        let errors = CallCounter()
        await syncDownloadedCollections(l, d) { _ in errors.add() }
        XCTAssertEqual(errors.value, 1)
        XCTAssertEqual(d.syncCount, 2)
    }
}
