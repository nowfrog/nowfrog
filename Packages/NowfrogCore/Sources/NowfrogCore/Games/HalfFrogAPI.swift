import Foundation

/// The HalfFrog Worker's API (dossier §3). One value per request; build it with the current token.
public struct HalfFrogAPI: Sendable {
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    // MARK: Auth

    public struct Tokens: Codable, Equatable, Sendable {
        public let token: String
        public let assetToken: String

        public init(token: String, assetToken: String) {
            self.token = token
            self.assetToken = assetToken
        }
    }

    private struct PasswordBody: Encodable { let password: String }

    public func login(password: String) async throws -> Tokens {
        try await api.send("POST", "api/auth/login", body: PasswordBody(password: password))
    }

    public struct Check: Decodable, Sendable {
        public let valid: Bool
        public let assetToken: String?
    }

    /// Always HTTP 200; `valid:false` for a bad or expired token. Renews the asset token.
    public func check() async throws -> Check {
        try await api.get("api/auth/check")
    }

    private struct Empty: Encodable {}

    /// New 7-day token from a valid one (`backend/halffrog`, not on the live Worker until deployed: 404 there).
    public func refresh() async throws -> Tokens {
        try await api.send("POST", "api/auth/refresh", body: Empty())
    }

    // MARK: Sync

    public struct SyncState: Sendable {
        public var games: [GameRecord]
        public var tags: [GameTag]
        public var screenshots: [GameScreenshot]
        public var deletedGames: [MergeTombstone]
        public var deletedScreenshots: [MergeTombstone]
        public var deletedTags: [MergeTombstone]
        public var cursor: Int64
        public var full: Bool
    }

    struct WireGame: Decodable {
        let id: String
        let timestamp: Int64
        let data: GameRecord
    }

    struct WireScreenshot: Decodable {
        let id: String?
        let game_id: String
        let filename: String
        let timestamp: Int64?
    }

    struct WireState: Decodable {
        let games: [WireGame]?
        let tags: [GameTag]?
        let screenshots: [WireScreenshot]?
        let deletedGames: [MergeTombstone]?
        let deletedScreenshots: [MergeTombstone]?
        let deletedTags: [MergeTombstone]?
        let cursor: Int64?
        let full: Bool?
    }

    /// `GET /api/sync/state?since=` — everything with `updated_at >= since`.
    public func syncState(since: Int64) async throws -> SyncState {
        let w: WireState = try await api.get("api/sync/state", query: ["since": String(since)])
        let games = (w.games ?? []).map { row -> GameRecord in
            var g = row.data
            // The row's timestamp is the authoritative clock (it equals data._ts after the server clamp).
            g.ts = row.timestamp
            if g.raw["id"] == nil { g.raw["id"] = .string(row.id) }
            return g
        }
        let shots = (w.screenshots ?? []).map { GameScreenshot(filename: $0.filename, gameId: $0.game_id, timestamp: $0.timestamp ?? 0) }
        return SyncState(games: games, tags: w.tags ?? [], screenshots: shots, deletedGames: w.deletedGames ?? [],
                         deletedScreenshots: w.deletedScreenshots ?? [], deletedTags: w.deletedTags ?? [],
                         cursor: w.cursor ?? since, full: w.full ?? (since == 0))
    }

    // MARK: Games

    public enum PutOutcome: Equatable, Sendable {
        /// Stored; the server's clamped time.
        case stored(timestamp: Int64)
        /// The server kept a newer version. With the patched Worker it comes back here; otherwise nil and the
        /// record must be pulled again (dossier bug 8.1).
        case older(serverCopy: GameRecord?)
        /// Deleted on the server after this edit: the deletion wins.
        case deleted
    }

    public struct PutResult: Sendable {
        public let outcome: PutOutcome
    }

    struct WirePut: Decodable {
        let success: Bool?
        let timestamp: Int64?
        let accepted: Bool?
        let rejected: String?
        let game: GameRecord?
    }

    private struct GameBody: Encodable { let game: GameRecord }

