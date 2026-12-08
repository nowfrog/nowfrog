import Foundation

/// The FrogShop cloud Worker's phone API (session cookie `sessione`). Never touches `/sync*` (the Surface's key).
public struct FrogShopAPI: Sendable {
    public static let cookieName = "sessione"
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public init(baseURL: URL, session: String?, transport: HTTPTransport) {
        api = APIClient(baseURL: baseURL, auth: session.map { .cookie(name: Self.cookieName, value: $0) } ?? .none,
                        transport: transport)
    }

    // MARK: Session

    private struct Password: Encodable { let password: String }

    /// Logs in and returns the session cookie's value (kept in the Keychain). 401 = wrong password or locked out
    /// (5 failures in 15 minutes); the answer can take up to 4 s on purpose.
    public static func login(baseURL: URL, password: String, transport: HTTPTransport) async throws -> String {
        let api = APIClient(baseURL: baseURL, auth: .none, transport: transport)
        let body = try JSONEncoder().encode(Password(password: password))
        let response = try await api.raw("POST", "api/accesso", body: body, headers: ["Content-Type": "application/json"])
        guard let value = sessionCookie(in: response.headers) else {
            throw APIError.decoding("no session cookie in the answer")
        }
        return value
    }

    /// The `sessione=<value>` from a `Set-Cookie` header (any case), or nil.
    public static func sessionCookie(in headers: [String: String]) -> String? {
        for (name, value) in headers where name.lowercased() == "set-cookie" {
            // Several cookies may be folded into one header separated by ", "; the token itself has no commas.
            for cookie in value.components(separatedBy: ", ") {
                let first = cookie.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                let parts = first.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == cookieName, !parts[1].isEmpty { return parts[1] }
            }
        }
        return nil
    }

    /// Checks the session; a renewed cookie (server update: sliding 30 days) is returned when the server sends one.
    public func checkSession() async throws -> String? {
        let response = try await api.raw("GET", "api/sessione", body: nil, headers: [:])
        return Self.sessionCookie(in: response.headers)
    }

    public func logout() async throws {
        _ = try await api.raw("POST", "api/esci", body: Data("{}".utf8), headers: ["Content-Type": "application/json"])
    }

    // MARK: Reading

    public struct Summary: Codable, Equatable, Sendable {
        public var oggetti: Int
        public var recipienti: Int
        public var cestino: Int
    }

    public struct StatusResponse: Decodable, Sendable {
        public var riepilogo: Summary
        public var recipienti: [ShopContainer]
    }

    public struct RoomResponse: Decodable, Sendable {
        public var misure: ShopRoomSize
        public var recipienti: [ShopContainer]
    }

    /// A list row (search, container, trash).
    public struct ListRow: Decodable, Equatable, Sendable {
        public var id: Int
        public var titolo: String
        public var stato: String
        public var cestinato_il: String?
        public var recipiente_numero: String?
        public var recipiente_nome: String?
        public var foto_id: Int?
    }

    struct Rows: Decodable { var risultati: [ListRow] }

    public struct ItemDetail: Decodable, Sendable {
        public struct PhotoId: Decodable, Sendable { public var id: Int }
        public var oggetto: ShopItem
        public var foto: [PhotoId]
        public var annunci: [ShopListing]
    }

    public struct Tombstone: Codable, Equatable, Sendable {
        public var tabella: String
        public var riga_id: String
        public var cancellato_il: String

        public init(tabella: String, riga_id: String, cancellato_il: String) {
            self.tabella = tabella
            self.riga_id = riga_id
            self.cancellato_il = cancellato_il
        }

