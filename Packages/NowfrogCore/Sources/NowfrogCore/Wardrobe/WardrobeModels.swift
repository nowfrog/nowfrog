import Foundation

/// A kind of garment. Open-ended: files written by hand may use any value, which reads back as it is.
public struct WardrobeCategory: RawRepresentable, Codable, Hashable, Sendable, Identifiable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var id: String { rawValue }

    public static let tops = WardrobeCategory(rawValue: "tops")
    public static let bottoms = WardrobeCategory(rawValue: "bottoms")
    public static let dresses = WardrobeCategory(rawValue: "dresses")
    public static let outerwear = WardrobeCategory(rawValue: "outerwear")
    public static let shoes = WardrobeCategory(rawValue: "shoes")
    public static let bags = WardrobeCategory(rawValue: "bags")
    public static let accessories = WardrobeCategory(rawValue: "accessories")
    public static let activewear = WardrobeCategory(rawValue: "activewear")
    public static let sleepwear = WardrobeCategory(rawValue: "sleepwear")
    public static let swimwear = WardrobeCategory(rawValue: "swimwear")
    public static let underwear = WardrobeCategory(rawValue: "underwear")
    public static let other = WardrobeCategory(rawValue: "other")

    /// The categories the editor offers, in display order.
    public static let known: [WardrobeCategory] = [
        .tops, .bottoms, .dresses, .outerwear, .shoes, .bags, .accessories,
        .activewear, .sleepwear, .swimwear, .underwear, .other,
    ]

    /// "Tops"; unknown values are shown capitalised.
    public var title: String {
        switch rawValue {
        case "tops": return "Tops"
        case "bottoms": return "Bottoms"
        case "dresses": return "Dresses"
        case "outerwear": return "Outerwear"
        case "shoes": return "Shoes"
        case "bags": return "Bags"
        case "accessories": return "Accessories"
        case "activewear": return "Activewear"
        case "sleepwear": return "Sleepwear"
        case "swimwear": return "Swimwear"
        case "underwear": return "Underwear"
        case "other": return "Other"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    /// Position in `known` (unknown categories last).
    var order: Int { Self.known.firstIndex(of: self) ?? Self.known.count }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self).trimmingCharacters(in: .whitespaces)
        rawValue = text.isEmpty ? "other" : text.lowercased()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// Meteorological seasons (northern hemisphere). An item with no seasons is worn all year.
public enum Season: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case spring, summer, autumn, winter
    public var id: String { rawValue }
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    public static func of(_ day: EventDay) -> Season {
        switch day.month {
        case 3...5: return .spring
        case 6...8: return .summer
        case 9...11: return .autumn
        default: return .winter
        }
    }
}

/// Where a piece of clothing is in the laundry cycle.
public enum LaundryState: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case clean, dirty, washing
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .clean: return "Clean"
        case .dirty: return "To wash"
        case .washing: return "In the wash"
        }
    }
}

