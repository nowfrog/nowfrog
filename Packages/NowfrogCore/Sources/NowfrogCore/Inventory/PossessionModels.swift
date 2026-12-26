import Foundation

// Documents/Inventory/
//   inventory.json      items, categories, places, book places, books left out of net worth
//   Photos/<file>       each photo as taken (JPEG) and its cut-out (PNG) when the subject could be lifted
//
// The types are called "Possession…" because the Shop already owns `InventoryValue` and `InventoryRow`.

/// How fast a category loses value: a first-year rate, then a yearly rate, never below `floor` × the price.
/// Only used when the category's depreciation is switched on (off by default: Andrea's price counts as entered).
public struct PossessionDepreciation: Codable, Equatable, Hashable, Sendable {
    /// 0…1, for the first year (often steeper).
    public var firstYear: Double
    /// 0…1, for every following year.
    public var annual: Double
    /// 0…1 of the purchase price: the value never goes below it.
    public var floor: Double

    public init(firstYear: Double, annual: Double, floor: Double) {
        self.firstYear = Self.clamp(firstYear)
        self.annual = Self.clamp(annual)
        self.floor = Self.clamp(floor)
    }

    /// The same rate every year.
    public init(annual: Double, floor: Double) {
        self.init(firstYear: annual, annual: annual, floor: floor)
    }

    public static let none = PossessionDepreciation(annual: 0, floor: 1)
    /// What a category Andrea adds starts with.
    public static let custom = PossessionDepreciation(annual: 0.10, floor: 0.10)
    /// Clothes (the Wardrobe, when its depreciation is on): half the first year, then 20% a year, at least 5%.
    public static let clothing = PossessionDepreciation(firstYear: 0.50, annual: 0.20, floor: 0.05)

    public var isNone: Bool { firstYear == 0 && annual == 0 }

    static func clamp(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let annual = try c.decodeIfPresent(Double.self, forKey: .annual) ?? 0
        self.init(firstYear: try c.decodeIfPresent(Double.self, forKey: .firstYear) ?? annual, annual: annual,
                  floor: try c.decodeIfPresent(Double.self, forKey: .floor) ?? 0)
    }
}

/// A category of objects, managed by Andrea (defaults shipped). `Other` always exists and cannot be deleted.
public struct PossessionCategory: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// An SF Symbol name; nil shows the generic box.
    public var symbol: String?
    /// Off by default: the purchase price counts as entered.
    public var depreciates: Bool
    /// The rates used when `depreciates` is on.
    public var depreciation: PossessionDepreciation

    public init(id: String, name: String, symbol: String? = nil, depreciates: Bool = false,
                depreciation: PossessionDepreciation = .custom) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.depreciates = depreciates
        self.depreciation = depreciation
    }

    public static let otherID = "other"

    public var isOther: Bool { id == Self.otherID }

    /// The shipped list, in order (every depreciation off; the rates are the suggested ones when switched on).
    public static let defaults: [PossessionCategory] = [
        PossessionCategory(id: "tech", name: "Tech", symbol: "desktopcomputer", depreciation: .init(annual: 0.25, floor: 0.10)),
        PossessionCategory(id: "furniture", name: "Furniture", symbol: "sofa", depreciation: .init(annual: 0.10, floor: 0.10)),
        PossessionCategory(id: "instruments", name: "Instruments", symbol: "guitars", depreciation: .none),
        PossessionCategory(id: "collectibles", name: "Collectibles", symbol: "star.square.on.square", depreciation: .none),
        PossessionCategory(id: "tools", name: "Tools", symbol: "hammer", depreciation: .init(annual: 0.10, floor: 0.20)),
        PossessionCategory(id: "sports", name: "Sports", symbol: "figure.run", depreciation: .init(annual: 0.20, floor: 0.10)),
        PossessionCategory(id: "appliances", name: "Appliances", symbol: "washer", depreciation: .init(annual: 0.15, floor: 0.10)),
        PossessionCategory(id: otherID, name: "Other", symbol: "shippingbox", depreciation: .init(annual: 0.15, floor: 0.10)),
    ]

    public static var other: PossessionCategory { defaults.last! }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        depreciates = try c.decodeIfPresent(Bool.self, forKey: .depreciates) ?? false
        depreciation = (try? c.decodeIfPresent(PossessionDepreciation.self, forKey: .depreciation)) ?? .custom
    }
}