        enum CodingKeys: String, CodingKey { case tabella, riga_id, cancellato_il }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tabella = try c.decode(String.self, forKey: .tabella)
            riga_id = try c.flexibleString(.riga_id) ?? ""
            cancellato_il = try c.decode(String.self, forKey: .cancellato_il)
        }
    }

    public struct MirrorRows: Decodable, Sendable {
        public var recipiente: [ShopContainer] = []
        public var oggetto: [ShopItem] = []
        public var annuncio: [ShopListing] = []
        public var oggetto_annuncio: [ShopLink] = []
        public var foto: [ShopPhoto] = []

        enum CodingKeys: String, CodingKey { case recipiente, oggetto, annuncio, oggetto_annuncio, foto }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            recipiente = try c.decodeIfPresent([ShopContainer].self, forKey: .recipiente) ?? []
            oggetto = try c.decodeIfPresent([ShopItem].self, forKey: .oggetto) ?? []
            annuncio = try c.decodeIfPresent([ShopListing].self, forKey: .annuncio) ?? []
            oggetto_annuncio = try c.decodeIfPresent([ShopLink].self, forKey: .oggetto_annuncio) ?? []
            foto = try c.decodeIfPresent([ShopPhoto].self, forKey: .foto) ?? []
        }
    }

    public struct MirrorResponse: Decodable, Sendable {
        public var adesso: String
        public var completo: Bool
        public var righe: MirrorRows
        public var cancellazioni: [Tombstone]

        enum CodingKeys: String, CodingKey { case adesso, completo, righe, cancellazioni }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            adesso = try c.decode(String.self, forKey: .adesso)
            completo = try c.flexibleBool(.completo)
            righe = try c.decode(MirrorRows.self, forKey: .righe)
            cancellazioni = try c.decodeIfPresent([Tombstone].self, forKey: .cancellazioni) ?? []
        }
    }

    public func status() async throws -> StatusResponse { try await api.get("api/stato") }
    public func room() async throws -> RoomResponse { try await api.get("api/stanza") }
    public func search(_ text: String) async throws -> [ListRow] {
        let rows: Rows = try await api.get("api/cerca", query: ["q": text])
        return rows.risultati
    }
    public func container(_ id: Int) async throws -> [ListRow] {
        let rows: Rows = try await api.get("api/recipiente/\(id)")
        return rows.risultati
    }
    public func trash() async throws -> [ListRow] {
        let rows: Rows = try await api.get("api/cestino")
        return rows.risultati
    }
    public func item(_ id: Int) async throws -> ItemDetail { try await api.get("api/oggetto/\(id)") }

    /// The whole inventory (or what changed since `since`). Throws `FrogShopError.needsServerUpdate` on a server
    /// without the route (it answers an empty 404).
    public func mirror(since: String?) async throws -> MirrorResponse {
        do {
            return try await api.get("api/specchio", query: since.map { ["da": $0] } ?? [:])
        } catch let APIError.rejected(status, message) where status == 404 && message.isEmpty {
            throw FrogShopError.needsServerUpdate
        }
    }

    public func photo(_ id: Int) async throws -> Data {
        try await api.raw("GET", "m/\(id).jpg", body: nil, headers: ["Accept": "image/jpeg"]).body
    }

    // MARK: Writing

    struct Done: Decodable { var fatto: Bool? }
    struct MoveBody: Encodable {
        let recipiente_id: Int?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(recipiente_id, forKey: .recipiente_id)   // explicit null = no container
        }
        enum CodingKeys: String, CodingKey { case recipiente_id }
    }
    struct TitleBody: Encodable { let titolo: String }
    struct NoteBody: Encodable {
        let note: String?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(note, forKey: .note)
        }
        enum CodingKeys: String, CodingKey { case note }
    }
    struct SoldBody: Encodable { let importo: Decimal?; let annuncio_id: Int? }
    struct Confirm: Encodable { let conferma: String }
    struct Empty: Encodable {}
    struct CreateBody: Encodable { let titolo: String; let recipiente_id: Int?; let link: String?; let rif: String? }
    public struct Created: Decodable, Equatable, Sendable { public var oggetto_id: Int; public var annuncio_id: Int? }
    struct PhotoAnswer: Decodable { var foto_id: Int }
    struct PriceBody: Encodable {
        let prezzo: Decimal?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(prezzo, forKey: .prezzo)
        }
        enum CodingKeys: String, CodingKey { case prezzo }
    }
    struct LinkBody: Encodable { let link: String; let rif: String? }
    struct LinkAnswer: Decodable { var annuncio_id: Int }

    public func move(_ id: Int, to container: Int?) async throws {
        let _: Done = try await api.send("POST", "api/oggetto/\(id)/sposta", body: MoveBody(recipiente_id: container))
    }

    public func rename(_ id: Int, title: String) async throws {
        let _: Done = try await api.send("POST", "api/oggetto/\(id)/correggi", body: TitleBody(titolo: title))
    }

    /// Server update: `correggi` with `note` only.
    public func setNote(_ id: Int, note: String?) async throws {
        do {
            let _: Done = try await api.send("POST", "api/oggetto/\(id)/correggi", body: NoteBody(note: note))
        } catch let APIError.rejected(400, message) where message == "serve un titolo" {
            throw FrogShopError.needsServerUpdate
        }
    }

    public func markSold(_ id: Int, amount: Decimal?, listing: Int?) async throws {
        let _: Done = try await api.send("POST", "api/oggetto/\(id)/venduto", body: SoldBody(importo: amount, annuncio_id: listing))
    }

    public func discard(_ id: Int) async throws {
        let _: Done = try await api.send("POST", "api/oggetto/\(id)/butta", body: Empty())
    }

    public func restore(_ id: Int) async throws {
        let _: Done = try await api.send("POST", "api/oggetto/\(id)/ripristina", body: Empty())
    }

    /// Hard delete; the server also requires the confirmation word.
    public func delete(_ id: Int) async throws {
        let _: Done = try await api.send("POST", "api/oggetto/\(id)/elimina", body: Confirm(conferma: "ELIMINA"))
    }

    public func create(title: String, container: Int?, link: String?, ref: String?) async throws -> Created {
        try await api.send("POST", "api/articolo", body: CreateBody(titolo: title, recipiente_id: container, link: link, rif: ref))
    }

    /// Raw JPEG body (≤ 2,000,000 bytes); returns the new photo id.
    public func uploadPhoto(_ itemId: Int, jpeg: Data) async throws -> Int {
        let response = try await api.raw("POST", "api/oggetto/\(itemId)/foto", body: jpeg, headers: ["Content-Type": "image/jpeg"])
        do {
            return try JSONFileStore.makeDecoder().decode(PhotoAnswer.self, from: response.body).foto_id
        } catch {
            throw APIError.decoding("photo answer: \(error)")
        }
    }

    /// Server update: change a listing's asking price.
    public func setPrice(_ listingId: Int, price: Decimal?) async throws {
        do {
            let _: Done = try await api.send("POST", "api/annuncio/\(listingId)/prezzo", body: PriceBody(prezzo: price))
        } catch let APIError.rejected(404, message) where message.isEmpty {
            throw FrogShopError.needsServerUpdate
        }
    }

    /// Server update: attach a listing link to an existing item; returns the listing id.
    public func attachLink(_ itemId: Int, url: String, ref: String?) async throws -> Int {
        do {
            let answer: LinkAnswer = try await api.send("POST", "api/oggetto/\(itemId)/collega", body: LinkBody(link: url, rif: ref))
            return answer.annuncio_id
        } catch let APIError.rejected(404, message) where message.isEmpty {
            throw FrogShopError.needsServerUpdate
        }
    }
}

public enum FrogShopError: Error, Equatable, LocalizedError {
    /// The deployed Worker doesn't have this route yet (backend/frogshop/DEPLOY.md).
    case needsServerUpdate
    case notLoggedIn
    case notSynced
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .needsServerUpdate: return "This needs the FrogShop server update (backend/frogshop/DEPLOY.md)."
        case .notLoggedIn: return "Log in to FrogShop first."
        case .notSynced: return "The inventory hasn't been downloaded yet."
        case .invalid(let why): return why
        }
    }
}
