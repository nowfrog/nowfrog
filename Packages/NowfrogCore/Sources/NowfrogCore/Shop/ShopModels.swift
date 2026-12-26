import Foundation

// FrogShop ("Inventario") data as the cloud Worker sends it. JSON keys stay Italian (the server's), Swift names are English.
// Money is always Decimal (rounded to cents when read); positions in the room are metres (Double).

/// What an item is doing (`oggetto.stato`). Unknown values read back as `.other`.
public enum ShopItemStatus: String, Sendable, CaseIterable {
    case forSale = "in_vendita"
    case sold = "venduto"
    case notListed = "non_listato"
    case missing = "introvabile"
    case other = "?"

    public init(raw: String) { self = ShopItemStatus(rawValue: raw) ?? .other }

    public var label: String {
        switch self {
        case .forSale: return "For sale"
        case .sold: return "Sold"
        case .notListed: return "Not listed"
        case .missing: return "Missing"
        case .other: return "Unknown"
        }
    }
}

/// A numbered box, bag or shelf in the storage room (`recipiente`).
public struct ShopContainer: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    /// The label painted on the box: "1"…"30", "Q", "OD"…
    public var number: String
    public var name: String?
    public var details: String?
    public var type: String?
    /// Non-nil means "outside the storage room" (attic, made to order…).
    public var group: String?
    public var posX: Double?
    public var posY: Double?
    public var posZ: Double?
    public var dimX: Double?
    public var dimY: Double?
    public var dimZ: Double?
    public var shape: String?
    public var updatedAt: String?

    public init(id: Int, number: String, name: String? = nil, details: String? = nil, type: String? = nil,
                group: String? = nil, posX: Double? = nil, posY: Double? = nil, posZ: Double? = nil,
                dimX: Double? = nil, dimY: Double? = nil, dimZ: Double? = nil, shape: String? = nil,
                updatedAt: String? = nil) {
        self.id = id
        self.number = number
        self.name = name
        self.details = details
        self.type = type
        self.group = group
        self.posX = posX
        self.posY = posY
        self.posZ = posZ
        self.dimX = dimX
        self.dimY = dimY
        self.dimZ = dimZ
        self.shape = shape
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, numero, nome, descrizione, tipo, gruppo, forma
        case posX = "pos_x", posY = "pos_y", posZ = "pos_z", dimX = "dim_x", dimY = "dim_y", dimZ = "dim_z"
        case updatedAt = "aggiornato_il"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.flexibleInt(.id)
        number = try c.flexibleString(.numero) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .nome)
        details = try c.decodeIfPresent(String.self, forKey: .descrizione)
        type = try c.decodeIfPresent(String.self, forKey: .tipo)
        group = try c.decodeIfPresent(String.self, forKey: .gruppo)
        posX = try c.decodeIfPresent(Double.self, forKey: .posX)
        posY = try c.decodeIfPresent(Double.self, forKey: .posY)
        posZ = try c.decodeIfPresent(Double.self, forKey: .posZ)
        dimX = try c.decodeIfPresent(Double.self, forKey: .dimX)
        dimY = try c.decodeIfPresent(Double.self, forKey: .dimY)
        dimZ = try c.decodeIfPresent(Double.self, forKey: .dimZ)
        shape = try c.decodeIfPresent(String.self, forKey: .forma)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(number, forKey: .numero)
        try c.encodeIfPresent(name, forKey: .nome)
        try c.encodeIfPresent(details, forKey: .descrizione)
        try c.encodeIfPresent(type, forKey: .tipo)
        try c.encodeIfPresent(group, forKey: .gruppo)
        try c.encodeIfPresent(posX, forKey: .posX)
        try c.encodeIfPresent(posY, forKey: .posY)
        try c.encodeIfPresent(posZ, forKey: .posZ)
        try c.encodeIfPresent(dimX, forKey: .dimX)
        try c.encodeIfPresent(dimY, forKey: .dimY)
        try c.encodeIfPresent(dimZ, forKey: .dimZ)
        try c.encodeIfPresent(shape, forKey: .forma)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }

    /// "23 · Lego bags", or just "23".
    public var label: String {
        if let name, !name.isEmpty { return "\(number) · \(name)" }
        return number
    }

    public var isPlaced: Bool { posX != nil && posZ != nil }
}

