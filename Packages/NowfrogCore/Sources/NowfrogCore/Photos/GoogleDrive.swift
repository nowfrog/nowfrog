import Foundation

/// Google sign-in for the Photos originals: OAuth 2.0 for an iOS client (PKCE, no client secret), scope `drive`
/// (read the originals and move the ones Andrea deletes to the Drive trash; nothing else is ever changed). The client id
/// comes from the build-time `services.json` (key `googleDriveClientId`), never the repo.
public struct GoogleOAuthConfig: Sendable, Equatable {
    public static let scope = "https://www.googleapis.com/auth/drive"
    public let clientID: String

    public init(clientID: String) {
        self.clientID = clientID
    }

    /// A config from a raw (possibly missing or blank) client id.
    public static func make(_ raw: String?) -> GoogleOAuthConfig? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return GoogleOAuthConfig(clientID: t)
    }

    /// The client id reversed (`com.googleusercontent.apps.<id>`): the URL scheme Google redirects iOS clients to.
    public var redirectScheme: String { clientID.split(separator: ".").reversed().joined(separator: ".") }
    public var redirectURI: String { redirectScheme + ":/oauth2redirect" }
}

public struct PKCE: Sendable, Equatable {
    public let verifier: String

    public init(verifier: String) {
        self.verifier = verifier
    }

    public static func random() -> PKCE {
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &rng) }
        return PKCE(verifier: base64URL(Data(bytes)))
    }

    public var challenge: String { PKCE.base64URL(Data(SHA256.digest(Data(verifier.utf8)))) }

    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public struct GoogleTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var expiresAt: Date
    public var refreshToken: String?
    /// The scopes Google granted (space-separated); nil for tokens saved before it was recorded (read-only ones).
    public var scope: String?

    public init(accessToken: String, expiresAt: Date, refreshToken: String?, scope: String? = nil) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.refreshToken = refreshToken
        self.scope = scope
    }

    /// Whether these tokens may move files to the Drive trash (the full `drive` scope was granted).
    public var canTrash: Bool {
        (scope ?? "").split(separator: " ").contains { $0 == GoogleOAuthConfig.scope }
    }
}

public enum GoogleDriveError: Error, Equatable, LocalizedError {
    case notConfigured
    case notConnected
    case auth(String)
    case libraryNotFound
    case notFound(String)
    case http(Int)
    /// The tokens lack the scope to trash files (connected before deleting existed, or the grant was narrowed).
    case needsReconnect

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Google Drive is not set up in this build"
        case .notConnected: return "Connect Google Drive in Settings › Photos to open originals"
        case .auth(let why): return "Google sign-in failed: \(why)"
        case .libraryNotFound: return "The photo library folder was not found on Google Drive (no .nowfrog-photos marker)"
        case .notFound(let path): return "Not found on Google Drive: \(path)"
        case .http(let status): return "Google Drive answered \(status)"
        case .needsReconnect: return "Reconnect Google Drive to delete photos"
        }
    }
}

/// Where the tokens live (the app: the Keychain). `save(nil)` forgets them.
public protocol GoogleTokenStoring: Sendable {
    func load() async -> GoogleTokens?
    func save(_ tokens: GoogleTokens?) async
}

public actor MemoryGoogleTokens: GoogleTokenStoring {
    private var tokens: GoogleTokens?

    public init(_ tokens: GoogleTokens?) {
        self.tokens = tokens
    }

    public func load() -> GoogleTokens? { tokens }
    public func save(_ tokens: GoogleTokens?) { self.tokens = tokens }
}

public enum GoogleOAuth {
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!

