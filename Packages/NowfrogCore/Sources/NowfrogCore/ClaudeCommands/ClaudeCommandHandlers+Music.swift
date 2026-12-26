import Foundation

/// What Claude's `music.*` commands need besides the library: the app opens Music when needed, searches YouTube Music
/// (the songs, albums and artists Claude named without an id) and queues offline downloads. Implemented by the app;
/// throws with a readable reason.
public protocol MusicCommanding: Sendable {
    /// The library the Music screens use (Music is opened if it was not yet).
    func library() async throws -> MusicLibrary
    func searchSongs(_ query: String) async throws -> [Track]
    func searchAlbums(_ query: String) async throws -> [AlbumSummary]
    func searchArtists(_ query: String) async throws -> [ArtistSummary]
    func albumTracks(_ albumId: String) async throws -> [Track]
    /// The track menu's Download.
    func download(tracks: [Track]) async throws
    /// A downloaded collection (it follows the collection's changes), as the collection screens' Download button.
    func download(collection: CollectionKind, id: String, tracks: [Track]) async throws
    /// The playlist page's Choose Photo with these bytes (square JPEG under Documents/covers, the previous photo
    /// removed). Throws `ClaudeCommandError` when the data is not an image it can read.
    func setPlaylistCover(_ playlist: PlaylistSummary, photo: Data) async throws
}