/// Where an object is, named by Andrea ("Living room", "Cabinet 2 — top shelf", "Parents' house"). Places can sit
/// inside places (Home › Bedroom › Wardrobe).
public struct PossessionPlace: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var parentId: UUID?

    public init(id: UUID = UUID(), name: String, parentId: UUID? = nil) {
        self.id = id
        self.name = name
        self.parentId = parentId
    }
}

public enum PossessionCondition: String, Codable, CaseIterable, Sendable, Identifiable {
    case new, likeNew, good, fair, poor

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .new: return "New"
        case .likeNew: return "Like New"
        case .good: return "Good"
        case .fair: return "Fair"
        case .poor: return "Poor"
        }
    }
}

/// One photo of an object: as taken, and the cut-out subject when Vision found one (file names in `Photos/`).
public struct PossessionPhoto: Codable, Equatable, Hashable, Sendable {
    public var original: String
    public var cutout: String?

    public init(original: String, cutout: String? = nil) {
        self.original = original
        self.cutout = cutout
    }

    /// What the grid shows: the cut-out when there is one.
    public var shown: String { cutout ?? original }
}

/// What eBay listings suggested on a day: asking prices of current listings (not sold prices).
public struct PossessionEbayEstimate: Codable, Equatable, Hashable, Sendable {
    public var median: Decimal
    public var p25: Decimal
    public var p75: Decimal
    /// Listings counted (after dropping outliers).
    public var count: Int
    public var currency: String
    /// The text searched.
    public var query: String
    public var marketplace: String
    public var at: Date

    public init(median: Decimal, p25: Decimal, p75: Decimal, count: Int, currency: String, query: String,
                marketplace: String = "EBAY_IT", at: Date) {
        self.median = median
        self.p25 = p25
        self.p75 = p75
        self.count = count
        self.currency = currency
        self.query = query
        self.marketplace = marketplace
        self.at = at
    }
}

/// An item's current value, set by hand or accepted from an eBay check ("Use This Value"). Whichever was set last
/// is the one kept: setting one replaces the other. Without it, the item is worth its purchase price.
public struct PossessionValue: Codable, Equatable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case manual, ebay
    }

    public var amount: Decimal
    public var currency: String
    public var source: Source
    public var at: Date
    /// The check it came from (source eBay).
    public var ebay: PossessionEbayEstimate?

    public init(amount: Decimal, currency: String, source: Source, at: Date, ebay: PossessionEbayEstimate? = nil) {
        self.amount = amount
        self.currency = currency
        self.source = source
        self.at = at
        self.ebay = ebay
    }

    public static func accepted(_ e: PossessionEbayEstimate, at: Date) -> PossessionValue {
        PossessionValue(amount: e.median, currency: e.currency, source: .ebay, at: at, ebay: e)
    }
}