    public func putGame(_ game: GameRecord) async throws -> PutResult {
        let w: WirePut = try await api.send("POST", "api/games", body: GameBody(game: game))
        if w.success == false {
            if w.rejected == "deleted" { return PutResult(outcome: .deleted) }
            throw APIError.rejected(status: 200, message: w.rejected ?? "Not stored")
        }
        if w.accepted == false {
            var copy = w.game
            if copy != nil, let ts = w.timestamp { copy?.ts = ts }
            return PutResult(outcome: .older(serverCopy: copy))
        }
        return PutResult(outcome: .stored(timestamp: w.timestamp ?? game.ts ?? 0))
    }

    public enum DeleteOutcome: Equatable, Sendable {
        case deleted
        /// Patched Worker only: someone edited the game after this deletion was made; the edit wins.
        case newer(serverCopy: GameRecord?)
    }

    struct WireDelete: Decodable {
        let success: Bool?
        let rejected: String?
        let game: GameRecord?
    }

    /// `at` is when the user deleted it (ms); the patched Worker uses it for the tombstone (bug 8.16).
    public func deleteGame(id: String, at: Int64) async throws -> DeleteOutcome {
        let r = try await api.raw("DELETE", "api/games/\(PathEncoding.encodeSegments(id).replacingOccurrences(of: "/", with: "%2F"))",
                                  query: ["ts": String(at)], body: nil, headers: [:])
        let w = try? JSONFileStore.makeDecoder().decode(WireDelete.self, from: r.body)
        if w?.success == false, w?.rejected == "newer" { return .newer(serverCopy: w?.game) }
        return .deleted
    }

    // MARK: Tags

    private struct TagsBody: Encodable { let tags: [GameTag] }
    private struct OK: Decodable { let success: Bool? }

    public func putTags(_ tags: [GameTag]) async throws {
        let _: OK = try await api.send("POST", "api/tags/batch", body: TagsBody(tags: tags))
    }

    public func deleteTag(id: String) async throws {
        _ = try await api.raw("DELETE", "api/tags/\(Self.segment(id))", body: nil, headers: [:])
    }

    // MARK: Files

    public func uploadScreenshot(_ data: Data, gameId: String, filename: String, mime: String) async throws {
        var m = Multipart()
        m.add(name: "gameId", value: gameId)
        m.add(name: "filename", value: filename)
        m.add(name: "file", filename: filename, mime: mime, data: data)
        _ = try await post("api/screenshots", m)
    }

    public func deleteScreenshot(serverId: String) async throws {
        _ = try await api.raw("DELETE", "api/screenshots/\(Self.segment(serverId))", body: nil, headers: [:])
    }

    public func uploadThumb(_ data: Data, filename: String, mime: String) async throws {
        var m = Multipart()
        m.add(name: "filename", value: filename)
        m.add(name: "file", filename: filename, mime: mime, data: data)
        _ = try await post("api/thumbs", m)
    }

    public func uploadCover(_ data: Data, filename: String) async throws {
        var m = Multipart()
        m.add(name: "filename", value: filename)
        m.add(name: "file", filename: filename, mime: "image/jpeg", data: data)
        _ = try await post("api/covers", m)
    }

    struct WireSave: Decodable { let filename: String? }

    /// `link=0` asks the patched Worker to only store the file: the app then sets `saveFile` through the normal,
    /// last-writer-wins game update (bug 8.8). The live Worker ignores it and links the game itself.
    /// Returns the stored name (authoritative).
    public func uploadSave(_ data: Data, gameId: String, filename: String) async throws -> String {
        var m = Multipart()
        m.add(name: "gameId", value: gameId)
        m.add(name: "filename", value: filename)
        m.add(name: "link", value: "0")
        m.add(name: "file", filename: filename, mime: "application/zip", data: data)
        let r = try await post("api/saves", m)
        return (try? JSONFileStore.makeDecoder().decode(WireSave.self, from: r.body))?.filename ?? filename
    }

    public func deleteSave(gameId: String, filename: String) async throws {
        _ = try await api.raw("DELETE", "api/saves/\(Self.segment(gameId))", query: ["link": "0", "filename": filename],
                              body: nil, headers: [:])
    }

