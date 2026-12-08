import Foundation

public enum BackupErrorReason: Equatable, Sendable {
    case invalidJSON
    case notABackup
    case badVersion
    case newer(Int64)
    case badDate
    case notAnObject
    case notAList
    case notAString
    case emptyString
    case notANumber
    case notABoolean
    case notStrings
    case notAPositiveInteger
    case duplicate(String)
    case unknownTrack(String)
}

/// Why a backup was refused; `path` is like "playlists[2].tracks[0].trackId" (empty for file-level reasons).
public struct BackupError: Error, Equatable, Sendable {
    public let path: String
    public let reason: BackupErrorReason
}

/// Spotifrog's backup file (`SF/src/core/backup/format.ts`): parse with full validation, write, emptiness.
public enum SpotifrogBackup {
    public static let format = "spotifrog-backup"
    public static let version: Int64 = 1
    public static let fileName = "spotifrog-backup.json"

    /// app_state keys that are user settings (whitelist; "*" = prefix).
    public static let settingKeys: [String] = [
        "discovery.familiarity", "discovery.autoplay", "onboarding.done", "profile.name", "profile.photo",
        "wrapped.playlist.*", "stats.milestonesSeen", "stats.milestonesPending", "milestones.catalog",
        "stats.milestoneNotifications",
        "appearance.aurora", "appearance.glass", "appearance.coverPulse", "appearance.waves", "appearance.fullCover",
        "appearance.intensity", "playback.transition", "playback.fadeSec",
        "library.layout.playlists", "library.layout.albums",
    ]

    public static func keyMatches(_ patterns: [String], _ key: String) -> Bool {
        patterns.contains { $0.hasSuffix("*") ? key.hasPrefix(String($0.dropLast())) : key == $0 }
    }

    public static func isSettingKey(_ key: String) -> Bool { keyMatches(settingKeys, key) }

    public static func isEmpty(_ s: LibrarySnapshot) -> Bool {
        s.liked.isEmpty && s.playlists.isEmpty && s.followedArtists.isEmpty && s.savedAlbums.isEmpty && s.plays.isEmpty && s.dislikes.isEmpty
    }

    // MARK: - Rules shared with the app (coverPath.ts, profile.ts)

    public static func isCoverPath(_ p: String) -> Bool {
        p.range(of: #"^covers/[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil && !p.contains("..")
    }

    public static func isProfilePhotoPath(_ p: String) -> Bool {
        p.range(of: #"^covers/profile-\d+\.(jpe?g|png|heic)$"#, options: [.regularExpression, .caseInsensitive]) != nil && isCoverPath(p)
    }

    /// Trimmed, at most 40 Unicode scalars (JS `Array.from`), trailing spaces after the cut removed; empty → nil.
    public static func normalizeProfileName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let scalars = Array(trimmed.unicodeScalars)
        if scalars.count <= 40 { return trimmed }
        var cut = String(String.UnicodeScalarView(scalars.prefix(40)))
        while let last = cut.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
            cut = String(String.UnicodeScalarView(cut.unicodeScalars.dropLast()))
        }
        return cut
    }

    // MARK: - Parse