    public static func authorizationURL(_ config: GoogleOAuthConfig, pkce: PKCE, state: String) -> URL {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: GoogleOAuthConfig.scope),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        return c.url!
    }

    /// The code from the redirect, only when its state is ours.
    public static func code(from redirect: URL, state: String) -> String? {
        let items = URLComponents(url: redirect, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state else { return nil }
        return items.first { $0.name == "code" }?.value
    }

    private struct TokenResponse: Decodable {
        let access_token: String?
        let expires_in: Double?
        let refresh_token: String?
        let scope: String?
        let error: String?
        let error_description: String?
    }

    static func form(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let s = fields.map { k, v in "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)" }.joined(separator: "&")
        return Data(s.utf8)
    }

    private static func post(_ fields: [(String, String)], transport: any HTTPTransport) async throws -> TokenResponse {
        let req = HTTPRequest(method: "POST", url: tokenURL, headers: ["Content-Type": "application/x-www-form-urlencoded",
                                                                       "Accept": "application/json"], body: form(fields))
        let r = try await transport.send(req)
        let t = try? JSONDecoder().decode(TokenResponse.self, from: r.body)
        if r.status == 400 || r.status == 401, t?.error == "invalid_grant" { throw GoogleDriveError.notConnected }
        guard r.status == 200, let t, t.access_token != nil else {
            throw GoogleDriveError.auth(t?.error_description ?? t?.error ?? "HTTP \(r.status)")
        }
        return t
    }

    public static func exchange(code: String, pkce: PKCE, config: GoogleOAuthConfig, transport: any HTTPTransport,
                                now: Date = Date()) async throws -> GoogleTokens {
        let t = try await post([("grant_type", "authorization_code"), ("code", code), ("code_verifier", pkce.verifier),
                                ("client_id", config.clientID), ("redirect_uri", config.redirectURI)], transport: transport)
        return GoogleTokens(accessToken: t.access_token!, expiresAt: now.addingTimeInterval(t.expires_in ?? 3600),
                            refreshToken: t.refresh_token, scope: t.scope)
    }

    /// A new access token; the refresh token is kept when Google does not send a new one.
    public static func refresh(_ tokens: GoogleTokens, config: GoogleOAuthConfig, transport: any HTTPTransport,
                               now: Date = Date()) async throws -> GoogleTokens {
        guard let rt = tokens.refreshToken else { throw GoogleDriveError.notConnected }
        let t = try await post([("grant_type", "refresh_token"), ("refresh_token", rt), ("client_id", config.clientID)],
                               transport: transport)
        return GoogleTokens(accessToken: t.access_token!, expiresAt: now.addingTimeInterval(t.expires_in ?? 3600),
                            refreshToken: t.refresh_token ?? rt, scope: t.scope ?? tokens.scope)
    }
}

