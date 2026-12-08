import Foundation

/// The TVfrog server (`<base>/admin/api/*.php`, base = the web app's folder, e.g. `https://…/tvfrog/`).
/// Every call but login sends the token as `X-Auth-Token` (dossier §3–4).
public struct TVfrogAPI: Sendable {
    public let baseURL: URL
    let client: APIClient

    public init(baseURL: URL, token: String, transport: HTTPTransport) {
        self.baseURL = baseURL
        client = APIClient(baseURL: baseURL, auth: .header(name: "X-Auth-Token", value: token), transport: transport)
    }

    init(baseURL: URL, token: String?, transport: HTTPTransport) {
        self.init(baseURL: baseURL, token: token ?? "", transport: transport)
    }

    // MARK: Auth

    private struct LoginBody: Encodable {
        let action = "login"
        let password: String
        let deviceName: String
    }

    private struct LoginAnswer: Decodable {
        let success: Bool?
        let token: String?
        let message: String?
    }

    /// Logs in once and returns the token (the server keeps a ring of recent tokens, so never log in on every launch).
    /// `deviceName` is stored next to the token by the patched `auth.php` and ignored by the original one.
    public static func login(baseURL: URL, password: String, deviceName: String, transport: HTTPTransport) async throws -> String {
        let api = APIClient(baseURL: baseURL, auth: .none, transport: transport)
        let answer: LoginAnswer = try await api.send("POST", "admin/api/auth.php", body: LoginBody(password: password, deviceName: deviceName))
        guard answer.success == true, let token = answer.token, !token.isEmpty else { throw APIError.unauthorized }
        return token
    }

    private struct TokenBody: Encodable {
        let action: String
        let token: String
    }

    private struct VerifyAnswer: Decodable { let valid: Bool? }

    public func verify(token: String) async throws -> Bool {
        let api = APIClient(baseURL: baseURL, auth: .none, transport: client.transport)
        let answer: VerifyAnswer = try await api.send("POST", "admin/api/auth.php", body: TokenBody(action: "verify", token: token))
        return answer.valid == true
    }

    /// Frees this device's slot (patched server only; the original answers "Invalid action", which is ignored).
    public func logout(token: String) async {
        let api = APIClient(baseURL: baseURL, auth: .none, transport: client.transport)
        let body = (try? JSONFileStore.makeEncoder().encodeCompact(TokenBody(action: "logout", token: token))) ?? Data()
        _ = try? await api.raw("POST", "admin/api/auth.php", body: body, headers: ["Content-Type": "application/json"])
    }

    // MARK: The data file

    public struct Fetched: Sendable {
        public let document: TVDocument
        public let etag: String?
    }

    /// The whole file, or nil when it has not changed since `etag` (patched server only; the original always sends it).
    public func fetchDocument(etag: String?) async throws -> Fetched? {
        var headers: [String: String] = ["Cache-Control": "no-cache"]
        if let etag { headers["If-None-Match"] = etag }
        let response: HTTPResponse
        do {
            let stamp = String(Int(Date().timeIntervalSince1970 * 1000))
            response = try await client.raw("GET", "admin/api/data_handler.php", query: ["v": stamp], body: nil, headers: headers)
        } catch APIError.rejected(let status, _) where status == 304 {
            return nil
        }
        if response.status == 304 { return nil }
        do {
            return Fetched(document: try TVDocument.decode(response.body), etag: Self.header("ETag", response.headers).map(Self.normalizeETag))
        } catch {
            throw APIError.decoding("The TVfrog data file could not be read (\(error)).")
        }
    }

    public struct OpsResult: Decodable, Sendable, Equatable {
        public let success: Bool?
        /// The file's version before the batch was applied, and after.
        public let before: String?
        public let etag: String?
        public let duplicate: Bool
        public let message: String?