    private func post(_ path: String, _ m: Multipart) async throws -> HTTPResponse {
        try await api.raw("POST", path, body: m.body, headers: ["Content-Type": m.contentType])
    }

    static func segment(_ s: String) -> String {
        PathEncoding.encodeSegments(s).replacingOccurrences(of: "/", with: "%2F")
    }

    // MARK: Assets

    public enum AssetKind: String, Sendable {
        case covers, screenshots, thumbs, saves
    }

    /// `/assets/<kind>/<name>?token=<asset token>`. Cache by `kind/name`, never by this URL: the token rotates.
    public static func assetURL(base: URL, kind: AssetKind, filename: String, token: String) -> URL? {
        var s = base.absoluteString
        if !s.hasSuffix("/") { s += "/" }
        var c = URLComponents(string: s + "assets/\(kind.rawValue)/" + segment(filename))
        c?.percentEncodedQueryItems = [URLQueryItem(name: "token", value: token.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))))]
        return c?.url
    }

    // MARK: IGDB

    private struct QueryBody: Encodable { let query: String }
    private struct DetailsBody: Encodable { let igdbId: Int }

    /// The live proxy answers 200 with IGDB's error object when IGDB fails (bug 8.6): that is an error, not "no games".
    public func igdbSearch(_ query: String) async throws -> [IGDBGame] {
        let r = try await api.raw("POST", "api/igdb/search", body: try JSONEncoder().encode(QueryBody(query: query)),
                                  headers: ["Content-Type": "application/json"])
        if let list = try? JSONFileStore.makeDecoder().decode([IGDBGame].self, from: r.body) { return list }
        throw APIError.server(status: 502)
    }

    public func igdbDetails(_ igdbId: Int) async throws -> IGDBGame? {
        let r = try await api.raw("POST", "api/igdb/details", body: try JSONEncoder().encode(DetailsBody(igdbId: igdbId)),
                                  headers: ["Content-Type": "application/json"])
        if String(decoding: r.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "null" { return nil }
        if let g = try? JSONFileStore.makeDecoder().decode(IGDBGame.self, from: r.body), g.id != 0 { return g }
        throw APIError.server(status: 502)
    }

    // MARK: Activity (patched Worker; 404 on the live one)

    struct ActivityBody: Encodable { let events: [WireActivity] }

    struct WireActivity: Encodable {
        let id: String
        let section: String
        let kind: String
        let itemId: String
        let title: String
        let at: Int64
        let value: Double?
        let timestamp: Int64
    }

    public func postActivity(_ events: [ActivityEvent]) async throws {
        let wire = events.map { e in
            WireActivity(id: e.id.uuidString.lowercased(), section: e.section.rawValue, kind: e.kind.rawValue, itemId: e.itemId,
                         title: e.title, at: Int64((e.at.timeIntervalSince1970 * 1000).rounded()),
                         value: e.value.map { NSDecimalNumber(decimal: $0).doubleValue },
                         timestamp: Int64((e.at.timeIntervalSince1970 * 1000).rounded()))
        }
        let _: OK = try await api.send("POST", "api/activity/batch", body: ActivityBody(events: wire))
    }

    /// Removes an event the phone removed; the server keeps its own tombstone, so sending it again never brings it back.
    public func deleteActivity(id: UUID) async throws {
        _ = try await api.raw("DELETE", "api/activity/\(id.uuidString.lowercased())", body: nil, headers: [:])
    }
}

/// An IGDB game as the proxy returns it (`/api/igdb/search`, `/api/igdb/details`).
public struct IGDBGame: Decodable, Equatable, Sendable, Identifiable {
    public struct Named: Decodable, Equatable, Sendable { public let name: String?; public let abbreviation: String? }
    public struct Cover: Decodable, Equatable, Sendable { public let image_id: String? }
    public struct Company: Decodable, Equatable, Sendable {
        public struct Inner: Decodable, Equatable, Sendable { public let name: String? }
        public let company: Inner?
        public let developer: Bool?
        public let publisher: Bool?
    }
    public struct TimeToBeat: Decodable, Equatable, Sendable {
        public let normally: Double?
        public let completely: Double?
        public let hastily: Double?
    }

