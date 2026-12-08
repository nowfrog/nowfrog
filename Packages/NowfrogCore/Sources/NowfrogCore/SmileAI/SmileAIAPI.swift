import Foundation

/// The SmileAI cloud (Cloudflare Pages Functions `cloud-ai`, dossier §3.2). Every call but login carries the
/// bearer token. Media URLs never carry the token: the app sends it as a header (dossier bug 14).
public struct SmileAIAPI: Sendable {
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    // MARK: Auth and storage

    struct LoginBody: Encodable { let password: String }
    struct TokenReply: Decodable { let token: String }

    public func login(password: String) async throws -> String {
        let r: TokenReply = try await api.send("POST", "api/login", body: LoginBody(password: password))
        return r.token
    }

    public func storage() async throws -> SmileStorage {
        try await api.get("api/storage-info")
    }

    // MARK: Lists

    public struct Gallery: Sendable {
        public var items: [SmileMedia]
        /// True when the server sends a `prompt` key (patched server).
        public var promptsSupported: Bool
    }

    struct ItemDTO: Decodable {
        let name: String
        let type: String?
        let date: String
        let size: Int64?
        let etag: String?
        let tag: String?
        let model: String?
        let categorized: Bool?
        let prompt: String?
        let hasPrompt: Bool

        enum CodingKeys: String, CodingKey { case name, type, date, size, etag, tag, model, categorized, prompt }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            type = try c.decodeIfPresent(String.self, forKey: .type)
            date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
            size = try c.decodeIfPresent(Int64.self, forKey: .size)
            etag = try c.decodeIfPresent(String.self, forKey: .etag)
            tag = try c.decodeIfPresent(String.self, forKey: .tag)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            categorized = try c.decodeIfPresent(Bool.self, forKey: .categorized)
            prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
            hasPrompt = c.contains(.prompt)
        }

