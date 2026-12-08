import Foundation

/// The BookFrog server: reads from `bridge.php` (or the old `api.php` while the bridge is not deployed),
/// writes only through `bridge.php` with a long-lived token (see `backend/bookfrog/`).
public struct BookFrogAPI: Sendable {
    public struct Session: Codable, Equatable, Sendable {
        public let token: String
        public let expiresAt: String
    }

    public struct LibraryAnswer: Equatable, Sendable {
        /// nil when the old API answered (no revision there).
        public var rev: String?
        /// nil when the server said the revision is unchanged.
        public var books: [Book]?
        public var lists: [BookList]?
    }

    public let baseURL: URL
    public let token: String?
    let client: APIClient

    public init(baseURL: URL, token: String?, transport: HTTPTransport) {
        self.baseURL = baseURL
        self.token = token
        // The token goes in two headers: some PHP setups (CGI on shared hosting) drop `Authorization`.
        self.client = APIClient(baseURL: baseURL, auth: token.map { .bearer($0) } ?? .none, transport: transport)
    }

    static let bridge = "bridge.php"

    private var tokenHeaders: [String: String] {
        guard let token else { return [:] }
        return ["X-Auth-Token": token]
    }

    private func call<B: Encodable>(_ action: String, _ body: B, needsToken: Bool = true) async throws -> HTTPResponse {
        if needsToken, token == nil { throw APIError.unauthorized }
        let data = try JSONEncoder().encodeCompact(body)
        var headers = tokenHeaders
        headers["Content-Type"] = "application/json"
        return try await client.raw("POST", Self.bridge, query: ["action": action], body: data, headers: headers)
    }

    private func get(_ path: String, _ query: [String: String]) async throws -> HTTPResponse {
        try await client.raw("GET", path, query: query, body: nil, headers: tokenHeaders)
    }

    // MARK: Login

    private struct LoginBody: Encodable {
        let password: String
        let deviceName: String
    }

    public static func login(baseURL: URL, password: String, deviceName: String, transport: HTTPTransport) async throws -> Session {
        let api = BookFrogAPI(baseURL: baseURL, token: nil, transport: transport)
        let r = try await api.call("login", LoginBody(password: password, deviceName: deviceName), needsToken: false)
        return try api.client.decode(r)
    }

    private struct Empty: Codable {}

    public func logout() async throws {
        _ = try await call("logout", Empty())
    }

    // MARK: Reading

    private struct LibraryBody: Decodable {
        let rev: String?
        let unchanged: Bool?
        let books: [Book]?
        let lists: [BookList]?
    }

    private struct BooksBody: Decodable { let books: [Book] }
    private struct ListsBody: Decodable { let lists: [BookList] }

    /// The whole library, or `books == nil` when `rev` is still current.
    public func library(rev: String?) async throws -> LibraryAnswer {
        var query = ["action": "library"]
        if let rev { query["rev"] = rev }
        do {
            let body: LibraryBody = try client.decode(try await get(Self.bridge, query))
            if body.unchanged == true { return LibraryAnswer(rev: body.rev, books: nil, lists: nil) }
            return LibraryAnswer(rev: body.rev, books: body.books ?? [], lists: body.lists ?? [])
        } catch APIError.rejected(let status, _) where status == 404 {
            // The bridge is not on the server yet: read through the web app's public API.
            let books: BooksBody = try client.decode(try await get("api.php", ["action": "getBooks"]))
            let lists: ListsBody = try client.decode(try await get("api.php", ["action": "getLists"]))
            return LibraryAnswer(rev: nil, books: books.books, lists: lists.lists)
        }
    }

    /// Activity events stored on the server after position `after`; unreadable events are skipped.
    public func events(after: Int) async throws -> (events: [ActivityEvent], next: Int) {
        let r = try await get(Self.bridge, ["action": "events", "after": String(after)])
        guard case .object(let root) = try JSONDecoder().decode(JSONValue.self, from: r.body) else {
            throw APIError.decoding("events")
        }
        var events: [ActivityEvent] = []
        if case .array(let items) = root["events"] {
            let decoder = JSONFileStore.makeDecoder()
            for item in items {
                if let data = try? JSONEncoder().encode(item), let e = try? decoder.decode(ActivityEvent.self, from: data) {
                    events.append(e)
                }
            }
        }
        let next = bookInt(root["next"])
        return (events, next > 0 ? next : after + events.count)
    }