    public let id: Int
    public let name: String?
    public let summary: String?
    public let cover: Cover?
    public let genres: [Named]?
    public let platforms: [Named]?
    public let involved_companies: [Company]?
    public let first_release_date: Double?
    public let time_to_beat: TimeToBeat?

    public var platformNames: [String] {
        (platforms ?? []).compactMap { p in [p.abbreviation, p.name].compactMap { $0 }.first { !$0.isEmpty } }
    }

    public var year: Int? {
        guard let t = first_release_date else { return nil }
        return Calendar.gamesUTC.component(.year, from: Date(timeIntervalSince1970: t))
    }

    public var smallCoverURL: URL? {
        cover?.image_id.flatMap { URL(string: GameCover.igdb($0, size: "t_cover_small")) }
    }

    /// The web's mapping after picking a result (`app.js` fillFromIGDB), plus the release date it never set.
    public func apply(to g: inout GameRecord) {
        g.title = name ?? g.title
        g.igdbId = id
        let companies = involved_companies ?? []
        g.developer = companies.filter { $0.developer == true }.compactMap { $0.company?.name }.joined(separator: ", ")
        g.publisher = companies.filter { $0.publisher == true }.compactMap { $0.company?.name }.joined(separator: ", ")
        if let first = platformNames.first { g.platform = first }
        g.genres = (genres ?? []).compactMap(\.name)
        if let t = first_release_date {
            let date = Date(timeIntervalSince1970: t)
            g.releaseYear = Calendar.gamesUTC.component(.year, from: date)
            g.releaseDate = GameFormat.day(date, calendar: .gamesUTC)
        }
        g.summary = summary ?? ""
        if let image = cover?.image_id { g.coverUrl = GameCover.igdb(image) }
    }

    /// `details.time_to_beat` in seconds -> story and 100% hours (storySides stays manual, like the web).
    public func applyTimeToBeat(to g: inout GameRecord) {
        guard let t = time_to_beat else { return }
        var p = g.playtime ?? GamePlaytime(story: nil, storySides: nil, completionist: nil)
        if let n = t.normally, n > 0 { p.story = Int((n / 3600).rounded()) }
        if let c = t.completely, c > 0 { p.completionist = Int((c / 3600).rounded()) }
        g.playtime = p
    }
}

extension Calendar {
    static var gamesUTC: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
}

/// multipart/form-data, as the web's FormData sends it (fields `file`, `gameId`, `filename`).
public struct Multipart: Sendable {
    public let boundary: String
    public private(set) var body = Data()

    public init(boundary: String = "nowfrog-\(UUID().uuidString)") {
        self.boundary = boundary
    }

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    static func quoted(_ s: String) -> String {
        s.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "%22")
    }

    public mutating func add(name: String, value: String) {
        if body.isEmpty == false { body.removeLast(boundary.utf8.count + 6) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"\r\n\r\n".utf8))
        body.append(Data(value.utf8))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    }

    public mutating func add(name: String, filename: String, mime: String, data: Data) {
        if body.isEmpty == false { body.removeLast(boundary.utf8.count + 6) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(Self.quoted(name))\"; filename=\"\(Self.quoted(filename))\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    }
}

/// Reads a JWT's `exp` without verifying it (to refresh before it runs out).
public enum JWTPeek {
    public static func expiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var s = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = obj["exp"] as? NSNumber else { return nil }
        return Date(timeIntervalSince1970: exp.doubleValue)
    }
}

/// Screenshot names are content-addressed: `<gameId>_<first 8 hex of SHA-256>.<ext>` (the PC sync relies on it).
public enum ScreenshotName {
    public static func make(gameId: String, data: Data, ext: String) -> String {
        "\(gameId)_\(String(SHA256.hex(data).prefix(8))).\(ext.lowercased())"
    }

    public static func mime(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        default: return "image/jpeg"
        }
    }
}