    public static func parse(_ data: Data) -> Result<LibrarySnapshot, BackupError> {
        guard let raw = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return .failure(BackupError(path: "", reason: .invalidJSON))
        }
        guard case .object(let root) = raw, root["format"] == .string(format) else {
            return .failure(BackupError(path: "", reason: .notABackup))
        }
        guard case .int(let v)? = root["version"], v >= 1 else {
            return .failure(BackupError(path: "version", reason: .badVersion))
        }
        if v > version { return .failure(BackupError(path: "version", reason: .newer(v))) }
        do {
            return .success(try parseV1(root))
        } catch let e as BackupError {
            return .failure(e)
        } catch {
            return .failure(BackupError(path: "", reason: .invalidJSON))
        }
    }

    private typealias Obj = [String: JSONValue]

    private static func fail(_ path: String, _ r: BackupErrorReason) -> BackupError { BackupError(path: path, reason: r) }

    private static func obj(_ v: JSONValue?, _ path: String) throws -> Obj {
        guard case .object(let o)? = v else { throw fail(path, .notAnObject) }
        return o
    }

    private static func arr(_ v: JSONValue?, _ path: String) throws -> [JSONValue] {
        guard case .array(let a)? = v else { throw fail(path, .notAList) }
        return a
    }

    private static func str(_ o: Obj, _ k: String, _ path: String) throws -> String {
        guard case .string(let s)? = o[k] else { throw fail("\(path).\(k)", .notAString) }
        return s
    }

    private static func nonEmpty(_ o: Obj, _ k: String, _ path: String) throws -> String {
        let s = try str(o, k, path)
        if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw fail("\(path).\(k)", .emptyString) }
        return s
    }

    private static func optStr(_ o: Obj, _ k: String, _ path: String) throws -> String? {
        switch o[k] {
        case nil, .null?: return nil
        case .string(let s)?: return s
        default: throw fail("\(path).\(k)", .notAString)
        }
    }

    private static func num(_ o: Obj, _ k: String, _ path: String) throws -> Double {
        guard let n = o[k]?.number else { throw fail("\(path).\(k)", .notANumber) }
        return n
    }

    /// Whole number that fits in Int64 (JS safe-integer range); anything else is a damaged file, never a crash.
    private static func ms(_ o: Obj, _ k: String, _ path: String) throws -> Int64 {
        let d = try num(o, k, path).rounded()
        guard abs(d) <= 9_007_199_254_740_991, let v = Int64(exactly: d) else { throw fail("\(path).\(k)", .notANumber) }
        return v
    }

    private static func bool(_ o: Obj, _ k: String, _ path: String) throws -> Bool {
        guard case .bool(let b)? = o[k] else { throw fail("\(path).\(k)", .notABoolean) }
        return b
    }

    private static func strings(_ o: Obj, _ k: String, _ path: String) throws -> [String] {
        let a = try arr(o[k], "\(path).\(k)")
        return try a.map { v in
            guard case .string(let s) = v else { throw fail("\(path).\(k)", .notStrings) }
            return s
        }
    }

    private static func list<T>(_ root: Obj, _ key: String, _ item: (Obj, String) throws -> T) throws -> [T] {
        try arr(root[key], key).enumerated().map { i, v in
            let path = "\(key)[\(i)]"
            return try item(try obj(v, path), path)
        }
    }

    private static func unique<T>(_ items: [T], _ key: (T) -> String, _ path: String) throws {
        var seen = Set<String>()
        for (i, item) in items.enumerated() {
            let k = key(item)
            if !seen.insert(k).inserted { throw fail("\(path)[\(i)]", .duplicate(k)) }
        }
    }

    private static func parseV1(_ root: Obj) throws -> LibrarySnapshot {
        let createdAt = try str(root, "createdAt", "backup")
        if parseISODate(createdAt) == nil { throw fail("createdAt", .badDate) }
        var s = LibrarySnapshot()
        s.tracks = try list(root, "tracks") { o, p in
            StoredTrack(track: Track(id: try nonEmpty(o, "id", p), title: try str(o, "title", p), artists: try strings(o, "artists", p),
                                     album: try optStr(o, "album", p), durationSec: Int(try ms(o, "durationSec", p)),
                                     artworkUrl: try optStr(o, "artworkUrl", p), albumId: try optStr(o, "albumId", p),
                                     artistId: try optStr(o, "artistId", p)),
                        updatedAt: try ms(o, "updatedAt", p))
        }
        s.liked = try list(root, "liked") { o, p in LikedEntry(trackId: try nonEmpty(o, "trackId", p), likedAt: try ms(o, "likedAt", p)) }
        s.playlists = try list(root, "playlists") { o, p in
            let id = try num(o, "id", p)
            guard id == id.rounded(), id > 0, id <= 9_007_199_254_740_991 else { throw fail("\(p).id", .notAPositiveInteger) }
            let entries = try arr(o["tracks"], "\(p).tracks").enumerated().map { i, v -> PlaylistEntry in
                let ep = "\(p).tracks[\(i)]"
                let e = try obj(v, ep)
                return PlaylistEntry(trackId: try nonEmpty(e, "trackId", ep), addedAt: try ms(e, "addedAt", ep))
            }
            var cover: String?
            if case .string(let c)? = o["coverPath"], isCoverPath(c) { cover = c }
            return PlaylistSnapshot(id: Int64(id), name: try nonEmpty(o, "name", p), createdAt: try ms(o, "createdAt", p),
                                    updatedAt: try ms(o, "updatedAt", p), tracks: entries, coverPath: cover)
        }
        s.followedArtists = try list(root, "followedArtists") { o, p in
            ArtistEntry(id: try nonEmpty(o, "id", p), name: try str(o, "name", p), followedAt: try ms(o, "followedAt", p),
                        artworkUrl: try optStr(o, "artworkUrl", p))
        }
        s.savedAlbums = try list(root, "savedAlbums") { o, p in
            AlbumEntry(id: try nonEmpty(o, "id", p), title: try str(o, "title", p), artists: try strings(o, "artists", p),
                       savedAt: try ms(o, "savedAt", p), artistId: try optStr(o, "artistId", p), year: try optStr(o, "year", p),
                       artworkUrl: try optStr(o, "artworkUrl", p))
        }
        s.plays = try list(root, "plays") { o, p in
            Play(trackId: try nonEmpty(o, "trackId", p), startedAt: try ms(o, "startedAt", p), listenedSec: try num(o, "listenedSec", p),
                 counted: try bool(o, "counted", p), skipped: try bool(o, "skipped", p),
                 contextType: try optStr(o, "contextType", p), contextId: try optStr(o, "contextId", p))
        }
        s.dislikes = try list(root, "dislikes") { o, p in
            DislikeEntry(trackId: try nonEmpty(o, "trackId", p), artistKey: try str(o, "artistKey", p), createdAt: try ms(o, "createdAt", p))
        }
        s.settings = try parseSettings(root["settings"])

        try unique(s.tracks, { $0.track.id }, "tracks")
        try unique(s.liked, { $0.trackId }, "liked")
        try unique(s.playlists, { String($0.id) }, "playlists")
        try unique(s.followedArtists, { $0.id }, "followedArtists")
        try unique(s.savedAlbums, { $0.id }, "savedAlbums")
        try unique(s.dislikes, { $0.trackId }, "dislikes")

        let ids = Set(s.tracks.map(\.track.id))
        func check(_ id: String, _ path: String) throws { if !ids.contains(id) { throw fail(path, .unknownTrack(id)) } }
        for (i, l) in s.liked.enumerated() { try check(l.trackId, "liked[\(i)].trackId") }
        for (i, p) in s.playlists.enumerated() {
            for (j, e) in p.tracks.enumerated() { try check(e.trackId, "playlists[\(i)].tracks[\(j)].trackId") }
        }
        for (i, p) in s.plays.enumerated() { try check(p.trackId, "plays[\(i)].trackId") }
        for (i, d) in s.dislikes.enumerated() { try check(d.trackId, "dislikes[\(i)].trackId") }
        return s
    }

    private static func parseSettings(_ v: JSONValue?) throws -> [String: String] {
        let o = try obj(v, "settings")
        var out: [String: String] = [:]
        for (k, value) in o {
            guard case .string(let value) = value else { throw fail("settings.\(k)", .notAString) }
            if k == "profile.name" {
                if let name = normalizeProfileName(value) { out[k] = name }
            } else if k == "profile.photo" {
                if isProfilePhotoPath(value) { out[k] = value }
            } else if k.hasPrefix("wrapped.playlist.") {
                let year = String(k.dropFirst("wrapped.playlist.".count))
                if year.range(of: #"^\d{4}$"#, options: .regularExpression) != nil,
                   value.range(of: #"^\d{1,9}$"#, options: .regularExpression) != nil { out[k] = value }
            } else {
                out[k] = value
            }
        }
        return out
    }

    static func parseISODate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: - Serialize

    /// Same JSON as Spotifrog's `serializeBackup`: optional fields omitted, never null.
    public static func serialize(_ s: LibrarySnapshot, createdAt: Date) -> Data {
        func opt(_ o: inout [String: JSONValue], _ k: String, _ v: String?) { if let v { o[k] = .string(v) } }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        var root: [String: JSONValue] = [
            "format": .string(format), "version": .int(version), "createdAt": .string(f.string(from: createdAt)),
        ]
        root["tracks"] = .array(s.tracks.map { st in
            var o: [String: JSONValue] = ["id": .string(st.track.id), "title": .string(st.track.title),
                                          "artists": .array(st.track.artists.map { .string($0) }),
                                          "durationSec": .int(Int64(st.track.durationSec)), "updatedAt": .int(st.updatedAt)]
            opt(&o, "album", st.track.album); opt(&o, "albumId", st.track.albumId)
            opt(&o, "artistId", st.track.artistId); opt(&o, "artworkUrl", st.track.artworkUrl)
            return .object(o)
        })
        root["liked"] = .array(s.liked.map { .object(["trackId": .string($0.trackId), "likedAt": .int($0.likedAt)]) })
        root["playlists"] = .array(s.playlists.map { p in
            var o: [String: JSONValue] = ["id": .int(p.id), "name": .string(p.name), "createdAt": .int(p.createdAt), "updatedAt": .int(p.updatedAt),
                                          "tracks": .array(p.tracks.map { .object(["trackId": .string($0.trackId), "addedAt": .int($0.addedAt)]) })]
            opt(&o, "coverPath", p.coverPath)
            return .object(o)
        })
        root["followedArtists"] = .array(s.followedArtists.map { a in
            var o: [String: JSONValue] = ["id": .string(a.id), "name": .string(a.name), "followedAt": .int(a.followedAt)]
            opt(&o, "artworkUrl", a.artworkUrl)
            return .object(o)
        })
        root["savedAlbums"] = .array(s.savedAlbums.map { a in
            var o: [String: JSONValue] = ["id": .string(a.id), "title": .string(a.title), "artists": .array(a.artists.map { .string($0) }),
                                          "savedAt": .int(a.savedAt)]
            opt(&o, "artistId", a.artistId); opt(&o, "year", a.year); opt(&o, "artworkUrl", a.artworkUrl)
            return .object(o)
        })
        root["plays"] = .array(s.plays.map { p in
            let sec: JSONValue = p.listenedSec == p.listenedSec.rounded() && abs(p.listenedSec) < 1e15 ? .int(Int64(p.listenedSec)) : .double(p.listenedSec)
            var o: [String: JSONValue] = ["trackId": .string(p.trackId), "startedAt": .int(p.startedAt), "listenedSec": sec,
                                          "counted": .bool(p.counted), "skipped": .bool(p.skipped)]
            opt(&o, "contextType", p.contextType); opt(&o, "contextId", p.contextId)
            return .object(o)
        })
        root["dislikes"] = .array(s.dislikes.map { .object(["trackId": .string($0.trackId), "artistKey": .string($0.artistKey), "createdAt": .int($0.createdAt)]) })
        root["settings"] = .object(s.settings.mapValues { .string($0) })
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return (try? enc.encode(JSONValue.object(root))) ?? Data()
    }
}