/// Picks what Claude meant among search results when it named a song, album or artist without an id. Results keep
/// the search's order (relevance); the first one that matches the title and, when given, the artist wins.
public enum MusicCommandMatch {
    /// Folded, without "(Remastered 2011)", "[Live]", "- Remastered" or "feat." tails.
    public static func core(_ s: String) -> String {
        var t = s
        for pattern in [#"\s*[\(\[][^\)\]]*[\)\]]"#, #"\s+-\s+.*$"#, #"\s+(feat\.?|ft\.?|featuring)\s+.*$"#] {
            t = t.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let folded = AssistantMatch.fold(t)
        return folded.isEmpty ? AssistantMatch.fold(s) : folded
    }

    /// "Queen & David Bowie", "A, B feat. C" → each name, folded.
    public static func artistNames(_ s: String) -> [String] {
        s.replacingOccurrences(of: #"\s+(feat\.?|ft\.?|featuring|and|x)\s+"#, with: ",", options: [.regularExpression, .caseInsensitive])
            .split(whereSeparator: { $0 == "," || $0 == "&" || $0 == "/" })
            .map { AssistantMatch.fold(String($0)) }.filter { !$0.isEmpty }
    }

    /// 3 same title, 2 same title without version tails, 1 one contains the other, 0 different.
    public static func titleScore(_ wanted: String, _ candidate: String) -> Int {
        let w = AssistantMatch.fold(wanted), c = AssistantMatch.fold(candidate)
        guard !w.isEmpty, !c.isEmpty else { return 0 }
        if w == c { return 3 }
        let wc = core(wanted), cc = core(candidate)
        if wc == cc { return 2 }
        if cc.contains(wc) || wc.contains(cc) { return 1 }
        return 0
    }

    /// True when no artist is wanted, or one of the wanted names is (or is part of) one of the candidate's artists.
    public static func artistMatches(_ wanted: [String], _ candidate: [String]) -> Bool {
        let w = wanted.flatMap(artistNames)
        guard !w.isEmpty else { return true }
        let c = candidate.flatMap(artistNames)
        return w.contains { name in c.contains { $0 == name || $0.contains(name) || name.contains($0) } }
    }

    public static func bestTrack(_ results: [Track], title: String, artists: [String]) -> Track? {
        best(results, { titleScore(title, $0.title) }, { artistMatches(artists, $0.artists) })
    }

    public static func bestAlbum(_ results: [AlbumSummary], title: String, artists: [String]) -> AlbumSummary? {
        best(results, { titleScore(title, $0.title) }, { artistMatches(artists, $0.artists) })
    }

    public static func bestArtist(_ results: [ArtistSummary], name: String) -> ArtistSummary? {
        best(results, { titleScore(name, $0.name) }, { _ in true })
    }

    private static func best<T>(_ results: [T], _ title: (T) -> Int, _ artist: (T) -> Bool) -> T? {
        var pick: (item: T, score: Int)?
        for r in results where artist(r) {
            let s = title(r)
            if s > 0, s > (pick?.score ?? 0) { pick = (r, s) }
            if s == 3 { break }
        }
        return pick?.item
    }

    /// "“Title” by A, B".
    public static func label(_ title: String, _ artists: [String]) -> String {
        "“\(title)”" + (artists.isEmpty ? "" : " by " + artists.joined(separator: ", "))
    }
}

// MARK: - Arguments

/// A song as the Worker sends it; without `id` the phone looks it up by title and artists.
struct MusicTrackArgs: Decodable {
    let id: String?
    let title: String
    let artists: [String]?
    let album: String?
    let albumId: String?
    let artistId: String?
    let durationSec: Int?
    let artworkUrl: String?

    var track: Track? {
        guard let id, !id.isEmpty else { return nil }
        return Track(id: id, title: title, artists: artists ?? [], album: album, durationSec: max(0, durationSec ?? 0),
                     artworkUrl: artworkUrl, albumId: albumId, artistId: artistId)
    }
}

private struct MusicTracksArgs: Decodable {
    let tracks: [MusicTrackArgs]
}

private struct MusicTrackIdsArgs: Decodable {
    let trackIds: [String]
}

private struct MusicPlaylistArgs: Decodable {
    let playlistId: Int64?
    let playlistRef: String?
    let name: String?
    let tracks: [MusicTrackArgs]?
    let trackIds: [String]?
}

private struct MusicCoverArgs: Decodable {
    let photo: StagedFileRef
}

private struct MusicArtistArgs: Decodable {
    struct Artist: Decodable {
        let id: String?
        let name: String
        let artworkUrl: String?
    }
    let artist: Artist
}

private struct MusicArtistIdArgs: Decodable {
    let artistId: String
    let name: String?
}

struct MusicAlbumArg: Decodable {
    let id: String?
    let title: String
    let artists: [String]?
    let artistId: String?
    let year: String?
    let artworkUrl: String?
}

private struct MusicAlbumArgs: Decodable {
    let album: MusicAlbumArg
}

private struct MusicAlbumIdArgs: Decodable {
    let albumId: String
    let title: String?
}

private struct MusicDownloadArgs: Decodable {
    let tracks: [MusicTrackArgs]?
    let playlistId: Int64?
    let playlistRef: String?
    let album: MusicAlbumArg?
    let liked: Bool?
}

// MARK: - Handlers

extension ClaudeCommandHandlers {
    /// The app_state key keeping which playlist a Claude `playlistRef` became (not in the Spotifrog backup).
    static func musicPlaylistKey(_ ref: String) -> String { "claude.playlist." + ref.lowercased() }

    /// Songs named by id are taken as they are; the others are looked up. Returns the songs found, the notes about
    /// what was picked and the names nothing was found for.
    static func resolveTracks(_ args: [MusicTrackArgs], _ music: any MusicCommanding) async -> (tracks: [Track], picked: [String], missing: [String]) {
        var tracks: [Track] = [], picked: [String] = [], missing: [String] = []
        for a in args {
            if let t = a.track {
                tracks.append(t)
                continue
            }
            let artists = a.artists ?? []
            let wanted = MusicCommandMatch.label(a.title, artists)
            let query = ([a.title] + artists).joined(separator: " ")
            guard a.title.commandText != nil, let results = try? await music.searchSongs(query),
                  let t = MusicCommandMatch.bestTrack(results, title: a.title, artists: artists) else {
                missing.append(wanted)
                continue
            }
            tracks.append(t)
            picked.append("\(wanted) → \(MusicCommandMatch.label(t.title, t.artists)) (id \(t.id))")
        }
        return (tracks, picked, missing)
    }

    static func musicNote(picked: [String], missing: [String], extra: [String] = []) -> String? {
        var parts = extra
        if !picked.isEmpty { parts.append("picked " + picked.joined(separator: "; ")) }
        if !missing.isEmpty { parts.append("not found: " + missing.joined(separator: ", ")) }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }

    /// The playlist a command names: its id, or the ref of a playlist Claude created.
    static func musicPlaylist(_ id: Int64?, _ ref: String?, _ library: MusicLibrary) async throws -> PlaylistSummary {
        var target = id
        if target == nil, let ref {
            target = try await library.setting(musicPlaylistKey(ref)).flatMap { Int64($0) }
            if target == nil { throw ClaudeCommandError.failed("That playlist was never created on this iPhone") }
        }
        guard let target else { throw ClaudeCommandError.badArgument("missing \"playlistId\"") }
        guard let p = try await library.playlist(target) else { throw ClaudeCommandError.missing("playlist") }
        return p
    }

    static func resolveAlbum(_ a: MusicAlbumArg, _ music: any MusicCommanding) async throws -> (AlbumSummary, String?) {
        if let id = a.id, !id.isEmpty {
            return (AlbumSummary(id: id, title: a.title, artists: a.artists ?? [], artistId: a.artistId, year: a.year, artworkUrl: a.artworkUrl), nil)
        }
        let artists = a.artists ?? []
        let wanted = MusicCommandMatch.label(a.title, artists)
        let results = try await music.searchAlbums(([a.title] + artists).joined(separator: " "))
        guard let album = MusicCommandMatch.bestAlbum(results, title: a.title, artists: artists) else {
            throw ClaudeCommandError.failed("No album found for \(wanted)")
        }
        return (album, "picked \(wanted) → \(MusicCommandMatch.label(album.title, album.artists)) (id \(album.id))")
    }

    static func music(_ music: any MusicCommanding) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        h["music.like"] = { args, ctx in
            let a = try ctx.decode(MusicTracksArgs.self, args)
            let r = await resolveTracks(a.tracks, music)
            guard !r.tracks.isEmpty else { throw ClaudeCommandError.failed("No song found for " + r.missing.joined(separator: ", ")) }
            let library = try await music.library()
            var already = 0
            for t in r.tracks {
                if try await library.isLiked(t.id) { already += 1 } else { try await library.like(t) }
            }
            return musicNote(picked: r.picked, missing: r.missing, extra: already > 0 ? ["\(already) already liked"] : [])
        }
        h["music.unlike"] = { args, ctx in
            let a = try ctx.decode(MusicTrackIdsArgs.self, args)
            let library = try await music.library()
            var notLiked = 0
            for id in a.trackIds {
                if try await library.isLiked(id) { try await library.unlike(id) } else { notLiked += 1 }
            }
            return notLiked > 0 ? "\(notLiked) already not liked" : nil
        }
        h["music.playlist_create"] = { args, ctx in
            let a = try ctx.decode(MusicPlaylistArgs.self, args)
            guard let ref = a.playlistRef?.commandText else { throw ClaudeCommandError.badArgument("missing \"playlistRef\"") }
            guard let name = a.name.flatMap(MusicLibrary.normalizedPlaylistName) else { throw ClaudeCommandError.badArgument("the name is empty") }
            let library = try await music.library()
            if let old = try await library.setting(musicPlaylistKey(ref)).flatMap({ Int64($0) }), try await library.playlist(old) != nil {
                return "already created"
            }
            let r = await resolveTracks(a.tracks ?? [], music)
            let id = try await library.createPlaylist(name)
            try await library.setSetting(musicPlaylistKey(ref), String(id), notify: false)
            if !r.tracks.isEmpty { try await library.addToPlaylist(id, r.tracks) }
            return musicNote(picked: r.picked, missing: r.missing)
        }
        h["music.playlist_rename"] = { args, ctx in
            let a = try ctx.decode(MusicPlaylistArgs.self, args)
            guard let name = a.name.flatMap(MusicLibrary.normalizedPlaylistName) else { throw ClaudeCommandError.badArgument("the name is empty") }
            let library = try await music.library()
            let p = try await musicPlaylist(a.playlistId, a.playlistRef, library)
            try await library.renamePlaylist(p.id, name)
            return nil
        }
        h["music.playlist_delete"] = { args, ctx in
            let a = try ctx.decode(MusicPlaylistArgs.self, args)
            let library = try await music.library()
            let p = try await musicPlaylist(a.playlistId, a.playlistRef, library)
            // what Andrea confirmed: a playlist that changed name since (or an id reused) is not deleted
            if let name = a.name, AssistantMatch.fold(name) != AssistantMatch.fold(p.name) {
                throw ClaudeCommandError.failed("The playlist is now called “\(p.name)”, not “\(name)”: not deleted")
            }
            try await library.deletePlaylist(p.id)
            return nil
        }
        h["music.playlist_cover"] = { args, ctx in
            let a = try ctx.decode(MusicPlaylistArgs.self, args)
            let ref = try ctx.decode(MusicCoverArgs.self, args).photo
            let library = try await music.library()
            let p = try await musicPlaylist(a.playlistId, a.playlistRef, library)
            try await withStagedImage(ref, ctx) { data in try await music.setPlaylistCover(p, photo: data) }
            return nil
        }
        h["music.playlist_add"] = { args, ctx in
            let a = try ctx.decode(MusicPlaylistArgs.self, args)
            let library = try await music.library()
            let p = try await musicPlaylist(a.playlistId, a.playlistRef, library)
            let r = await resolveTracks(a.tracks ?? [], music)
            guard !r.tracks.isEmpty else { throw ClaudeCommandError.failed("No song found for " + r.missing.joined(separator: ", ")) }
            try await library.addToPlaylist(p.id, r.tracks)
            return musicNote(picked: r.picked, missing: r.missing)
        }
        h["music.playlist_remove"] = { args, ctx in
            let a = try ctx.decode(MusicPlaylistArgs.self, args)
            let library = try await music.library()
            let p = try await musicPlaylist(a.playlistId, a.playlistRef, library)
            let ids = Set(a.trackIds ?? [])
            let positions = try await library.playlistTracks(p.id).enumerated().filter { ids.contains($0.element.id) }.map(\.offset)
            // from the end, so the positions still to remove do not move
            for position in positions.reversed() { try await library.removeFromPlaylist(p.id, position: position) }
            return positions.isEmpty ? "not in the playlist" : nil
        }
        h["music.artist_follow"] = { args, ctx in
            let a = try ctx.decode(MusicArtistArgs.self, args)
            var artist = ArtistSummary(id: a.artist.id ?? "", name: a.artist.name, artworkUrl: a.artist.artworkUrl)
            var note: String?
            if artist.id.isEmpty {
                guard let hit = MusicCommandMatch.bestArtist(try await music.searchArtists(a.artist.name), name: a.artist.name) else {
                    throw ClaudeCommandError.failed("No artist found for “\(a.artist.name)”")
                }
                artist = hit
                note = "picked “\(a.artist.name)” → \(hit.name) (id \(hit.id))"
            }
            let library = try await music.library()
            if try await library.isFollowing(artist.id) { return [note, "already followed"].compactMap { $0 }.joined(separator: ". ") }
            try await library.followArtist(artist)
            return note
        }
        h["music.artist_unfollow"] = { args, ctx in
            let a = try ctx.decode(MusicArtistIdArgs.self, args)
            let library = try await music.library()
            guard try await library.isFollowing(a.artistId) else { return "already not followed" }
            try await library.unfollowArtist(a.artistId)
            return nil
        }
        h["music.album_save"] = { args, ctx in
            let a = try ctx.decode(MusicAlbumArgs.self, args)
            let (album, note) = try await resolveAlbum(a.album, music)
            let library = try await music.library()
            if try await library.isAlbumSaved(album.id) { return [note, "already saved"].compactMap { $0 }.joined(separator: ". ") }
            try await library.saveAlbum(album)
            return note
        }
        h["music.album_remove"] = { args, ctx in
            let a = try ctx.decode(MusicAlbumIdArgs.self, args)
            let library = try await music.library()
            guard try await library.isAlbumSaved(a.albumId) else { return "already not saved" }
            try await library.unsaveAlbum(a.albumId)
            return nil
        }
        h["music.download"] = { args, ctx in
            let a = try ctx.decode(MusicDownloadArgs.self, args)
            let library = try await music.library()
            if a.liked == true {
                let tracks = try await library.likedTracks()
                try await music.download(collection: .liked, id: DownloadView.likedCollectionId, tracks: tracks)
                return "\(tracks.count) liked songs"
            }
            if a.playlistId != nil || a.playlistRef != nil {
                let p = try await musicPlaylist(a.playlistId, a.playlistRef, library)
                let tracks = try await library.playlistTracks(p.id)
                try await music.download(collection: .playlist, id: String(p.id), tracks: tracks)
                return "\(tracks.count) songs"
            }
            if let arg = a.album {
                let (album, note) = try await resolveAlbum(arg, music)
                let tracks = try await music.albumTracks(album.id)
                guard !tracks.isEmpty else { throw ClaudeCommandError.failed("The album has no songs to download") }
                // as the album page: downloading an album saves it to the library first
                if try await !library.isAlbumSaved(album.id) { try await library.saveAlbum(album) }
                try await music.download(collection: .album, id: album.id, tracks: tracks)
                return [note, "\(tracks.count) songs"].compactMap { $0 }.joined(separator: ". ")
            }
            let r = await resolveTracks(a.tracks ?? [], music)
            guard !r.tracks.isEmpty else {
                throw ClaudeCommandError.failed(r.missing.isEmpty ? "Nothing to download" : "No song found for " + r.missing.joined(separator: ", "))
            }
            try await music.download(tracks: r.tracks)
            return musicNote(picked: r.picked, missing: r.missing)
        }
        return h
    }
}
