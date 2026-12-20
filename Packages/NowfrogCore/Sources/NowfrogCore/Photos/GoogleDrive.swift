import Foundation

/// Google sign-in for the Photos originals: OAuth 2.0 for an iOS client (PKCE, no client secret). Connecting asks for
/// `drive.readonly`; the first delete asks, incrementally (`include_granted_scopes`), for `drive`, the scope that can move
/// a file to the trash (the app never changes anything else). The client id comes from the build-time `services.json`
/// (key `googleDriveClientId`), never the repo.
public struct GoogleOAuthConfig: Sendable, Equatable {
    /// Read the originals (every connection).
    public static let scope = "https://www.googleapis.com/auth/drive.readonly"
    /// Move deleted photos to the Drive trash (asked for only when Andrea first deletes).
    public static let deleteScope = "https://www.googleapis.com/auth/drive"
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
        (scope ?? "").split(separator: " ").contains { $0 == GoogleOAuthConfig.deleteScope }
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
    /// The path is not a file of the archive (`YYYY/<name>` or `Senza data/<name>` under the library folder).
    case notInArchive(String)
    /// More than one file on Drive has this path: nothing is trashed.
    case ambiguous(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Google Drive is not set up in this build"
        case .notConnected: return "Connect Google Drive in Settings › Photos to open originals"
        case .auth(let why): return "Google sign-in failed: \(why)"
        case .libraryNotFound: return "The photo library folder was not found on Google Drive (no .nowfrog-photos marker)"
        case .notFound(let path): return "Not found on Google Drive: \(path)"
        case .http(let status): return "Google Drive answered \(status)"
        case .needsReconnect: return "Reconnect Google Drive to delete photos"
        case .notInArchive: return "not in the archive"
        case .ambiguous(let path): return "several files on Google Drive are named \(path)"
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

    /// The sign-in page. `forDeleting` asks for the scope that can trash files on top of what was granted already.
    public static func authorizationURL(_ config: GoogleOAuthConfig, pkce: PKCE, state: String, forDeleting: Bool = false) -> URL {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: forDeleting ? GoogleOAuthConfig.deleteScope : GoogleOAuthConfig.scope),
            URLQueryItem(name: "include_granted_scopes", value: "true"),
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
        listedAt = [:]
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
    public func authorizationHeaders(forceRefresh: Bool = false) async throws -> [String: String] {
        ["Authorization": "Bearer \(try await accessToken(forceRefresh: forceRefresh))"]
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

    // MARK: Bulk index

    /// One item of a folder listing.
    struct Listed: Decodable {
        let id: String
        let name: String?
        let mimeType: String?
        var isFolder: Bool { mimeType == GoogleDriveClient.folderType }
    }

    /// Every item directly in `parent` (not trashed), all pages of 1000.
    func listAll(in parent: String) async throws -> [Listed] {
        struct Page: Decodable {
            let files: [Listed]?
            let nextPageToken: String?
        }
        var out: [Listed] = []
        var token: String?
        var pages = 0
        repeat {
            var c = URLComponents(string: Self.api)!
            c.queryItems = [URLQueryItem(name: "q", value: "\(Self.quoted(parent)) in parents and trashed = false"),
                            URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType)"),
                            URLQueryItem(name: "spaces", value: "drive"), URLQueryItem(name: "pageSize", value: "1000")]
                + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            let url = c.url!
            let r = try await authorized { HTTPRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \($0)", "Accept": "application/json"]) }
            guard r.status == 200 else { throw GoogleDriveError.http(r.status) }
            let page = try JSONDecoder().decode(Page.self, from: r.body)
            out += page.files ?? []
            token = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
            pages += 1
        } while token != nil && pages < 1000
        return out
    }

    /// name → id for the names that appear exactly once (two files with one name are left to the one-by-one lookup).
    static func unique(_ items: [Listed]) -> [String: String] {
        var seen: [String: String] = [:]
        var twice: Set<String> = []
        for item in items {
            guard let name = item.name, !name.isEmpty else { continue }
            if seen[name] != nil { twice.insert(name) } else { seen[name] = item.id }
        }
        for name in twice { seen[name] = nil }
        return seen
    }

    /// When each folder (by name) was last listed whole.
    private var listedAt: [String: Date] = [:]
    private var indexing: Task<Int, Error>?
    private var refreshing: [String: Task<Void, Error>] = [:]

    /// Lists the library folder's folders and their files (a few paginated calls) and replaces the id map with what
    /// Drive has now, so opening a photo needs no lookup. Returns how many files were indexed. Concurrent calls share one run.
    @discardableResult
    public func indexLibrary() async throws -> Int {
        if let indexing { return try await indexing.value }
        let task = Task { try await self.indexNow() }
        indexing = task
        defer { indexing = nil }
        return try await task.value
    }

    private func indexNow() async throws -> Int {
        var root = try await libraryRoot()
        var top: [Listed]
        do {
            top = try await listAll(in: root)
        } catch GoogleDriveError.http(404) {
            // The remembered library folder is gone: find it again by its marker.
            ids[""] = nil
            root = try await libraryRoot()
            top = try await listAll(in: root)
        }
        var map: [String: String] = ["": root]
        let folders = Self.unique(top.filter(\.isFolder))
        var files = 0
        var listed: [String: Date] = [:]
        for (name, id) in folders.sorted(by: { $0.key > $1.key }) {
            map[name] = id
            for (file, fid) in Self.unique(try await listAll(in: id).filter { !$0.isFolder }) {
                map[name + "/" + file] = fid
                files += 1
            }
            listed[name] = now()
        }
        ids = map
        listedAt = listed
        persist?(ids)
        return files
    }

    /// Lists one folder again (a lookup missed: new photos) and merges what it holds. Concurrent misses share one listing.
    private func refreshFolder(_ name: String, id: String) async throws {
        if let running = refreshing[name] { return try await running.value }
        let task = Task { () throws -> Void in
            let found = Self.unique(try await self.listAll(in: id).filter { !$0.isFolder })
            self.merge(folder: name, found)
        }
        refreshing[name] = task
        listedAt[name] = now()
        defer { refreshing[name] = nil }
        try await task.value
    }

    private func merge(folder: String, _ found: [String: String]) {
        let prefix = folder + "/"
        ids = ids.filter { !$0.key.hasPrefix(prefix) }
        for (file, id) in found { ids[prefix + file] = id }
        persist?(ids)
    }

    /// The file id of a manifest path: from the map (filled by `indexLibrary`); on a miss the photo's folder is listed
    /// again (at most once a minute per folder), else the path is resolved folder by folder.
    public func fileID(path: String) async throws -> String {
        if let id = ids[path] { return id }
        let parts = path.split(separator: "/").map(String.init)
        if parts.count == 2, let folder = ids[parts[0]],
           listedAt[parts[0]].map({ now().timeIntervalSince($0) > 60 }) ?? true {
            do {
                try await refreshFolder(parts[0], id: folder)
                if let id = ids[path] { return id }
            } catch GoogleDriveError.http(404) {
                // The folder is gone (renamed, moved): the lookup below finds it again.
                ids[parts[0]] = nil
            } catch GoogleDriveError.http {
                // Drive refused the listing: the lookup below asks for this one file.
            }
        }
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

    func requireTrashScope() async throws {
        guard let t = await tokens.load() else { throw GoogleDriveError.notConnected }
        guard t.canTrash else { throw GoogleDriveError.needsReconnect }
    }

    static let folderType = "application/vnd.google-apps.folder"

    /// Is this a file path of the archive: exactly `YYYY/<name>` or `Senza data/<name>`, no empty, `.` or `..` part?
    public static func isArchiveFilePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty, parts[1] != ".", parts[1] != "..", !parts[1].contains("\\") else { return false }
        let folder = parts[0]
        return folder == "Senza data" || (folder.count == 4 && folder.allSatisfy { $0.isASCII && $0.isNumber })
    }

    struct Item: Decodable {
        let id: String
        let mimeType: String?
        let parents: [String]?
    }

    /// The items named `name` directly in `parent` (not trashed), with their type and parents.
    func children(_ parent: String, named name: String, foldersOnly: Bool) async throws -> [Item] {
        var q = "\(Self.quoted(parent)) in parents and name = \(Self.quoted(name)) and trashed = false"
        if foldersOnly { q += " and mimeType = \(Self.quoted(Self.folderType))" }
        var c = URLComponents(string: Self.api)!
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "fields", value: "files(id,mimeType,parents)"),
                        URLQueryItem(name: "spaces", value: "drive"), URLQueryItem(name: "pageSize", value: "10")]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let url = c.url!
        let r = try await authorized { HTTPRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \($0)", "Accept": "application/json"]) }
        guard r.status == 200 else { throw GoogleDriveError.http(r.status) }
        struct List: Decodable { let files: [Item] }
        return (try? JSONDecoder().decode(List.self, from: r.body).files) ?? []
    }

    /// The Drive file id of an archive photo, resolved now (no cached ids below the library folder) and checked: the path
    /// is `YYYY/<name>` or `Senza data/<name>`, the folder is a folder directly in the library folder, the file is not a
    /// folder and sits in it, and each name matches exactly one item. Throws `notInArchive`, `ambiguous`, `notFound`
    /// (already gone), or `needsReconnect` / `notConnected` before asking Drive anything.
    public func resolveForTrash(path: String) async throws -> String {
        guard Self.isArchiveFilePath(path) else { throw GoogleDriveError.notInArchive(path) }
        try await requireTrashScope()
        let parts = path.split(separator: "/").map(String.init)
        let root = try await libraryRoot()
        let folders = try await children(root, named: parts[0], foldersOnly: true)
        guard folders.count <= 1 else { throw GoogleDriveError.ambiguous(path) }
        guard let folder = folders.first else { throw GoogleDriveError.notFound(path) }
        guard folder.mimeType == Self.folderType, folder.parents?.contains(root) == true, folder.id != root else {
            throw GoogleDriveError.notInArchive(path)
        }
        let files = try await children(folder.id, named: parts[1], foldersOnly: false)
        guard files.count <= 1 else { throw GoogleDriveError.ambiguous(path) }
        guard let file = files.first else { throw GoogleDriveError.notFound(path) }
        guard file.mimeType != nil, file.mimeType != Self.folderType, file.parents?.contains(folder.id) == true,
              file.id != root, file.id != folder.id else {
            throw GoogleDriveError.notInArchive(path)
        }
        return file.id
    }

    /// Moves exactly this file (an id from `resolveForTrash`) to the Google Drive trash: `PATCH files/{id}`
    /// `{"trashed": true}`; Andrea can restore it from Drive for 30 days. Never re-resolves by name: a 404 means the file
    /// is already gone (returns normally). A scope 403 throws `needsReconnect`.
    public func trash(fileID: String) async throws {
        try await requireTrashScope()
        guard !fileID.isEmpty, fileID != ids[""] else { throw GoogleDriveError.notInArchive(fileID) }
        let url = URL(string: "\(Self.api)/\(PathEncoding.encodeSegments(fileID))?fields=id,trashed")!
        let body = Data(#"{"trashed":true}"#.utf8)
        let r = try await authorized {
            HTTPRequest(method: "PATCH", url: url, headers: ["Authorization": "Bearer \($0)", "Content-Type": "application/json",
                                                             "Accept": "application/json"], body: body)
        }
        switch r.status {
        case 200:
            ids = ids.filter { $0.value != fileID }
            persist?(ids)
        case 404:
            return
        case 403 where Self.isScopeError(r.body):
            throw GoogleDriveError.needsReconnect
        default:
            throw GoogleDriveError.http(r.status)
        }
    }

    /// Takes a file out of the Drive trash, back where it was. A 404 = deleted for good meanwhile.
    public func untrash(fileID: String) async throws {
        try await requireTrashScope()
        let r = try await authorized {
            HTTPRequest(method: "PATCH", url: Self.fileURL(fileID), headers: ["Authorization": "Bearer \($0)", "Content-Type": "application/json",
                                                                             "Accept": "application/json"], body: Data(#"{"trashed":false}"#.utf8))
        }
        if r.status == 404 { throw GoogleDriveError.notFound(fileID) }
        try Self.checkAnswer(r)
    }

    /// Deletes a file for good, only if it is in the Drive trash. Already gone is fine.
    public func deleteForever(fileID: String) async throws {
        try await requireTrashScope()
        guard !fileID.isEmpty, fileID != ids[""] else { throw GoogleDriveError.notInArchive(fileID) }
        let look = try await authorized {
            HTTPRequest(method: "GET", url: Self.fileURL(fileID), headers: ["Authorization": "Bearer \($0)", "Accept": "application/json"])
        }
        if look.status == 404 { return }
        try Self.checkAnswer(look)
        guard (try? JSONDecoder().decode(TrashedFlag.self, from: look.body))?.trashed == true else { throw GoogleDriveError.notInArchive(fileID) }
        let r = try await authorized {
            HTTPRequest(method: "DELETE", url: Self.fileURL(fileID), headers: ["Authorization": "Bearer \($0)"])
        }
        if r.status == 404 { return }
        try Self.checkAnswer(r)
    }

    private struct TrashedFlag: Decodable { var trashed: Bool }

    private static func fileURL(_ id: String) -> URL {
        URL(string: "\(api)/\(PathEncoding.encodeSegments(id))?fields=id,trashed")!
    }

    private static func checkAnswer(_ r: HTTPResponse) throws {
        if (200..<300).contains(r.status) { return }
        if r.status == 403, isScopeError(r.body) { throw GoogleDriveError.needsReconnect }
        throw GoogleDriveError.http(r.status)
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
}
