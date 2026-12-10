import Foundation
import JavaScriptCore
import NowfrogCore

public struct YouTubeError: Error, Equatable, Sendable, LocalizedError, DownloadFailureClassifying {
    public let name: String
    public let message: String
    /// StreamUnavailableError.reason from the bundle (network, timeout, blocked, unplayable…), when present.
    public var reason: String? = nil
    public var errorDescription: String? { message }
    /// SF queue.ts: a stream failure is classified by its reason; other errors by their message.
    public var downloadFailureKind: FailureKind {
        if let reason { return DownloadScheduler.failureKind(streamReason: reason) }
        return DownloadScheduler.failureKind(message: message)
    }
}

/// Spotifrog's YouTubeMusicSource running in JavaScriptCore (bundle built from tools/youtube-js).
/// Stream clients are tried in Spotifrog's order: VISIONOS → IOS → YTMUSIC.
actor YouTubeClient {
    static let clients = ["VISIONOS", "IOS", "YTMUSIC"]

    private let host: JSHost
    private var ready: Task<Void, Error>?

    init(bundle: Bundle = .main) throws {
        guard let url = bundle.url(forResource: "youtube.bundle", withExtension: "js") else {
            throw YouTubeError(name: "Missing", message: "youtube.bundle.js is not in the app bundle")
        }
        host = JSHost(script: try String(contentsOf: url, encoding: .utf8))
    }

    private func raw(_ fn: String, _ first: String, _ second: String?) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            host.perform { ctx in
                let done: @convention(block) (JSValue, JSValue) -> Void = { err, res in
                    if !err.isNull && !err.isUndefined {
                        let text = err.toString() ?? "{}"
                        let e = (try? JSONDecoder().decode([String: String].self, from: Data(text.utf8))) ?? [:]
                        cont.resume(throwing: YouTubeError(name: e["name"] ?? "Error", message: e["message"] ?? text, reason: e["reason"]))
                    } else {
                        cont.resume(returning: Data((res.toString() ?? "null").utf8))
                    }
                }
                guard let yt = ctx.objectForKeyedSubscript("yt"), !yt.isUndefined else {
                    cont.resume(throwing: YouTubeError(name: "Missing", message: "yt bridge not loaded"))
                    return
                }
                let args: [Any] = second.map { [first, $0, done] } ?? [first, done]
                yt.invokeMethod(fn, withArguments: args)
            }
        }
    }

    private func ensureReady() async throws {
        if ready == nil {
            let options = String(decoding: try JSONEncoder().encode(["clients": Self.clients]), as: UTF8.self)
            ready = Task { _ = try await self.raw("init", options, nil) }
        }
        do { try await ready!.value } catch { ready = nil; throw error }
    }

    /// Calls a whitelisted YouTubeMusicSource method with JSON-encodable arguments.
    func call<T: Decodable & Sendable>(_ method: String, _ args: [JSONValue], as: T.Type = T.self) async throws -> T {
        try await ensureReady()
        let argsJSON = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
        let data = try await raw("call", method, argsJSON)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = f.date(from: s) { return date }
            f.formatOptions = [.withInternetDateTime]
            if let date = f.date(from: s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "bad date \(s)"))
        }
        return try decoder.decode(T.self, from: data)
    }

    func searchSongs(_ query: String, limit: Int = 20) async throws -> [Track] {
        try await call("searchSongs", [.string(query), .int(Int64(limit))])
    }

    /// First page of every category (SF `search`).
    func search(_ query: String) async throws -> SearchResults { try await call("search", [.string(query)]) }

    /// Next page of a category of `query` (SF `searchMore`).
    func searchMore(_ query: String, _ kind: SearchResults.Kind) async throws -> SearchResults.Page {
        let args: [JSONValue] = [.string(query), .string(kind.rawValue)]
        switch kind {
        case .songs:
            let p: SearchPageJSON<Track> = try await call("searchMore", args)
            return SearchResults.Page(items: .songs(p.items), hasMore: p.hasMore)
        case .albums:
            let p: SearchPageJSON<AlbumSummary> = try await call("searchMore", args)
            return SearchResults.Page(items: .albums(p.items), hasMore: p.hasMore)
        case .artists:
            let p: SearchPageJSON<ArtistSummary> = try await call("searchMore", args)
            return SearchResults.Page(items: .artists(p.items), hasMore: p.hasMore)
        case .playlists:
            let p: SearchPageJSON<RemotePlaylistSummary> = try await call("searchMore", args)
            return SearchResults.Page(items: .playlists(p.items), hasMore: p.hasMore)
        }
    }

    func stream(for videoId: String) async throws -> StreamInfo {
        try await call("getStream", [.string(videoId)])
    }

    func album(_ id: String) async throws -> AlbumDetail { try await call("getAlbum", [.string(id)]) }

    func artist(_ id: String) async throws -> ArtistDetail { try await call("getArtist", [.string(id)]) }

    func discography(_ ref: String) async throws -> [AlbumSummary] { try await call("getDiscography", [.string(ref)]) }

    func remotePlaylist(_ id: String) async throws -> RemotePlaylistDetail { try await call("getPlaylist", [.string(id)]) }

    /// Saved: a whole video (details, captions, H.264 ≤ `maxHeight` + AAC, or a muxed MP4), same session as Music.
    func video(_ id: String, maxHeight: Int = 1080) async throws -> SavedYouTubeVideo {
        try await ensureReady()
        let args = String(decoding: try JSONEncoder().encode([JSONValue.string(id), .int(Int64(maxHeight))]), as: UTF8.self)
        let data = try await raw("video", args, nil)
        return try JSONDecoder().decode(SavedYouTubeVideo.self, from: data)
    }
}

/// `{items, hasMore}` of searchMore for one category.
private struct SearchPageJSON<T: Decodable & Sendable>: Decodable, Sendable {
    let items: [T]
    let hasMore: Bool
}