    public func coverURL(_ name: String) -> URL? {
        guard !name.isEmpty else { return nil }
        var base = baseURL.absoluteString
        if !base.hasSuffix("/") { base += "/" }
        return URL(string: base + "covers/" + PathEncoding.encodeSegments(name))
    }

    // MARK: Writing

    private struct IdBody: Encodable { let id: String }
    private struct PatchBody: Encodable {
        let id: String
        let fields: [String: JSONValue]
    }
    private struct BookBody: Encodable { let book: Book }
    private struct CoverBody: Encodable {
        let bookId: String
        let dataUrl: String
    }
    private struct BookIdBody: Encodable { let bookId: String }
    private struct NameBody: Encodable {
        let id: String
        let name: String
    }
    private struct IdsBody: Encodable { let ids: [String] }
    private struct ListBooksBody: Encodable {
        let listId: String
        let bookIds: [String]
    }
    private struct EventsBody: Encodable { let events: [ActivityEvent] }
    private struct CoverAnswer: Decodable { let cover: String? }

    /// Sends one change. For `uploadCover` pass the image and get back the cover's file name on the server.
    @discardableResult
    public func push(_ change: BookChange, coverData: Data?) async throws -> String? {
        switch change {
        case .createBook(let book): _ = try await call("createBook", BookBody(book: book))
        case .patchBook(let id, let fields): _ = try await call("patchBook", PatchBody(id: id, fields: fields))
        case .deleteBook(let id): _ = try await call("deleteBook", IdBody(id: id))
        case .uploadCover(let bookId, _):
            guard let coverData else { return nil }
            let r = try await call("uploadCover", CoverBody(bookId: bookId, dataUrl: "data:\(Self.mime(coverData));base64,"
                                                           + coverData.base64EncodedString()))
            let answer: CoverAnswer = try client.decode(r)
            return answer.cover
        case .deleteCover(let bookId): _ = try await call("deleteCover", BookIdBody(bookId: bookId))
        case .createList(let id, let name): _ = try await call("createList", NameBody(id: id, name: name))
        case .renameList(let id, let name): _ = try await call("renameList", NameBody(id: id, name: name))
        case .deleteList(let id): _ = try await call("deleteList", IdBody(id: id))
        case .reorderLists(let ids): _ = try await call("reorderLists", IdsBody(ids: ids))
        case .addToList(let listId, let bookIds): _ = try await call("addToList", ListBooksBody(listId: listId, bookIds: bookIds))
        case .removeFromList(let listId, let bookIds):
            _ = try await call("removeFromList", ListBooksBody(listId: listId, bookIds: bookIds))
        case .reorderList(let listId, let bookIds):
            _ = try await call("reorderList", ListBooksBody(listId: listId, bookIds: bookIds))
        case .clearLibrary: _ = try await call("clearBooks", Empty())
        case .addEvents(let events): _ = try await call("addEvents", EventsBody(events: events))
        }
        return nil
    }

    static func mime(_ data: Data) -> String {
        let b = Array(data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return "image/jpeg"
    }

    // MARK: Lookup (online only; the Google key stays on the server)

    private struct ISBNBody: Encodable { let isbn: String }
    private struct TitleBody: Encodable { let title: String }

    public func lookup(isbn: String) async throws -> [BookDraft] {
        try BookLookup.parse(try await call("lookupISBN", ISBNBody(isbn: ISBN.normalize(isbn))).body)
    }

    public func lookup(title: String) async throws -> [BookDraft] {
        try BookLookup.parse(try await call("lookupTitle", TitleBody(title: title)).body)
    }

    // MARK: Import (online only)

    private struct ImportBooksBody: Encodable { let books: [Book] }
    private struct ImportListsBody: Encodable { let lists: [BookList] }
    private struct CountAnswer: Decodable { let count: Int? }

    /// Upserts whole books (a restore); base64 `coverData` is turned into cover files by the server.
    public func importBooks(_ books: [Book]) async throws -> Int {
        let answer: CountAnswer = try client.decode(try await call("importBooks", ImportBooksBody(books: books)))
        return answer.count ?? books.count
    }

    /// Merges lists by id (a restore never deletes lists that are not in the backup).
    public func importLists(_ lists: [BookList]) async throws {
        _ = try await call("importLists", ImportListsBody(lists: lists))
    }
}