public struct PossessionItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let defaultCurrency = "EUR"

    public var id: UUID
    public var name: String
    /// A `PossessionCategory.id`; an id no longer in the list counts as Other.
    public var category: String
    public var brand: String?
    public var model: String?
    /// The price of one piece.
    public var purchasePrice: Decimal?
    public var currency: String
    /// How many identical objects this item stands for (four dining chairs: one item, quantity 4). At least 1.
    /// Prices and values (purchase, manual, eBay) are per piece; the item is worth that times the quantity.
    public var quantity: Int
    public var purchaseDate: EventDay?
    public var store: String?
    public var condition: PossessionCondition?
    public var notes: String
    public var serial: String?
    /// The product's barcode (EAN/UPC), typed or sent by Claude; the eBay search starts from it.
    public var barcode: String?
    public var placeId: UUID?
    public var photos: [PossessionPhoto]
    /// Set by hand or accepted from eBay; nil: the purchase price counts.
    public var currentValue: PossessionValue?
    /// The eBay match the weekly server check re-prices (only after "Use This Value"; a typed value stops it).
    public var ebayTracking: PossessionEbayTracking?
    public var includeInNetWorth: Bool
    public var createdAt: Date
    public var updatedAt: Date

    /// The editor's and the commands' range for `quantity`.
    public static let quantityRange = 1...99

    public init(id: UUID = UUID(), name: String, category: String = PossessionCategory.otherID, brand: String? = nil,
                model: String? = nil, purchasePrice: Decimal? = nil, currency: String = Self.defaultCurrency, quantity: Int = 1,
                purchaseDate: EventDay? = nil, store: String? = nil, condition: PossessionCondition? = nil, notes: String = "",
                serial: String? = nil, barcode: String? = nil, placeId: UUID? = nil, photos: [PossessionPhoto] = [],
                currentValue: PossessionValue? = nil, ebayTracking: PossessionEbayTracking? = nil, includeInNetWorth: Bool = true,
                createdAt: Date, updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.brand = brand
        self.model = model
        self.purchasePrice = purchasePrice
        self.currency = currency
        self.quantity = Self.clampQuantity(quantity)
        self.purchaseDate = purchaseDate
        self.store = store
        self.condition = condition
        self.notes = notes
        self.serial = serial
        self.barcode = barcode
        self.placeId = placeId
        self.photos = photos
        self.currentValue = currentValue
        self.ebayTracking = ebayTracking
        self.includeInNetWorth = includeInNetWorth
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? PossessionCategory.otherID
        brand = try c.decodeIfPresent(String.self, forKey: .brand)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        purchasePrice = try c.decodeIfPresent(Decimal.self, forKey: .purchasePrice)
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? Self.defaultCurrency
        // Files from before quantities are one piece each.
        quantity = Self.clampQuantity((try? c.decodeIfPresent(Int.self, forKey: .quantity)) ?? 1)
        purchaseDate = try? c.decodeIfPresent(EventDay.self, forKey: .purchaseDate)
        store = try c.decodeIfPresent(String.self, forKey: .store)
        condition = try? c.decodeIfPresent(PossessionCondition.self, forKey: .condition)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        serial = try c.decodeIfPresent(String.self, forKey: .serial)
        barcode = try? c.decodeIfPresent(String.self, forKey: .barcode)
        placeId = try c.decodeIfPresent(UUID.self, forKey: .placeId)
        photos = (try? c.decodeIfPresent([PossessionPhoto].self, forKey: .photos)) ?? []
        currentValue = try? c.decodeIfPresent(PossessionValue.self, forKey: .currentValue)
        ebayTracking = try? c.decodeIfPresent(PossessionEbayTracking.self, forKey: .ebayTracking)
        includeInNetWorth = try c.decodeIfPresent(Bool.self, forKey: .includeInNetWorth) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    /// Within `quantityRange` (anything below 1 is one piece).
    public static func clampQuantity(_ q: Int) -> Int {
        min(max(q, quantityRange.lowerBound), quantityRange.upperBound)
    }

    /// What all the pieces cost: the purchase price times the quantity (nil without a price).
    public var totalPurchasePrice: Decimal? { purchasePrice.map { $0 * Decimal(quantity) } }

    /// The barcode as eBay takes it (8 to 14 digits; an ISBN-10 becomes its ISBN-13); nil when it isn't one.
    public var ebayGTIN: String? {
        guard let raw = barcode else { return nil }
        let code = raw.filter { !$0.isWhitespace && $0 != "-" }
        if let isbn = PhysicalBooks.isbn13(code) { return isbn }
        return (8...14).contains(code.count) && code.allSatisfy({ $0.isASCII && $0.isNumber }) ? code : nil
    }

    /// The text an eBay search starts from: brand and model, else brand and name, else the name. Andrea edits it
    /// before searching; nothing else about the item is sent.
    public var ebayQuery: String {
        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        let b = clean(brand), m = clean(model), n = clean(name)
        if let m { return [b, m].compactMap { $0 }.joined(separator: " ") }
        if let b, let n { return n.localizedCaseInsensitiveContains(b) ? n : "\(b) \(n)" }
        return n ?? b ?? ""
    }
}