/// Drive access to the photo library: read the originals, move deleted ones to the trash. The library folder is found by its marker file (`.nowfrog-photos`),
/// never by name (the PC renames it with a date after each run). A manifest path (`2019/<name>`, `Senza data/<name>`)
/// resolves folder by folder; ids are cached by path ("" = the root) and a 404 re-resolves once.
public actor GoogleDriveClient {
    public static let marker = ".nowfrog-photos"
    static let api = "https://www.googleapis.com/drive/v3/files"

    let config: GoogleOAuthConfig
    let transport: any HTTPTransport
    let tokens: any GoogleTokenStoring
    let now: @Sendable () -> Date
    private var ids: [String: String]
    private let persist: (@Sendable ([String: String]) -> Void)?

    public init(config: GoogleOAuthConfig, transport: any HTTPTransport, tokens: any GoogleTokenStoring,
                cachedIDs: [String: String] = [:], persist: (@Sendable ([String: String]) -> Void)? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.transport = transport
        self.tokens = tokens
        self.ids = cachedIDs
        self.persist = persist
        self.now = now
    }

    public func cachedIDs() -> [String: String] { ids }

    public func forgetCache() {
        ids = [:]
        persist?(ids)
    }

    /// The single-quoted literal for a Drive query.
    public static func quoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    // MARK: Auth

    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard var t = await tokens.load() else { throw GoogleDriveError.notConnected }
        if forceRefresh || t.expiresAt < now().addingTimeInterval(60) {
            do {
                t = try await GoogleOAuth.refresh(t, config: config, transport: transport, now: now())
            } catch GoogleDriveError.notConnected {
                await tokens.save(nil)
                throw GoogleDriveError.notConnected
            }
            await tokens.save(t)
        }
        return t.accessToken
    }

    /// Sends with the access token; a 401 refreshes the token once and retries.
    func authorized(_ build: (String) -> HTTPRequest) async throws -> HTTPResponse {
        var r = try await transport.send(build(try await accessToken()))
        if r.status == 401 {
            r = try await transport.send(build(try await accessToken(forceRefresh: true)))
            if r.status == 401 { throw GoogleDriveError.notConnected }
        }
        return r
    }

    /// The headers a streaming request (AVPlayer, a download task) needs right now.
    public func authorizationHeaders() async throws -> [String: String] {
        ["Authorization": "Bearer \(try await accessToken())"]
    }

    // MARK: Lookup

    private struct FileList: Decodable {
        struct File: Decodable { let id: String; let parents: [String]? }
        let files: [File]
    }

    private func list(_ q: String, fields: String) async throws -> [FileList.File] {
        var c = URLComponents(string: Self.api)!
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "fields", value: fields),
                        URLQueryItem(name: "spaces", value: "drive"), URLQueryItem(name: "pageSize", value: "10")]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let url = c.url!
        let r = try await authorized { HTTPRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \($0)", "Accept": "application/json"]) }
        guard r.status == 200 else { throw GoogleDriveError.http(r.status) }
        return (try? JSONDecoder().decode(FileList.self, from: r.body).files) ?? []
    }

    /// The library folder's id (the parent of the marker file).
    public func libraryRoot() async throws -> String {
        if let id = ids[""] { return id }
        let files = try await list("name = \(Self.quoted(Self.marker)) and trashed = false", fields: "files(id,parents)")
        guard let root = files.lazy.compactMap({ $0.parents?.first }).first else { throw GoogleDriveError.libraryNotFound }
        remember("", root)
        return root
    }

    private func remember(_ path: String, _ id: String) {
        ids[path] = id
        persist?(ids)
    }

    /// The file id of a manifest path.
    public func fileID(path: String) async throws -> String {
        if let id = ids[path] { return id }
        var parent = try await libraryRoot()
        var prefix = ""
        for part in path.split(separator: "/").map(String.init) {
            prefix = prefix.isEmpty ? part : prefix + "/" + part
            if let id = ids[prefix] {
                parent = id
                continue
            }
            let q = "\(Self.quoted(parent)) in parents and name = \(Self.quoted(part)) and trashed = false"
            guard let id = try await list(q, fields: "files(id)").first?.id else { throw GoogleDriveError.notFound(path) }
            remember(prefix, id)
            parent = id
        }
        return parent
    }

    /// The `alt=media` URL of a file id.
    public static func mediaURL(_ id: String) -> URL {
        URL(string: "\(api)/\(PathEncoding.encodeSegments(id))?alt=media")!
    }

    /// The URL and current auth headers to stream or download the original at `path` (resolved, not fetched).
    public func mediaRequest(path: String) async throws -> (url: URL, headers: [String: String]) {
        (Self.mediaURL(try await fileID(path: path)), try await authorizationHeaders())
    }

    /// Drops a path's cached ids (the file and its folders, not the root) so the next lookup asks Drive again.
    public func invalidate(path: String) {
        var prefix = ""
        for part in path.split(separator: "/") {
            prefix = prefix.isEmpty ? String(part) : prefix + "/" + part
            ids[prefix] = nil
        }
        persist?(ids)
    }

    /// The original's bytes.
    public func download(path: String, maxBytes: Int? = 200_000_000) async throws -> Data {
        for attempt in 0..<2 {
            let url = Self.mediaURL(try await fileID(path: path))
            let r = try await authorized { HTTPRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \($0)"], maxBytes: maxBytes) }
            if r.status == 200 { return r.body }
            if r.status == 404 && attempt == 0 {
                invalidate(path: path)
                continue
            }
            throw r.status == 404 ? GoogleDriveError.notFound(path) : GoogleDriveError.http(r.status)
        }
        throw GoogleDriveError.notFound(path)
    }

    // MARK: Trash

    /// Whether the stored tokens may trash files (false: not connected, or connected with the read-only scope).
    public func canTrash() async -> Bool {
        await tokens.load()?.canTrash ?? false
    }

    private struct DriveErrorBody: Decodable {
        struct Inner: Decodable {
            struct Reason: Decodable { let reason: String? }
            let errors: [Reason]?
            let details: [Reason]?
        }
        let error: Inner?
    }

    /// Is a 403 body Drive's "this token's scope is not enough"?
    static func isScopeError(_ body: Data) -> Bool {
        guard let e = (try? JSONDecoder().decode(DriveErrorBody.self, from: body))?.error else { return false }
        let reasons = ((e.errors ?? []) + (e.details ?? [])).compactMap(\.reason)
        return reasons.contains { $0 == "insufficientPermissions" || $0 == "ACCESS_TOKEN_SCOPE_INSUFFICIENT" || $0 == "insufficientScopes" }
    }

    /// Moves the file at a manifest path to the Google Drive trash (`PATCH files/{id}` `{"trashed": true}`; Andrea can
    /// restore it from Drive for 30 days). Tokens without the full scope throw `needsReconnect` before asking Drive.
    public func trash(path: String) async throws {
        guard await canTrash() else {
            if await tokens.load() == nil { throw GoogleDriveError.notConnected }
            throw GoogleDriveError.needsReconnect
        }
        for attempt in 0..<2 {
            let url = URL(string: "\(Self.api)/\(PathEncoding.encodeSegments(try await fileID(path: path)))?fields=id,trashed")!
            let body = Data(#"{"trashed":true}"#.utf8)
            let r = try await authorized {
                HTTPRequest(method: "PATCH", url: url, headers: ["Authorization": "Bearer \($0)", "Content-Type": "application/json",
                                                                 "Accept": "application/json"], body: body)
            }
            switch r.status {
            case 200:
                invalidateFile(path: path)
                return
            case 404 where attempt == 0:
                invalidate(path: path)
                continue
            case 404:
                throw GoogleDriveError.notFound(path)
            case 403 where Self.isScopeError(r.body):
                throw GoogleDriveError.needsReconnect
            default:
                throw GoogleDriveError.http(r.status)
            }
        }
        throw GoogleDriveError.notFound(path)
    }

    /// Forgets the file's own cached id (its folders stay cached).
    private func invalidateFile(path: String) {
        ids[path] = nil
        persist?(ids)
    }
}
