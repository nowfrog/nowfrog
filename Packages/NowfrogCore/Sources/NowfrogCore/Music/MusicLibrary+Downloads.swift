import Foundation

/// A download row with its track (SF DownloadRecord).
public struct DownloadRecord: Equatable, Sendable {
    public var track: Track
    public var status: DownloadStatus
    /// Downloaded on its own (not only as part of a collection).
    public var single: Bool
    public var addedAt: Int64
    public var fileName: String?
    public var bytes: Int64?
    public var finishedAt: Int64?
    public init(track: Track, status: DownloadStatus, single: Bool, addedAt: Int64,
                fileName: String? = nil, bytes: Int64? = nil, finishedAt: Int64? = nil) {
        self.track = track; self.status = status; self.single = single; self.addedAt = addedAt
        self.fileName = fileName; self.bytes = bytes; self.finishedAt = finishedAt
    }
}

/// A downloaded collection and its tracks (SF DownloadedCollection); `kind` stays a string as stored.
public struct DownloadedCollection: Equatable, Sendable {
    public var kind: String
    public var id: String
    public var trackIds: [String]
    public var excludedTrackIds: [String]
    public init(kind: String, id: String, trackIds: [String], excludedTrackIds: [String]) {
        self.kind = kind; self.id = id; self.trackIds = trackIds; self.excludedTrackIds = excludedTrackIds
    }
}

/// Downloads and downloaded collections (SF library.ts, v5/v6), same statements. These writes do not bump the
/// library version: screens must not reload on every download step (SF notifies downloads apart); the download
/// indicators follow the downloader's events.
extension MusicLibrary {
    private static let trackCols = "t.id, t.title, t.artists_json, t.artist_id, t.album, t.album_id, t.duration_sec, t.artwork_url"
    private static var downloadSelect: String {
        "SELECT \(trackCols), d.status, d.file_name, d.bytes, d.single, d.added_at, d.finished_at FROM downloads d JOIN tracks t ON t.id = d.track_id"
    }

    private static func rowToDownload(_ r: SQLRow) -> DownloadRecord {
        // an unknown status (should not happen) counts as to download
        let status = DownloadStatus(rawValue: r["status"]?.string ?? "") ?? .queued
        return DownloadRecord(track: rowToTrack(r), status: status, single: (r["single"]?.int ?? 0) != 0,
                              addedAt: r["added_at"]?.int ?? 0, fileName: r["file_name"]?.string,
                              bytes: r["bytes"]?.int, finishedAt: r["finished_at"]?.int)
    }

    public func addDownloads(_ tracks: [Track], single: Bool) async throws {
        let clock = now
        try await db.transaction { db in
            for t in tracks {
                // two clock reads per track as SF (saveTrack, then added_at)
                try Self.upsertTrack(db, t, clock())
                let ts = clock()
                try db.execute("""
                    INSERT INTO downloads (track_id, status, added_at, single) VALUES (?, 'queued', ?, ?)
                    ON CONFLICT(track_id) DO UPDATE SET single = MAX(downloads.single, excluded.single),
                      status = CASE WHEN downloads.status = 'failed' THEN 'queued' ELSE downloads.status END
                    """, [.text(t.id), .int(ts), .int(single ? 1 : 0)])
            }
        }
    }

    public func setDownloadStatus(_ trackId: String, _ status: DownloadStatus, fileName: String? = nil, bytes: Int64? = nil) async throws {
        try await db.execute("""
            UPDATE downloads SET status = ?, file_name = COALESCE(?, file_name), bytes = COALESCE(?, bytes),
              finished_at = CASE WHEN ? = 'done' THEN ? ELSE NULL END
            WHERE track_id = ?
            """, [.text(status.rawValue), Self.opt(fileName), bytes.map { .int($0) } ?? .null, .text(status.rawValue), .int(now()), .text(trackId)])
    }

    public func downloads(status: DownloadStatus? = nil) async throws -> [DownloadRecord] {
        let rows = if let status {
            try await db.query("\(Self.downloadSelect) WHERE d.status = ? ORDER BY d.added_at, d.rowid", [.text(status.rawValue)])
        } else {
            try await db.query("\(Self.downloadSelect) ORDER BY d.added_at, d.rowid")
        }
        return rows.map(Self.rowToDownload)
    }

    public func downloadedBytes() async throws -> Int64 {
        try await db.query("SELECT SUM(bytes) AS total FROM downloads WHERE status = 'done'").first?["total"]?.int ?? 0
    }

    public func download(_ trackId: String) async throws -> DownloadRecord? {
        try await db.query("\(Self.downloadSelect) WHERE d.track_id = ?", [.text(trackId)]).first.map(Self.rowToDownload)
    }

    public func removeDownload(_ trackId: String) async throws {
        try await db.execute("DELETE FROM downloads WHERE track_id = ?", [.text(trackId)])
    }