/// One physical thing (`oggetto`).
public struct ShopItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var title: String
    public var containerId: Int?
    /// Raw server value; see `status`.
    public var state: String
    /// Lots still listed (multiplies the value of LEGO bags).
    public var lots: Int
    public var isLego: Bool
    public var note: String?
    public var createdAt: String?
    /// Merged into another item: hidden everywhere.
    public var mergedAt: String?
    /// In the trash since then. With `.sold` it means sold, with `.notListed` thrown away.
    public var trashedAt: String?
    /// A person set the state, imports must not change it.
    public var manualState: Bool
    /// Amount received when the item has no listing (server update, cloud-only column).
    public var finalPrice: Decimal?
    /// The state before the item entered the trash (server update), used by Restore.
    public var previousState: String?
    public var updatedAt: String?

    public init(id: Int, title: String, containerId: Int? = nil, state: String = ShopItemStatus.forSale.rawValue,
                lots: Int = 1, isLego: Bool = false, note: String? = nil, createdAt: String? = nil,
                mergedAt: String? = nil, trashedAt: String? = nil, manualState: Bool = false,
                finalPrice: Decimal? = nil, previousState: String? = nil, updatedAt: String? = nil) {
        self.id = id
        self.title = title
        self.containerId = containerId
        self.state = state
        self.lots = lots
        self.isLego = isLego
        self.note = note
        self.createdAt = createdAt
        self.mergedAt = mergedAt
        self.trashedAt = trashedAt
        self.manualState = manualState
        self.finalPrice = finalPrice
        self.previousState = previousState
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, titolo, stato, lotti, note
        case containerId = "recipiente_id", isLego = "e_lego", createdAt = "creato_il", mergedAt = "assorbito_il"
        case trashedAt = "cestinato_il", manualState = "stato_manuale", finalPrice = "prezzo_finale"
        case previousState = "stato_prima", updatedAt = "aggiornato_il"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.flexibleInt(.id)
        title = try c.decodeIfPresent(String.self, forKey: .titolo) ?? ""
        containerId = try c.flexibleIntIfPresent(.containerId)
        state = try c.decodeIfPresent(String.self, forKey: .stato) ?? ShopItemStatus.forSale.rawValue
        lots = try c.flexibleIntIfPresent(.lotti) ?? 1
        isLego = try c.flexibleBool(.isLego)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        mergedAt = try c.decodeIfPresent(String.self, forKey: .mergedAt)
        trashedAt = try c.decodeIfPresent(String.self, forKey: .trashedAt)
        manualState = try c.flexibleBool(.manualState)
        finalPrice = try c.money(.finalPrice)
        previousState = try c.decodeIfPresent(String.self, forKey: .previousState)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .titolo)
        try c.encodeIfPresent(containerId, forKey: .containerId)
        try c.encode(state, forKey: .stato)
        try c.encode(lots, forKey: .lotti)
        try c.encode(isLego ? 1 : 0, forKey: .isLego)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(mergedAt, forKey: .mergedAt)
        try c.encodeIfPresent(trashedAt, forKey: .trashedAt)
        try c.encode(manualState ? 1 : 0, forKey: .manualState)
        try c.encodeIfPresent(finalPrice, forKey: .finalPrice)
        try c.encodeIfPresent(previousState, forKey: .previousState)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }

    public var status: ShopItemStatus { ShopItemStatus(raw: state) }
    public var isTrashed: Bool { trashedAt != nil }
    public var isMerged: Bool { mergedAt != nil }
    /// Sold and waiting in the trash (the phone always trashes on sale).
    public var isSold: Bool { isTrashed && status == .sold }
    /// In the trash without a sale.
    public var isDiscarded: Bool { isTrashed && status != .sold }
}

