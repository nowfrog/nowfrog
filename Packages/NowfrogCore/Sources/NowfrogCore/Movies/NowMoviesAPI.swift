import Foundation

/// A TMDB search result from the bridge (`tmdb_search`).
public struct MovieSearchResult: Equatable, Sendable, Identifiable {
    public var id: Int
    public var title: String
    public var originalTitle: String
    public var year: String?
    public var releaseDate: String?
    public var posterPath: String?
    public var overview: String

    public init(id: Int, title: String, originalTitle: String, year: String?, releaseDate: String?,
                posterPath: String?, overview: String) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.releaseDate = releaseDate
        self.posterPath = posterPath
        self.overview = overview
    }

    /// What the app shows until the full record arrives.
    public var placeholder: Movie {
        Movie(id: id, title: originalTitle, localizedTitle: title == originalTitle ? nil : title,
              releaseDate: releaseDate ?? year.map { "\($0)-01-01" }, overview: overview, posterPath: posterPath)
    }
}

public enum MoviesError: Error, Equatable, LocalizedError {
    case notConfigured

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Set the NowMovies address in Settings."
        }
    }
}

/// NowMovies over HTTP: the public list files (`liste/…`, read with ETags) and the bridge `admin/api.php`
/// (token login, TMDB search, every write). See `backend/nowmovies/DEPLOY.md`.
public struct NowMoviesAPI: Sendable {
    public let baseURL: URL
    public let token: String?
    public let transport: HTTPTransport

    public static let bridge = "admin/api.php"