        func media(_ folder: SmileFolder) -> SmileMedia {
            let kind: SmileMediaKind = type == "video" ? .video : (type == "image" ? .image : (SmileNames.kind(name) ?? (folder == .tiky ? .video : .image)))
            return SmileMedia(name: name, folder: folder, kind: folder == .tiky ? .video : kind,
                              date: SmileFormat.parseDate(date) ?? Date(timeIntervalSince1970: 0), size: size ?? 0, etag: etag ?? "",
                              tag: tag.flatMap { $0.isEmpty ? nil : $0 }, model: model.flatMap { $0.isEmpty ? nil : $0 },
                              prompt: prompt.flatMap { $0.isEmpty ? nil : $0 },
                              categorized: folder == .tiky ? true : (categorized ?? false))
        }
    }

    struct ListDTO: Decodable { let items: [ItemDTO] }

    public func gallery() async throws -> Gallery {
        let r: ListDTO = try await api.get("api/ai")
        return Gallery(items: r.items.map { $0.media(.ai) }, promptsSupported: r.items.contains { $0.hasPrompt })
    }

    public func shorts() async throws -> [SmileMedia] {
        let r: ListDTO = try await api.get("api/tiky")
        return r.items.map { $0.media(.tiky) }
    }

    // MARK: Changes

    func postJSON(_ path: String, _ object: [String: Any]) async throws -> HTTPResponse {
        let body = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return try await api.raw("POST", path, body: body, headers: ["Content-Type": "application/json"])
    }

    /// Tag and model of an AI item (`POST /api/categorize`). nil or empty values are sent as null (cleared).
    public func categorize(name: String, tag: String?, model: String?, prompt: String?) async throws {
        func value(_ s: String?) -> Any {
            guard let s, !s.isEmpty else { return NSNull() }
            return s
        }
        _ = try await postJSON("api/categorize", ["name": name, "tag": value(tag), "model": value(model), "prompt": value(prompt)])
    }

    /// Deletes an AI item. Already gone (404) counts as done.
    public func delete(name: String) async throws {
        do {
            _ = try await postJSON("api/delete", ["name": name])
        } catch APIError.rejected(let status, _) where status == 404 {
            return
        }
    }

    /// Shorts have no delete route: `tiky-delete-files` deletes and logs the names so the PC sync removes its copies
    /// instead of uploading them again (dossier §10, bug 9).
    public func deleteShorts(names: [String]) async throws {
        _ = try await postJSON("api/sync", ["action": "tiky-delete-files", "names": names])
    }

    // MARK: Upload

    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func uploadPath(name: String, folder: SmileFolder) -> String {
        // Built by hand: URLQueryItem leaves '&' and '+' alone, which the server would split or read as a space.
        let n = name.addingPercentEncoding(withAllowedCharacters: unreserved) ?? name
        return "api/upload?folder=\(folder.rawValue)&name=\(n)"
    }

    /// A raw-body upload (`?name=&folder=`, the type in `Content-Type`): no multipart, so the server can stream it.
    public func upload(_ data: Data, name: String, folder: SmileFolder, mime: String) async throws -> SmileUploadResult {
        let path = Self.uploadPath(name: name, folder: folder)
        var request = HTTPRequest(method: "POST", url: try api.url(path, query: [:]), headers: ["Content-Type": mime, "Accept": "application/json"], body: data)
        if case .bearer(let token) = api.auth { request.headers["Authorization"] = "Bearer \(token)" }
        return try Self.parseUpload(try await api.transport.send(request))
    }

    /// The same request without a body, for the app's file uploader (URLSession upload from a file, with progress).
    public static func uploadRequest(base: URL, token: String, name: String, folder: SmileFolder, mime: String) throws -> HTTPRequest {
        let client = APIClient(baseURL: base, auth: .bearer(token), transport: NoTransport())
        return HTTPRequest(method: "POST", url: try client.url(uploadPath(name: name, folder: folder), query: [:]),
                           headers: ["Content-Type": mime, "Accept": "application/json", "Authorization": "Bearer \(token)"])
    }

    /// Maps an upload answer like `APIClient` does: 401 → login, 409/413/400 → refused for good, 5xx → retry.
    public static func parseUpload(_ response: HTTPResponse) throws -> SmileUploadResult {
        switch response.status {
        case 200..<300:
            do {
                return try JSONDecoder().decode(SmileUploadResult.self, from: response.body)
            } catch {
                throw APIError.decoding(String(describing: error))
            }
        case 401, 403: throw APIError.unauthorized
        case 500...: throw APIError.server(status: response.status)
        default: throw APIError.rejected(status: response.status, message: APIClient.message(response.body))
        }
    }

    struct NoTransport: HTTPTransport {
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw APIError.offline }
    }

    // MARK: Additions of the nowfrog patch (backend/smileai): absent on the live server

    struct FavoritesDTO: Decodable { let keys: [String] }

    /// The favourite keys, or nil when the server has no favourites route yet.
    public func favorites() async throws -> Set<String>? {
        let response: HTTPResponse
        do {
            response = try await api.raw("GET", "api/favorites", body: nil, headers: [:])
        } catch APIError.rejected(let status, _) where status == 404 || status == 405 {
            return nil
        }
        // Unknown paths of a Pages project answer with the static site (HTML, 200).
        guard Self.isJSON(response), let dto = try? JSONDecoder().decode(FavoritesDTO.self, from: response.body) else { return nil }
        return Set(dto.keys)
    }

    /// False when the server has no favourites route yet (the favourite then stays on this iPhone).
    public func setFavorite(key: String, on: Bool) async throws -> Bool {
        try await postOptional("api/favorites", ["key": key, "favorite": on])
    }

    /// Activity events (design §6b); false when the route is missing.
    public func postActivity(_ events: [ActivityEvent]) async throws -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let list = try JSONSerialization.jsonObject(with: try encoder.encode(events))
        return try await postOptional("api/activity", ["events": list])
    }

    func postOptional(_ path: String, _ object: [String: Any]) async throws -> Bool {
        do {
            let r = try await postJSON(path, object)
            guard Self.isJSON(r), let obj = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] else { return false }
            return obj["ok"] as? Bool == true
        } catch APIError.rejected(let status, _) where status == 404 || status == 405 {
            return false
        }
    }

    static func isJSON(_ r: HTTPResponse) -> Bool {
        let type = r.headers.first { $0.key.lowercased() == "content-type" }?.value.lowercased() ?? ""
        return type.contains("json")
    }

    // MARK: Media

    /// `/media/<key>` with every segment percent-encoded ('#', '?', spaces, accents: dossier bug 11).
    public static func mediaURL(base: URL, key: String) -> URL {
        var b = base.absoluteString
        if !b.hasSuffix("/") { b += "/" }
        return URL(string: b + "media/" + PathEncoding.encodeSegments(key)) ?? base
    }
}