/// Where a listing lives (`annuncio.piattaforma`).
public enum ShopPlatform: String, Sendable, CaseIterable {
    case ebay, vinted, wallapop, brickowl, other

    public init(raw: String) { self = ShopPlatform(rawValue: raw.lowercased()) ?? .other }

    public var label: String {
        switch self {
        case .ebay: return "eBay"
        case .vinted: return "Vinted"
        case .wallapop: return "Wallapop"
        case .brickowl: return "BrickOwl"
        case .other: return "Other"
        }
    }
}

/// A listing on a marketplace (`annuncio`).
public struct ShopListing: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var platform: String
    public var externalId: String?
    public var url: String?
    public var title: String?
    /// Asking price.
    public var price: Decimal?
    /// Amount actually received, set by "Mark sold".
    public var finalPrice: Decimal?
    public var currency: String?
    /// `attivo`, `venduto`, `concluso`, `bozza`.
    public var state: String
    public var origin: String?
    /// First seen (used as "listed since").
    public var seenAt: String?
    public var soldAt: String?
    public var goneAt: String?
    public var updatedAt: String?

    public init(id: Int, platform: String, externalId: String? = nil, url: String? = nil, title: String? = nil,
                price: Decimal? = nil, finalPrice: Decimal? = nil, currency: String? = "EUR", state: String = "attivo",
                origin: String? = nil, seenAt: String? = nil, soldAt: String? = nil, goneAt: String? = nil,
                updatedAt: String? = nil) {
        self.id = id
        self.platform = platform
        self.externalId = externalId
        self.url = url
        self.title = title
        self.price = price
        self.finalPrice = finalPrice
        self.currency = currency
        self.state = state
        self.origin = origin
        self.seenAt = seenAt
        self.soldAt = soldAt
        self.goneAt = goneAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, piattaforma, url, titolo, prezzo, valuta, stato, origine
        case externalId = "id_esterno", finalPrice = "prezzo_finale", seenAt = "visto_il", soldAt = "venduto_il"
        case goneAt = "sparita_il", updatedAt = "aggiornato_il"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.flexibleInt(.id)
        platform = try c.decodeIfPresent(String.self, forKey: .piattaforma) ?? ""
        externalId = try c.flexibleString(.externalId)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        title = try c.decodeIfPresent(String.self, forKey: .titolo)
        price = try c.money(.prezzo)
        finalPrice = try c.money(.finalPrice)
        currency = try c.decodeIfPresent(String.self, forKey: .valuta)
        state = try c.decodeIfPresent(String.self, forKey: .stato) ?? "attivo"
        origin = try c.decodeIfPresent(String.self, forKey: .origine)
        seenAt = try c.decodeIfPresent(String.self, forKey: .seenAt)
        soldAt = try c.decodeIfPresent(String.self, forKey: .soldAt)
        goneAt = try c.decodeIfPresent(String.self, forKey: .goneAt)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(platform, forKey: .piattaforma)
        try c.encodeIfPresent(externalId, forKey: .externalId)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(title, forKey: .titolo)
        try c.encodeIfPresent(price, forKey: .prezzo)
        try c.encodeIfPresent(finalPrice, forKey: .finalPrice)
        try c.encodeIfPresent(currency, forKey: .valuta)
        try c.encode(state, forKey: .stato)
        try c.encodeIfPresent(origin, forKey: .origine)
        try c.encodeIfPresent(seenAt, forKey: .seenAt)
        try c.encodeIfPresent(soldAt, forKey: .soldAt)
        try c.encodeIfPresent(goneAt, forKey: .goneAt)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }

    public var platformKind: ShopPlatform { ShopPlatform(raw: platform) }
    /// Active or draft by the server's own column. The server keeps a sold item's listing `attivo` while the item
    /// waits in the trash, so screens ask `ShopCatalog.state(of:)` / `isOpen(_:)`, which know about the items.
    public var isOpen: Bool { Self.isOpen(state) }

    /// The label of the server's own column; screens show `ShopCatalog.stateLabel(of:)`.
    public var stateLabel: String { Self.label(state) }

    static func isOpen(_ state: String) -> Bool { state == "attivo" || state == "bozza" }

    public static func label(_ state: String) -> String {
        switch state {
        case "attivo": return "Active"
        case "venduto": return "Sold"
        case "concluso": return "Ended"
        case "bozza": return "Draft"
        default: return state
        }
    }

    /// The URL to open, only when it is http(s).
    public var openURL: URL? {
        guard let url, let u = URL(string: url), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return u
    }
}