    public init(baseURL: URL, token: String?, transport: HTTPTransport) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
    }

    var client: APIClient {
        APIClient(baseURL: baseURL, auth: token.map { .bearer($0) } ?? .none, transport: transport)
    }

    /// A conditional read: `value` is nil when the server copy has not changed.
    public struct Fetched<T: Sendable>: Sendable {
        public var value: T?
        public var etag: String?
    }

    public struct Session: Equatable, Sendable {
        public var token: String
        public var expiresAt: String?
    }

    // MARK: Public files

    public func manifest(etag: String?) async throws -> Fetched<[MovieList]> {
        let r = try await conditionalGet("liste/manifest.json", etag: etag)
        guard let data = r.data else { return Fetched(value: nil, etag: r.etag) }
        do {
            return Fetched(value: try NowMoviesFormat.decodeManifest(data), etag: r.etag)
        } catch {
            throw APIError.decoding("manifest.json is not a list")
        }
    }

    public func list(_ slug: String, etag: String?) async throws -> Fetched<[Movie]> {
        let r: (data: Data?, etag: String?)
        do {
            r = try await conditionalGet("liste/\(PathEncoding.encodeSegments(slug)).json", etag: etag)
        } catch APIError.rejected(404, _) {
            return Fetched(value: [], etag: nil)
        }
        guard let data = r.data else { return Fetched(value: nil, etag: r.etag) }
        do {
            return Fetched(value: try NowMoviesFormat.decodeList(data), etag: r.etag)
        } catch {
            throw APIError.decoding("\(slug).json is not a list")
        }
    }

    /// `etag` is an opaque validator: the server's ETag, or `lm:<Last-Modified>` when it sends only that
    /// (the live Apache answers `If-Modified-Since` with 304).
    private func conditionalGet(_ path: String, etag: String?) async throws -> (data: Data?, etag: String?) {
        // A fresh query each time keeps URLSession's own cache out of the way; the validator still applies.
        let url = try client.url(path, query: ["fresh": String(Int(Date().timeIntervalSince1970))])
        var request = HTTPRequest(method: "GET", url: url, headers: ["Accept": "application/json"])
        if let etag {
            if etag.hasPrefix("lm:") {
                request.headers["If-Modified-Since"] = String(etag.dropFirst(3))
            } else {
                request.headers["If-None-Match"] = etag
            }
        }
        let response = try await transport.send(request)
        let newTag = Self.header("etag", in: response) ?? Self.header("last-modified", in: response).map { "lm:" + $0 } ?? etag
        switch response.status {
        case 304: return (nil, newTag)
        case 200..<300: return (response.body, newTag)
        case 401, 403: throw APIError.unauthorized
        case 404: throw APIError.rejected(status: 404, message: "Not found")
        case 500...: throw APIError.server(status: response.status)
        default: throw APIError.rejected(status: response.status, message: APIClient.message(response.body))
        }
    }

    static func header(_ name: String, in response: HTTPResponse) -> String? {
        response.headers.first { $0.key.lowercased() == name }?.value
    }

    // MARK: Bridge

    public func login(password: String) async throws -> Session {
        let obj = try await call("token_login", ["password": password])
        guard let token = obj["token"] as? String, !token.isEmpty else { throw APIError.decoding("no token") }
        return Session(token: token, expiresAt: obj["expires_at"] as? String)
    }

    public func search(_ query: String) async throws -> [MovieSearchResult] {
        let obj = try await call("tmdb_search", ["query": query])
        let results = obj["results"] as? [[String: Any]] ?? []
        return results.compactMap { r in
            guard let id = NowMoviesFormat.int(r["id"]) else { return nil }
            let title = NowMoviesFormat.string(r["title"]) ?? ""
            let original = NowMoviesFormat.string(r["original_title"]) ?? title
            let release = NowMoviesFormat.string(r["release_date"]).flatMap { $0.isEmpty ? nil : $0 }
            let year = NowMoviesFormat.string(r["year"]).flatMap { $0.isEmpty ? nil : $0 } ?? release.map { String($0.prefix(4)) }
            return MovieSearchResult(id: id, title: title.isEmpty ? original : title, originalTitle: original, year: year,
                                     releaseDate: release,
                                     posterPath: NowMoviesFormat.string(r["poster_path"]).flatMap { $0.isEmpty ? nil : $0 },
                                     overview: NowMoviesFormat.string(r["overview"]) ?? "")
        }
    }

    /// The full TMDB record (same shape as the list files) for a preview before adding.
    public func tmdbMovie(_ id: Int) async throws -> Movie {
        let obj = try await call("tmdb_movie", ["id": id])
        guard let m = (obj["movie"] as? [String: Any]).flatMap(NowMoviesFormat.movie(from:)) else {
            throw APIError.decoding("no movie")
        }
        return m
    }

    /// An IMDb link/id, `tmdb:<id>` or digits → TMDB id.
    public func resolve(_ query: String) async throws -> Int {
        let obj = try await call("resolve", ["query": query])
        guard let id = NowMoviesFormat.int(obj["tmdb_id"]) else { throw APIError.decoding("no tmdb_id") }
        return id
    }

    /// Sends one queued change. `uploads` is the folder holding screenshots waiting to be sent.
    public func push(_ change: MoviesChange, uploads: URL) async throws {
        switch change {
        case .add(let a):
            var b: [String: Any] = ["list": a.list, "tmdb_id": a.movie.id]
            if let r = a.rating { b["rating"] = r }
            if let d = a.addedDate { b["added_date"] = d }
            _ = try await call("add", b)
        case .move(let m):
            var b: [String: Any] = ["tmdb_id": m.id, "from": m.from, "to": m.to]
            if let r = m.rating { b["rating"] = r }
            if let d = m.addedDate { b["added_date"] = d }
            _ = try await call("move", b)
        case .remove(let list, let id):
            _ = try await call("remove", ["list": list, "tmdb_id": id])
        case .removeEverywhere(let id, let delete):
            _ = try await call("remove_everywhere", ["tmdb_id": id, "delete_screenshots": delete])
        case .setRating(let id, let rating):
            _ = try await call("set_rating", ["tmdb_id": id, "rating": rating.map { $0 as Any } ?? NSNull()])
        case .setAddedDate(let list, let id, let date):
            _ = try await call("set_added_date", ["list": list, "tmdb_id": id, "date": date.map { $0 as Any } ?? NSNull()])
        case .uploadScreenshots(let id, let files):
            try await upload(id: id, files: files, from: uploads)
        case .deleteScreenshot(let id, let path):
            _ = try await call("delete_screenshot", ["tmdb_id": id, "path": path])
        case .createList(let l):
            let b: [String: Any] = ["slug": l.slug, "name": l.name ?? MovieList.humanize(l.slug), "color": l.color,
                                    "description": l.description]
            _ = try await call("create_list", b)
        case .updateList(let slug, let name, let color, let description):
            var b: [String: Any] = ["slug": slug]
            if let name { b["name"] = name }
            if let color { b["color"] = color }
            if let description { b["description"] = description }
            _ = try await call("update_list", b)
        case .deleteList(let slug):
            _ = try await call("delete_list", ["slug": slug])
        case .reorderLists(let slugs):
            _ = try await call("reorder_lists", ["slugs": slugs])
        case .refresh(let ids):
            _ = try await call("refresh_metadata", ["tmdb_ids": ids])
        }
    }

    /// One request per image, so a batch never exceeds the server's post size; each sent file is removed, so a
    /// retry after a failure sends only the rest. Nothing left to send means it all went already.
    private func upload(id: Int, files: [String], from dir: URL) async throws {
        let urls = files.map { dir.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        for url in urls {
            let boundary = "nowfrog-\(UUID().uuidString)"
            var body = Data()
            func line(_ s: String) { body.append(Data((s + "\r\n").utf8)) }
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"tmdb_id\"")
            line("")
            line(String(id))
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"screenshots[]\"; filename=\"\(Self.uploadName(url.lastPathComponent))\"")
            line("Content-Type: \(Self.mimeType(url.pathExtension))")
            line("")
            body.append(try Data(contentsOf: url))
            line("")
            line("--\(boundary)--")
            let response = try await client.raw("POST", Self.bridge, query: ["action": "upload_screenshots"], body: body,
                                                headers: bridgeHeaders("multipart/form-data; boundary=\(boundary)"))
            _ = try Self.object(response.body)
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// `1a2b3c4d_IMG_1.png` (queued name) → `IMG_1.png` (the server adds its own unique prefix).
    static func uploadName(_ queued: String) -> String {
        guard let i = queued.firstIndex(of: "_"), queued.distance(from: queued.startIndex, to: i) == 8 else { return queued }
        let rest = queued[queued.index(after: i)...]
        return rest.isEmpty ? queued : String(rest)
    }

    static func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        default: return "image/jpeg"
        }
    }

    /// POST `admin/api.php?action=<action>` with a JSON body; answers the decoded object.
    @discardableResult
    func call(_ action: String, _ fields: [String: Any]) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        let response = try await client.raw("POST", Self.bridge, query: ["action": action], body: data,
                                            headers: bridgeHeaders("application/json"))
        return try Self.object(response.body)
    }

    /// Some hosts strip `Authorization` before PHP sees it; the bridge also reads this header.
    func bridgeHeaders(_ contentType: String) -> [String: String] {
        var h = ["Content-Type": contentType]
        if let token { h["X-NowMovies-Token"] = token }
        return h
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw APIError.decoding("not JSON (is the NowMovies bridge installed?)")
        }
        if let error = obj["error"] as? String { throw APIError.rejected(status: 200, message: error) }
        return obj
    }
}