/// One piece of clothing, stored as `Wardrobe/Items/<id>.json` with its photos next to it
/// (`<id>.png` the cut-out subject, `<id>-original.jpg` the photo as taken).
public struct WardrobeItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// Kept so old files and backups decode, no longer edited: the item is shown by `displayTitle` (its type).
    public var name: String
    public var category: WardrobeCategory
    /// The type: one of `WardrobeTypes` for the category, or any custom text ("T-shirt", "Sneakers"…).
    public var subcategory: String?
    /// Names from `WardrobePalette` (any text is accepted).
    public var colors: [String]
    /// Empty means every season.
    public var seasons: Set<Season>
    public var brand: String?
    public var size: String?
    /// The price of one piece.
    public var price: Decimal?
    public var currency: String
    /// How many identical pieces this item stands for (five white T-shirts: one item, quantity 5). At least 1.
    public var quantity: Int
    public var purchaseDate: EventDay?
    /// Shop or website it came from.
    public var store: String?
    public var notes: String
    public var tags: [String]
    public var favorite: Bool
    /// Given away, sold or worn out: kept for history, hidden from the closet.
    public var archived: Bool
    public var laundry: LaundryState
    /// After how many wears it goes to the laundry by itself (jeans: 3–5, a shirt: 1).
    public var wearsBeforeWash: Int
    public var wearsSinceWash: Int
    /// File names inside `Wardrobe/Items/`.
    public var cutoutPhoto: String?
    public var originalPhoto: String?
    /// Shows the cut-out (true) or the photo as taken.
    public var usesCutout: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public static let defaultCurrency = "EUR"
    /// The editor's and the commands' range for `quantity`.
    public static let quantityRange = 1...99
    /// The name of an item added from a photo before it is sorted (it has no type yet).
    public static let placeholderName = "New item"

    public init(id: UUID = UUID(), name: String, category: WardrobeCategory = .other, createdAt: Date = Date(timeIntervalSince1970: 0)) {
        self.id = id
        self.name = name
        self.category = category
        subcategory = nil
        colors = []
        seasons = []
        brand = nil
        size = nil
        price = nil
        currency = Self.defaultCurrency
        quantity = 1
        purchaseDate = nil
        store = nil
        notes = ""
        tags = []
        favorite = false
        archived = false
        laundry = .clean
        wearsBeforeWash = 1
        wearsSinceWash = 0
        cutoutPhoto = nil
        originalPhoto = nil
        usesCutout = true
        self.createdAt = createdAt
        updatedAt = createdAt
    }

    /// The file shown for the item: the cut-out when chosen and present, otherwise the original.
    public var displayPhoto: String? {
        if usesCutout, let cutoutPhoto { return cutoutPhoto }
        return originalPhoto ?? cutoutPhoto
    }

    /// What all the pieces cost: the price times the quantity (nil without a price).
    public var totalPrice: Decimal? { price.map { $0 * Decimal(quantity) } }

    private enum CodingKeys: String, CodingKey {
        case id, name, category, subcategory, colors, seasons, brand, size, price, currency, quantity, purchaseDate, store, notes, tags
        case favorite, archived, laundry, wearsBeforeWash, wearsSinceWash, cutoutPhoto, originalPhoto, usesCutout
        case createdAt, updatedAt
    }

    /// Files may be written by hand: only `id` and `name` are required.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        category = try c.decodeIfPresent(WardrobeCategory.self, forKey: .category) ?? .other
        subcategory = try c.decodeIfPresent(String.self, forKey: .subcategory)
        colors = try c.decodeIfPresent([String].self, forKey: .colors) ?? []
        seasons = try Set(c.decodeIfPresent([Season].self, forKey: .seasons) ?? [])
        brand = try c.decodeIfPresent(String.self, forKey: .brand)
        size = try c.decodeIfPresent(String.self, forKey: .size)
        price = try c.decodeIfPresent(Decimal.self, forKey: .price)
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? Self.defaultCurrency
        // Files from before quantities are one piece each.
        quantity = try max(1, c.decodeIfPresent(Int.self, forKey: .quantity) ?? 1)
        purchaseDate = try c.decodeIfPresent(EventDay.self, forKey: .purchaseDate)
        store = try c.decodeIfPresent(String.self, forKey: .store)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        laundry = try c.decodeIfPresent(LaundryState.self, forKey: .laundry) ?? .clean
        wearsBeforeWash = try max(1, c.decodeIfPresent(Int.self, forKey: .wearsBeforeWash) ?? 1)
        wearsSinceWash = try max(0, c.decodeIfPresent(Int.self, forKey: .wearsSinceWash) ?? 0)
        cutoutPhoto = try c.decodeIfPresent(String.self, forKey: .cutoutPhoto)
        originalPhoto = try c.decodeIfPresent(String.self, forKey: .originalPhoto)
        usesCutout = try c.decodeIfPresent(Bool.self, forKey: .usesCutout) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(category, forKey: .category)
        try c.encodeIfPresent(subcategory, forKey: .subcategory)
        try c.encode(colors, forKey: .colors)
        try c.encode(Season.allCases.filter { seasons.contains($0) }, forKey: .seasons)
        try c.encodeIfPresent(brand, forKey: .brand)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(price, forKey: .price)
        try c.encode(currency, forKey: .currency)
        try c.encode(quantity, forKey: .quantity)
        try c.encodeIfPresent(purchaseDate, forKey: .purchaseDate)
        try c.encodeIfPresent(store, forKey: .store)
        try c.encode(notes, forKey: .notes)
        try c.encode(tags, forKey: .tags)
        try c.encode(favorite, forKey: .favorite)
        try c.encode(archived, forKey: .archived)
        try c.encode(laundry, forKey: .laundry)
        try c.encode(wearsBeforeWash, forKey: .wearsBeforeWash)
        try c.encode(wearsSinceWash, forKey: .wearsSinceWash)
        try c.encodeIfPresent(cutoutPhoto, forKey: .cutoutPhoto)
        try c.encodeIfPresent(originalPhoto, forKey: .originalPhoto)
        try c.encode(usesCutout, forKey: .usesCutout)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// What the editor fills in; the store keeps ids, photos, laundry and dates.
public struct WardrobeItemDraft: Equatable, Sendable {
    public var name = ""
    public var category: WardrobeCategory = .tops
    public var subcategory: String?
    public var colors: [String] = []
    public var seasons: Set<Season> = []
    public var brand: String?
    public var size: String?
    public var price: Decimal?
    public var currency = WardrobeItem.defaultCurrency
    public var quantity = 1
    public var purchaseDate: EventDay?
    public var store: String?
    public var notes = ""
    public var tags: [String] = []
    public var wearsBeforeWash = 1

    public init() {}

    public init(_ item: WardrobeItem) {
        name = item.name
        category = item.category
        subcategory = item.subcategory
        colors = item.colors
        seasons = item.seasons
        brand = item.brand
        size = item.size
        price = item.price
        currency = item.currency
        quantity = item.quantity
        purchaseDate = item.purchaseDate
        store = item.store
        notes = item.notes
        tags = item.tags
        wearsBeforeWash = item.wearsBeforeWash
    }
}