/// The editable fields of an item (the editor's draft). `manualValue` is the current value typed in the editor:
/// changed, it becomes a manual value dated now; cleared, the item goes back to its purchase price.
public struct PossessionDraft: Equatable, Sendable {
    public var name = ""
    public var category = PossessionCategory.otherID
    public var brand: String?
    public var model: String?
    /// Per piece.
    public var purchasePrice: Decimal?
    public var currency = PossessionItem.defaultCurrency
    public var quantity = 1
    public var purchaseDate: EventDay?
    public var store: String?
    public var condition: PossessionCondition?
    public var notes = ""
    public var serial: String?
    public var barcode: String?
    public var placeId: UUID?
    /// Per piece.
    public var manualValue: Decimal?
    public var includeInNetWorth = true

    public init() {}

    public init(_ item: PossessionItem) {
        name = item.name
        category = item.category
        brand = item.brand
        model = item.model
        purchasePrice = item.purchasePrice
        currency = item.currency
        quantity = item.quantity
        purchaseDate = item.purchaseDate
        store = item.store
        condition = item.condition
        notes = item.notes
        serial = item.serial
        barcode = item.barcode
        placeId = item.placeId
        manualValue = item.currentValue?.amount
        includeInNetWorth = item.includeInNetWorth
    }

    func apply(to item: inout PossessionItem, now: Date) {
        item.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        item.category = category
        item.brand = Self.clean(brand)
        item.model = Self.clean(model)
        item.purchasePrice = purchasePrice
        item.currency = Self.clean(currency)?.uppercased() ?? PossessionItem.defaultCurrency
        item.quantity = PossessionItem.clampQuantity(quantity)
        item.purchaseDate = purchaseDate
        item.store = Self.clean(store)
        item.condition = condition
        item.notes = notes
        item.serial = Self.clean(serial)
        item.barcode = Self.clean(barcode)
        item.placeId = placeId
        item.includeInNetWorth = includeInNetWorth
        if let v = manualValue {
            // Untouched: the accepted eBay value (or the earlier manual one) stays with its source and date.
            if item.currentValue?.amount != v {
                item.currentValue = PossessionValue(amount: v, currency: item.currency, source: .manual, at: now)
                item.ebayTracking = nil      // a typed value is never re-priced
            }
        } else {
            item.currentValue = nil
            item.ebayTracking = nil
        }
    }

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// The Inventory-side record of a physical book (BookFrog's own data is never written for it): its current value,
/// typed by hand or accepted from an eBay search. The purchase price stays BookFrog's `purchasePrice`.
public struct PossessionBookRecord: Codable, Equatable, Hashable, Sendable {
    /// Set by hand or accepted from eBay; nil: the book counts at its purchase price.
    public var currentValue: PossessionValue?

    public init(currentValue: PossessionValue? = nil) {
        self.currentValue = currentValue
    }

    public var isEmpty: Bool { currentValue == nil }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentValue = try? c.decodeIfPresent(PossessionValue.self, forKey: .currentValue)
    }
}