/// Item ↔ listing (`oggetto_annuncio`).
public struct ShopLink: Codable, Equatable, Hashable, Sendable {
    public var itemId: Int
    public var listingId: Int
    public var updatedAt: String?

    public init(itemId: Int, listingId: Int, updatedAt: String? = nil) {
        self.itemId = itemId
        self.listingId = listingId
        self.updatedAt = updatedAt
    }

    /// The server's tombstone key: "<item>-<listing>".
    public var key: String { "\(itemId)-\(listingId)" }

    enum CodingKeys: String, CodingKey {
        case itemId = "oggetto_id", listingId = "annuncio_id", updatedAt = "aggiornato_il"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = try c.flexibleInt(.itemId)
        listingId = try c.flexibleInt(.listingId)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

/// A photo (`foto`); the image is `GET /m/<id>.jpg`. `localFile` marks a photo taken here and not uploaded yet.
public struct ShopPhoto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var listingId: Int?
    public var containerId: Int?
    public var itemId: Int?
    public var order: Int?
    public var updatedAt: String?
    public var localFile: String?

    public init(id: Int, listingId: Int? = nil, containerId: Int? = nil, itemId: Int? = nil, order: Int? = nil,
                updatedAt: String? = nil, localFile: String? = nil) {
        self.id = id
        self.listingId = listingId
        self.containerId = containerId
        self.itemId = itemId
        self.order = order
        self.updatedAt = updatedAt
        self.localFile = localFile
    }

    enum CodingKeys: String, CodingKey {
        case id, ordine
        case listingId = "annuncio_id", containerId = "recipiente_id", itemId = "oggetto_id"
        case updatedAt = "aggiornato_il", localFile = "file_locale"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.flexibleInt(.id)
        listingId = try c.flexibleIntIfPresent(.listingId)
        containerId = try c.flexibleIntIfPresent(.containerId)
        itemId = try c.flexibleIntIfPresent(.itemId)
        order = try c.flexibleIntIfPresent(.ordine)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        localFile = try c.decodeIfPresent(String.self, forKey: .localFile)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(listingId, forKey: .listingId)
        try c.encodeIfPresent(containerId, forKey: .containerId)
        try c.encodeIfPresent(itemId, forKey: .itemId)
        try c.encodeIfPresent(order, forKey: .ordine)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(localFile, forKey: .localFile)
    }

    public var isLocal: Bool { localFile != nil }
}

/// The storage room's size in metres (the server's `misure`).
public struct ShopRoomSize: Codable, Equatable, Hashable, Sendable {
    public var width: Double
    public var height: Double
    public var depth: Double

    public init(width: Double, height: Double, depth: Double) {
        self.width = width
        self.height = height
        self.depth = depth
    }

    /// The same constants as the Worker (`STANZA`) and the Surface.
    public static let standard = ShopRoomSize(width: 5.25, height: 2.28, depth: 7.69)