/// The photo of a new item: the original as taken (JPEG) and, when the subject could be lifted, the cut-out (PNG).
public struct WardrobePhoto: Equatable, Sendable {
    public var original: Data
    public var cutout: Data?

    public init(original: Data, cutout: Data?) {
        self.original = original
        self.cutout = cutout
    }
}

/// An item placed on a look's square canvas. `x`, `y`: centre, 0…1 of the canvas; `scale`: width as a fraction
/// of the canvas; higher `z` is drawn on top.
public struct LookPiece: Codable, Equatable, Hashable, Sendable {
    public var itemId: UUID
    public var x: Double
    public var y: Double
    public var scale: Double
    public var z: Int

    public static let minScale = 0.08
    public static let maxScale = 1.2

    public init(itemId: UUID, x: Double, y: Double, scale: Double, z: Int) {
        self.itemId = itemId
        self.x = x
        self.y = y
        self.scale = scale
        self.z = z
    }

    /// Kept on the canvas and within a sensible size; NaN becomes the centre.
    func clamped() -> LookPiece {
        func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0.5 }
        let s = scale.isFinite ? min(max(scale, Self.minScale), Self.maxScale) : 0.4
        return LookPiece(itemId: itemId, x: unit(x), y: unit(y), scale: s, z: z)
    }
}

/// An outfit composed from items, stored as `Wardrobe/Looks/<id>.json` (with a `<id>.png` preview).
public struct WardrobeLook: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var pieces: [LookPiece]
    public var seasons: Set<Season>
    public var notes: String
    public var tags: [String]
    public var favorite: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, pieces: [LookPiece], seasons: Set<Season> = [], notes: String = "",
                tags: [String] = [], favorite: Bool = false, createdAt: Date = Date(timeIntervalSince1970: 0)) {
        self.id = id
        self.name = name
        self.pieces = pieces
        self.seasons = seasons
        self.notes = notes
        self.tags = tags
        self.favorite = favorite
        self.createdAt = createdAt
        updatedAt = createdAt
    }

    /// The items in drawing order (bottom first).
    public var itemIds: [UUID] { pieces.sorted { $0.z < $1.z }.map(\.itemId) }

    private enum CodingKeys: String, CodingKey {
        case id, name, pieces, seasons, notes, tags, favorite, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pieces = try c.decodeIfPresent([LookPiece].self, forKey: .pieces) ?? []
        seasons = try Set(c.decodeIfPresent([Season].self, forKey: .seasons) ?? [])
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(pieces, forKey: .pieces)
        try c.encode(Season.allCases.filter { seasons.contains($0) }, forKey: .seasons)
        try c.encode(notes, forKey: .notes)
        try c.encode(tags, forKey: .tags)
        try c.encode(favorite, forKey: .favorite)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

public struct WardrobeLookDraft: Equatable, Sendable {
    public var name: String
    public var pieces: [LookPiece]
    public var seasons: Set<Season> = []
    public var notes = ""
    public var tags: [String] = []

    public init(name: String, pieces: [LookPiece]) {
        self.name = name
        self.pieces = pieces
    }

    public init(_ look: WardrobeLook) {
        name = look.name
        pieces = look.pieces
        seasons = look.seasons
        notes = look.notes
        tags = look.tags
    }
}

/// A day an outfit was worn: a look, or items picked one by one. All of them live in `Wardrobe/worn.json`.
public struct WardrobeWear: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var day: EventDay
    public var lookId: UUID?
    public var itemIds: [UUID]
    public var note: String
    /// When it was logged.
    public var at: Date

    public init(id: UUID = UUID(), day: EventDay, lookId: UUID?, itemIds: [UUID], note: String, at: Date) {
        self.id = id
        self.day = day
        self.lookId = lookId
        self.itemIds = itemIds
        self.note = note
        self.at = at
    }

    private enum CodingKeys: String, CodingKey { case id, day, lookId, itemIds, note, at }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        day = try c.decode(EventDay.self, forKey: .day)
        lookId = try c.decodeIfPresent(UUID.self, forKey: .lookId)
        itemIds = try c.decodeIfPresent([UUID].self, forKey: .itemIds) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date(timeIntervalSince1970: 0)
    }
}

/// Everything the screens show, sorted: items newest first, looks newest first, wears newest day first.
public struct WardrobeSnapshot: Equatable, Sendable {
    public var items: [WardrobeItem]
    public var looks: [WardrobeLook]
    public var wears: [WardrobeWear]

    public init(items: [WardrobeItem], looks: [WardrobeLook], wears: [WardrobeWear]) {
        self.items = items
        self.looks = looks
        self.wears = wears
    }

    public static let empty = WardrobeSnapshot(items: [], looks: [], wears: [])

    public func item(_ id: UUID) -> WardrobeItem? { items.first { $0.id == id } }
    public func look(_ id: UUID) -> WardrobeLook? { looks.first { $0.id == id } }
}
