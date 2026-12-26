import Foundation
import NowfrogCore

/// Claude's `music.*` commands: the same library, YouTube client and downloader as the Music screens. Music is
/// opened (lazily, as when its tab opens) the first time a command needs it.
@MainActor
final class MusicCommandBridge: MusicCommanding {
    weak var env: AppEnvironment?

    private func service() async throws -> MusicService {
        guard let env else { throw ClaudeCommandError.failed("Music is not ready") }
        guard let music = await env.ensureMusic() else {
            throw ClaudeCommandError.failed("Music could not start on this iPhone" + (env.musicError.map { ": \($0)" } ?? ""))
        }
        return music
    }

    nonisolated func library() async throws -> MusicLibrary {
        try await service().library
    }

    nonisolated func searchSongs(_ query: String) async throws -> [Track] {
        try await service().youtube.searchSongs(query, limit: 10)
    }

    nonisolated func searchAlbums(_ query: String) async throws -> [AlbumSummary] {
        try await service().youtube.search(query).albums
    }

    nonisolated func searchArtists(_ query: String) async throws -> [ArtistSummary] {
        try await service().youtube.searchArtists(query)
    }

    nonisolated func albumTracks(_ albumId: String) async throws -> [Track] {
        try await service().youtube.album(albumId).tracks
    }

    nonisolated func download(tracks: [Track]) async throws {
        let music = try await service()
        await music.whenDownloadsReady()
        try await music.downloader.enqueueTracks(tracks)
        await refreshDownloads(music)
    }

    nonisolated func download(collection: CollectionKind, id: String, tracks: [Track]) async throws {
        let music = try await service()
        await music.whenDownloadsReady()
        try await music.downloader.enqueueCollection(collection, id, tracks)
        await refreshDownloads(music)
    }

    /// The playlist page's Choose Photo, with the bytes Claude sent.
    nonisolated func setPlaylistCover(_ playlist: PlaylistSummary, photo: Data) async throws {
        let library = try await self.library()
        do {
            try await PlaylistCovers.save(photo, playlist: playlist.id, replacing: playlist.coverPath, library: library)
        } catch let e as CocoaError where e.code == .fileReadCorruptFile {
            throw ClaudeCommandError.failed("the photo is not an image nowfrog can read")
        }
    }

    /// The download indicators reread the queue (as after a Download tap).
    private func refreshDownloads(_ music: MusicService) async {
        await music.ui.downloads.loadSnapshot()
    }

    /// After a batch with music commands: Documents/Music/library.json is written now (not after Spotifrog's 30 s /
    /// hourly timing), so the nowfrog backup that follows carries the change and Claude reads it back.
    func libraryChanged() async {
        guard let music = env?.music else { return }
        try? await music.backup.backupNow()
    }
}