    enum CodingKeys: String, CodingKey {
        case width = "larghezza", height = "altezza", depth = "profondita"
    }
}

// MARK: Money and dates

public enum ShopMoney {
    /// Rounds to cents (half away from zero).
    public static func cents(_ value: Decimal) -> Decimal {
        var input = value
        var output = Decimal()
        NSDecimalRound(&output, &input, 2, .plain)
        return output
    }

    /// What the user typed: "12,50", "€ 7.9", "1.234,56", "1,234.56". Nil for empty, negative or not a number.
    public static func parse(_ text: String) -> Decimal? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for junk in ["€", "EUR", "eur", " ", "\u{00A0}", "'"] { s = s.replacingOccurrences(of: junk, with: "") }
        guard !s.isEmpty, !s.hasPrefix("-") else { return nil }
        let lastComma = s.lastIndex(of: ",")
        let lastDot = s.lastIndex(of: ".")
        if let comma = lastComma, let dot = lastDot {
            // The later separator is the decimal one; the other groups thousands.
            if comma > dot {
                s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            } else {
                s = s.replacingOccurrences(of: ",", with: "")
            }
        } else if lastComma != nil {
            s = s.replacingOccurrences(of: ",", with: ".")
        }
        guard s.filter({ $0 == "." }).count <= 1,
              s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              s.contains(where: \.isNumber),
              let value = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return cents(value)
    }

    /// "12.50" for text fields (always a dot, two decimals).
    public static func plain(_ value: Decimal) -> String {
        let rounded = cents(value)
        var s = NSDecimalNumber(decimal: rounded).stringValue
        if let dot = s.firstIndex(of: ".") {
            let decimals = s.distance(from: dot, to: s.endIndex) - 1
            if decimals == 1 { s += "0" }
        } else {
            s += ".00"
        }
        return s
    }
}

public enum ShopDate {
    /// Parses the server's UTC ISO strings, with or without fractional seconds.
    public static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: text) { return d }
        // SQLite style "2026-09-28 12:00:00"
        f.formatOptions = [.withFullDate, .withSpaceBetweenDateAndTime, .withTime, .withColonSeparatorInTime]
        return f.date(from: text)
    }

    /// The server's own format: `YYYY-MM-DDTHH:MM:SS.sssZ` (UTC), comparable as strings.
    public static func string(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }
}

// MARK: Lenient decoding (D1 sends 0/1 for booleans, numbers for ids, REAL for money)

extension KeyedDecodingContainer {
    func flexibleInt(_ key: Key) throws -> Int {
        guard let v = try flexibleIntIfPresent(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "missing \(key.stringValue)"))
        }
        return v
    }

    func flexibleIntIfPresent(_ key: Key) throws -> Int? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let i = try? decode(Int.self, forKey: key) { return i }
        if let d = try? decode(Double.self, forKey: key), d.isFinite { return Int(d) }
        if let s = try? decode(String.self, forKey: key), let i = Int(s) { return i }
        throw DecodingError.typeMismatch(Int.self, .init(codingPath: codingPath + [key], debugDescription: "not an integer"))
    }

    func flexibleBool(_ key: Key) throws -> Bool {
        guard contains(key), try !decodeNil(forKey: key) else { return false }
        if let b = try? decode(Bool.self, forKey: key) { return b }
        if let i = try? decode(Int.self, forKey: key) { return i != 0 }
        return false
    }

    func flexibleString(_ key: Key) throws -> String? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let s = try? decode(String.self, forKey: key) { return s }
        if let i = try? decode(Int.self, forKey: key) { return String(i) }
        return nil
    }

    /// A price: JSON number (or numeric string) to Decimal, rounded to cents.
    func money(_ key: Key) throws -> Decimal? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let d = try? decode(Decimal.self, forKey: key) { return ShopMoney.cents(d) }
        if let s = try? decode(String.self, forKey: key) { return ShopMoney.parse(s) }
        return nil
    }
}
