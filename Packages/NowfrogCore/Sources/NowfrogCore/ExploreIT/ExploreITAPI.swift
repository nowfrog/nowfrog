import Foundation

/// Where the ExploreIT adapter finds its server and token (the app: endpoints + Keychain).
public protocol ExploreSession: Sendable {
    func baseURL() async -> URL?
    /// The 30-day JWT (Bearer on `/api/*`, and the key to `/photos/*`).
    func token() async -> String?
    func save(token: String?) async
}

/// A `settings` row: a JSON string and its last-modified time (ms).
public struct ExploreSettingValue: Codable, Equatable, Sendable {
    public var value: String?
    public var timestamp: Int64

    public init(value: String?, timestamp: Int64) {
        self.value = value
        self.timestamp = timestamp
    }

    enum CodingKeys: String, CodingKey { case value, timestamp }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = try? c.decodeIfPresent(String.self, forKey: .value)
        if let t = try? c.decodeIfPresent(Int64.self, forKey: .timestamp) {
            timestamp = t
        } else if let d = try? c.decodeIfPresent(Double.self, forKey: .timestamp), d.isFinite {
            timestamp = Int64(d)
        } else {
            timestamp = 0
        }
    }
}

/// The two settings keys the clients use (dossier §2.3).
public enum ExploreSettingKey {
    public static let rowTexts = "row_texts"
    public static let order = "profile_photo_order"
    public static let all = [rowTexts, order]
}

/// The ExploreIT Worker's HTTP API (dossier §3), the calls a phone may make (§10).
public struct ExploreITAPI: Sendable {
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    // MARK: Auth

    struct TokenBody: Decodable { let token: String }
    struct PasswordBody: Encodable { let password: String }

    /// `POST /api/auth/login` → the JWT. A wrong password answers 401 after ~2 s.
    public func login(password: String) async throws -> String {
        let r: TokenBody = try await api.send("POST", "api/auth/login", body: PasswordBody(password: password))
        return r.token
    }

    /// `POST /api/auth/refresh` (Bearer) → a new 30-day token.
    public func refresh() async throws -> String {
        let r = try await api.raw("POST", "api/auth/refresh", body: nil, headers: [:])
        return try (api.decode(r) as TokenBody).token
    }

    // MARK: Photos

    /// `GET /api/photos` without `limit`: every photo, newest first (a plain array).
    public func photos() async throws -> [ExplorePhoto] {
        let r = try await api.raw("GET", "api/photos", body: nil, headers: [:])
        do {
            return try ExplorePhoto.decodeList(r.body)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    /// `POST /api/photos` (multipart `photo`, `hashtags`, `rating`, plus `id` which the patched Worker keeps so a
    /// retried upload cannot create a second copy; the live one ignores it and picks its own id).
    public func upload(_ data: Data, filename: String, mime: String, hashtags: String, rating: Int, id: String) async throws -> ExplorePhoto {
        var form = Multipart()
        form.add(name: "photo", filename: filename, mime: mime, data: data)
        form.add(name: "hashtags", value: hashtags)
        form.add(name: "rating", value: String(rating))
        form.add(name: "id", value: id)
        let r = try await api.raw("POST", "api/photos", body: form.body, headers: ["Content-Type": form.contentType])
        return try api.decode(r)
    }

    struct UpdateBody: Encodable {
        let hashtags: String
        let rating: Int
        let timestamp: Int64
    }

    /// `PUT /api/photos/:id`: a full replace, so both fields always go (bug B12).
    public func update(id: String, hashtags: String, rating: Int, timestamp: Int64) async throws {
        _ = try await api.raw("PUT", "api/photos/\(PathEncoding.encodeSegments(id))",
                              body: try JSONFileStore.makeEncoder().encodeCompact(UpdateBody(hashtags: hashtags, rating: rating, timestamp: timestamp)),
                              headers: ["Content-Type": "application/json"])
    }

    /// `DELETE /api/photos/:id` (writes the tombstone the PC sync carries over).
    public func delete(id: String) async throws {
        _ = try await api.raw("DELETE", "api/photos/\(PathEncoding.encodeSegments(id))", body: nil, headers: [:])
    }

    // MARK: Settings

    public func setting(_ key: String) async throws -> ExploreSettingValue {
        try await api.get("api/settings/\(PathEncoding.encodeSegments(key))")
    }

    struct SettingBody: Encodable {
        let value: String
        let timestamp: Int64
    }

    public func putSetting(_ key: String, value: String, timestamp: Int64) async throws {
        _ = try await api.raw("PUT", "api/settings/\(PathEncoding.encodeSegments(key))",
                              body: try JSONFileStore.makeEncoder().encodeCompact(SettingBody(value: value, timestamp: timestamp)),
                              headers: ["Content-Type": "application/json"])
    }

    // MARK: Images

    public enum ImageVariant: String, Sendable, CaseIterable {
        /// 300×300 JPEG.
        case thumb
        /// ≤ 1600 px JPEG for the viewer.
        case view
        /// The file as uploaded.
        case original
    }

    /// `/photos/thumb/<f>`, `/photos/view/<f>`, `/photos/<f>`. Never carries the token: it goes in the header only
    /// (bug B18: tokens in URLs end up in logs, caches and crash reports).
    public static func imageURL(base: URL, variant: ImageVariant, filename: String) -> URL {
        var s = base.absoluteString
        if !s.hasSuffix("/") { s += "/" }
        let name = PathEncoding.encodeSegments(filename.replacingOccurrences(of: "/", with: ""))
        switch variant {
        case .thumb: s += "photos/thumb/\(name)"
        case .view: s += "photos/view/\(name)"
        case .original: s += "photos/\(name)"
        }
        return URL(string: s)!
    }

    /// The image request: `Authorization: Bearer <token>` (patched Worker, `backend/exploreit`), no query string.
    public static func imageRequest(base: URL, variant: ImageVariant, filename: String, token: String) -> HTTPRequest {
        HTTPRequest(method: "GET", url: imageURL(base: base, variant: variant, filename: filename),
                    headers: ["Authorization": "Bearer \(token)", "Accept": "image/*"])
    }

    public static func mime(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        default: return "image/jpeg"
        }
    }
}