    public func markCollectionDownloaded(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws {
        let clock = now
        try await db.transaction { db in
            let ts = clock()
            try db.execute("INSERT OR IGNORE INTO collection_downloads (kind, id, added_at) VALUES (?, ?, ?)", [.text(kind.rawValue), .text(id), .int(ts)])
            // exclusions of the tracks that stay are kept; those of removed tracks go with their rows
            let excluded = Set(try db.query("SELECT track_id FROM collection_download_tracks WHERE kind = ? AND id = ? AND excluded = 1",
                                            [.text(kind.rawValue), .text(id)]).compactMap { $0["track_id"]?.string })
            try db.execute("DELETE FROM collection_download_tracks WHERE kind = ? AND id = ?", [.text(kind.rawValue), .text(id)])
            for (i, t) in tracks.enumerated() {
                try Self.upsertTrack(db, t, clock())
                // a track repeated in the playlist counts once, at its first position
                try db.execute("INSERT OR IGNORE INTO collection_download_tracks (kind, id, position, track_id, excluded) VALUES (?, ?, ?, ?, ?)",
                               [.text(kind.rawValue), .text(id), .int(Int64(i)), .text(t.id), .int(excluded.contains(t.id) ? 1 : 0)])
            }
        }
    }

    public func unmarkCollection(_ kind: CollectionKind, _ id: String) async throws {
        // collection_download_tracks follows with ON DELETE CASCADE
        try await db.execute("DELETE FROM collection_downloads WHERE kind = ? AND id = ?", [.text(kind.rawValue), .text(id)])
    }

    public func setTrackExcluded(_ trackId: String, _ excluded: Bool) async throws {
        try await db.execute("UPDATE collection_download_tracks SET excluded = ? WHERE track_id = ?", [.int(excluded ? 1 : 0), .text(trackId)])
    }

    public func isCollectionDownloaded(_ kind: CollectionKind, _ id: String) async throws -> Bool {
        try await !db.query("SELECT 1 AS x FROM collection_downloads WHERE kind = ? AND id = ?", [.text(kind.rawValue), .text(id)]).isEmpty
    }

    public func downloadedCollections() async throws -> [DownloadedCollection] {
        let cols = try await db.query("SELECT kind, id FROM collection_downloads ORDER BY added_at, rowid")
        let tracks = try await db.query("SELECT kind, id, track_id, excluded FROM collection_download_tracks ORDER BY position")
        var out = cols.map { DownloadedCollection(kind: $0["kind"]?.string ?? "", id: $0["id"]?.string ?? "", trackIds: [], excludedTrackIds: []) }
        var index: [String: Int] = [:]
        for (i, c) in out.enumerated() { index["\(c.kind)\u{0}\(c.id)"] = i }
        for t in tracks {
            guard let i = index["\(t["kind"]?.string ?? "")\u{0}\(t["id"]?.string ?? "")"], let tid = t["track_id"]?.string else { continue }
            out[i].trackIds.append(tid)
            if (t["excluded"]?.int ?? 0) != 0 { out[i].excludedTrackIds.append(tid) }
        }
        return out
    }

    /// A downloaded album read without network: saved header, tracks in the saved order; nil when not downloaded or
    /// no longer saved (the sync is about to remove the download).
    public func downloadedAlbumDetail(_ id: String) async throws -> AlbumDetail? {
        guard try await isCollectionDownloaded(.album, id),
              let head = try await db.query("SELECT album_id, title, artists_json, artist_id, year, artwork_url FROM saved_albums WHERE album_id = ?", [.text(id)]).first
        else { return nil }
        let summary = AlbumSummary(id: head["album_id"]?.string ?? "", title: head["title"]?.string ?? "", artists: Self.strings(head["artists_json"]?.string),
                                   artistId: head["artist_id"]?.string, year: head["year"]?.string, artworkUrl: head["artwork_url"]?.string)
        let rows = try await db.query("""
            SELECT \(Self.trackCols) FROM collection_download_tracks c JOIN tracks t ON t.id = c.track_id
            WHERE c.kind = 'album' AND c.id = ? ORDER BY c.position
            """, [.text(id)])
        return AlbumDetail(summary: summary, tracks: rows.map(Self.rowToTrack))
    }
}

/// What the collection sync needs from the downloader (SF SyncDownloader).
public protocol SyncDownloader: Sendable {
    func syncCollection(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws
    func removeCollection(_ kind: CollectionKind, _ id: String) async throws
}

/// Realigns every downloaded collection with the library (SF `syncDownloadedCollections`): tracks added to a
/// downloaded playlist (or to downloaded Liked Songs) download by themselves, removed ones are deleted; a deleted
/// playlist or an album removed from the library loses its download. syncCollection runs only if the track list
/// changed; an error on one collection does not stop the others.
public func syncDownloadedCollections(_ library: MusicLibrary, _ downloader: SyncDownloader,
                                      onError: (Error) -> Void = { _ in }) async {
    let collections: [DownloadedCollection]
    do { collections = try await library.downloadedCollections() } catch { onError(error); return }
    for c in collections {
        do {
            guard let kind = CollectionKind(rawValue: c.kind) else { continue }
            let tracks: [Track]
            switch kind {
            case .album:
                if !(try await library.isAlbumSaved(c.id)) { try await downloader.removeCollection(kind, c.id) }
                continue
            case .liked:
                tracks = try await library.likedTracks()
            case .playlist:
                guard let pid = Int64(c.id), try await library.playlist(pid) != nil else {
                    try await downloader.removeCollection(kind, c.id)
                    continue
                }
                tracks = try await library.playlistTracks(pid)
            }
            if DownloadView.uniqueTrackIds(tracks) != c.trackIds { try await downloader.syncCollection(kind, c.id, tracks) }
        } catch {
            onError(error)
        }
    }
}