/// `Inventory/inventory.json`.
public struct PossessionFile: Codable, Equatable, Sendable {
    public var version: Int
    public var items: [PossessionItem]
    /// In Andrea's order; always holds Other.
    public var categories: [PossessionCategory]
    /// In Andrea's order (siblings keep this relative order).
    public var places: [PossessionPlace]
    /// Physical books' places (BookFrog book id → place), kept here so the books themselves don't change.
    public var bookPlaces: [String: UUID]
    /// Physical books left out of net worth.
    public var excludedBooks: Set<String>
    /// Physical books' current values (BookFrog book id → record), kept here so the books themselves don't change.
    public var bookRecords: [String: PossessionBookRecord]
    /// The Wardrobe's value with the clothing depreciation (off: the prices as entered).
    public var wardrobeDepreciates: Bool
    /// "Notify on big eBay rises" for every tracked item (each item has its own switch too).
    public var notifyEbayRises: Bool

    public init(items: [PossessionItem] = [], categories: [PossessionCategory] = PossessionCategory.defaults,
                places: [PossessionPlace] = [], bookPlaces: [String: UUID] = [:], excludedBooks: Set<String> = [],
                bookRecords: [String: PossessionBookRecord] = [:], wardrobeDepreciates: Bool = false,
                notifyEbayRises: Bool = true) {
        version = 1
        self.items = items
        self.categories = categories
        self.places = places
        self.bookPlaces = bookPlaces
        self.excludedBooks = excludedBooks
        self.bookRecords = bookRecords
        self.wardrobeDepreciates = wardrobeDepreciates
        self.notifyEbayRises = notifyEbayRises
        normalize()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        items = try c.decodeIfPresent([PossessionItem].self, forKey: .items) ?? []
        categories = try c.decodeIfPresent([PossessionCategory].self, forKey: .categories) ?? PossessionCategory.defaults
        places = try c.decodeIfPresent([PossessionPlace].self, forKey: .places) ?? []
        bookPlaces = try c.decodeIfPresent([String: UUID].self, forKey: .bookPlaces) ?? [:]
        excludedBooks = try c.decodeIfPresent(Set<String>.self, forKey: .excludedBooks) ?? []
        bookRecords = (try? c.decodeIfPresent([String: PossessionBookRecord].self, forKey: .bookRecords)) ?? [:]
        wardrobeDepreciates = try c.decodeIfPresent(Bool.self, forKey: .wardrobeDepreciates) ?? false
        notifyEbayRises = try c.decodeIfPresent(Bool.self, forKey: .notifyEbayRises) ?? true
        normalize()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(items, forKey: .items)
        try c.encode(categories, forKey: .categories)
        try c.encode(places, forKey: .places)
        try c.encode(bookPlaces, forKey: .bookPlaces)
        try c.encode(excludedBooks.sorted(), forKey: .excludedBooks)
        try c.encode(bookRecords, forKey: .bookRecords)
        try c.encode(wardrobeDepreciates, forKey: .wardrobeDepreciates)
        try c.encode(notifyEbayRises, forKey: .notifyEbayRises)
    }

    private enum CodingKeys: String, CodingKey {
        case version, items, categories, places, bookPlaces, excludedBooks, bookRecords, wardrobeDepreciates, notifyEbayRises
    }

    /// The Inventory-side record of a physical book (empty when none).
    public func bookRecord(_ bookId: String) -> PossessionBookRecord {
        bookRecords[bookId] ?? PossessionBookRecord()
    }

    /// Other always exists (added back last when missing); duplicate ids keep the first; empty book records go.
    mutating func normalize() {
        bookRecords = bookRecords.filter { !$0.value.isEmpty }
        var seen = Set<String>()
        categories = categories.filter { seen.insert($0.id).inserted }
        if !categories.contains(where: \.isOther) { categories.append(PossessionCategory.other) }
        var placeIds = Set<UUID>()
        places = places.filter { placeIds.insert($0.id).inserted }
    }

    public func item(_ id: UUID) -> PossessionItem? { items.first { $0.id == id } }

    /// The category of an item (Other when its category was removed).
    public func category(_ id: String) -> PossessionCategory {
        categories.first { $0.id == id } ?? categories.first(where: \.isOther) ?? PossessionCategory.other
    }

    public func place(_ id: UUID?) -> PossessionPlace? {
        guard let id else { return nil }
        return places.first { $0.id == id }
    }
}