        enum CodingKeys: String, CodingKey { case success, before, etag, duplicate, message }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            success = try c.decodeIfPresent(Bool.self, forKey: .success)
            before = try c.decodeIfPresent(String.self, forKey: .before)
            etag = try c.decodeIfPresent(String.self, forKey: .etag)
            duplicate = try c.decodeIfPresent(Bool.self, forKey: .duplicate) ?? false
            message = try c.decodeIfPresent(String.self, forKey: .message)
        }
    }

    /// Applies a batch on the server under its file lock (`ops.php`, added by backend/tvfrog). A 404 means the
    /// endpoint is not deployed yet.
    public func send(_ batch: TVOpBatch) async throws -> OpsResult {
        let body = try JSONFileStore.makeEncoder().encodeCompact(batch)
        let response = try await client.raw("POST", "admin/api/ops.php", body: body, headers: ["Content-Type": "application/json"])
        let result: OpsResult
        do { result = try JSONFileStore.makeDecoder().decode(OpsResult.self, from: response.body) } catch {
            throw APIError.decoding("Unexpected answer from ops.php")
        }
        guard result.success == true else { throw APIError.rejected(status: response.status, message: result.message ?? "Refused") }
        return result
    }

    /// The original API's only write: the complete file. `If-Match` makes the patched server refuse a stale copy (412).
    public func postWholeDocument(_ doc: TVDocument, ifMatch: String?) async throws {
        var headers = ["Content-Type": "application/json"]
        if let ifMatch { headers["If-Match"] = ifMatch }
        let response = try await client.raw("POST", "admin/api/data_handler.php", body: try doc.serverJSON(), headers: headers)
        let ok = (try? JSONSerialization.jsonObject(with: response.body) as? [String: Any])?["success"] as? Bool
        guard ok == true else { throw APIError.rejected(status: response.status, message: APIClient.message(response.body)) }
    }

    // MARK: Screenshots

    private struct FilesAnswer: Decodable {
        let success: Bool?
        let files: [String]?
        let file: String?
    }

    /// `screenshots/<id>/<name>` paths, in upload order.
    public func screenshots(_ show: ShowID) async throws -> [String] {
        let answer: FilesAnswer = try await client.get("admin/api/screenshots.php", query: ["show": show.key])
        return answer.files ?? []
    }

    /// One JPEG per request (the web app downsizes to 1920 px, quality 0.85 first; so does the app).
    public func uploadScreenshot(_ show: ShowID, jpeg: Data) async throws -> String {
        var form = MultipartForm()
        form.field("show", show.key)
        form.file("file", filename: "shot.jpg", type: "image/jpeg", data: jpeg)
        let response = try await client.raw("POST", "admin/api/screenshots.php", body: form.finished, headers: ["Content-Type": form.contentType])
        let answer = try? JSONDecoder().decode(FilesAnswer.self, from: response.body)
        guard answer?.success == true, let file = answer?.file else {
            throw APIError.rejected(status: response.status, message: APIClient.message(response.body))
        }
        return file
    }

    public func deleteScreenshot(_ show: ShowID, path: String) async throws {
        var form = MultipartForm()
        form.field("action", "delete")
        form.field("show", show.key)
        form.field("name", String(path.split(separator: "/").last ?? ""))
        do {
            _ = try await client.raw("POST", "admin/api/screenshots.php", body: form.finished, headers: ["Content-Type": form.contentType])
        } catch APIError.rejected(let status, _) where status == 404 {
            // Already gone: that is what we wanted.
        }
    }

    /// Screenshots are plain files next to the app (public URLs, unguessable names).
    public func fileURL(_ path: String) -> URL {
        var base = baseURL.absoluteString
        if !base.hasSuffix("/") { base += "/" }
        return URL(string: base + PathEncoding.encodeSegments(path)) ?? baseURL
    }

    /// Apache may append "-gzip" to the ETag and proxies may weaken it ("W/"); the server compares the hash only.
    static func normalizeETag(_ value: String) -> String {
        var v = value.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("W/") { v.removeFirst(2) }
        for suffix in ["-gzip\"", "-br\"", "-deflate\""] where v.hasSuffix(suffix) {
            v = String(v.dropLast(suffix.count)) + "\""
        }
        return v
    }

    static func header(_ name: String, _ headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// `multipart/form-data` for PHP's `$_POST` / `$_FILES`.
struct MultipartForm {
    let boundary = "nowfrog-" + UUID().uuidString
    private var body = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    mutating func field(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func file(_ name: String, filename: String, type: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    /// The body with its closing boundary.
    var finished: Data { body + Data("--\(boundary)--\r\n".utf8) }
}
