import Foundation

/// What an object is worth now, and why.
public struct PossessionWorth: Equatable, Sendable {
    public enum Basis: String, Sendable {
        /// Typed by Andrea.
        case manual
        /// An eBay check Andrea accepted.
        case ebay
        /// The purchase price as entered.
        case purchase
        /// The purchase price less the category's depreciation (only when switched on).
        case depreciated
    }

    public var amount: Decimal
    public var currency: String
    public var basis: Basis
    /// When the manual or eBay value was set.
    public var at: Date?

    public init(amount: Decimal, currency: String, basis: Basis, at: Date? = nil) {
        self.amount = amount
        self.currency = currency
        self.basis = basis
        self.at = at
    }

    public var label: String {
        switch basis {
        case .manual: return "Set by hand"
        case .ebay: return "eBay asking prices"
        case .purchase: return "Purchase price"
        case .depreciated: return "Depreciated price"
        }
    }
}

/// Totals per currency (each item stays in its own currency until Finance converts with the day's rates).
public struct PossessionTotals: Equatable, Sendable {
    public var byCurrency: [String: Decimal]
    /// Items counted (with a value).
    public var counted: Int
    /// Items with no value source at all: left out.
    public var unpriced: Int

    public init(byCurrency: [String: Decimal] = [:], counted: Int = 0, unpriced: Int = 0) {
        self.byCurrency = byCurrency
        self.counted = counted
        self.unpriced = unpriced
    }

    public static let zero = PossessionTotals()

    public var isEmpty: Bool { byCurrency.values.allSatisfy { $0 == 0 } }

    public mutating func add(_ worth: PossessionWorth?) {
        guard let worth else {
            unpriced += 1
            return
        }
        byCurrency[worth.currency.uppercased(), default: 0] += worth.amount
        counted += 1
    }

    public static func + (a: PossessionTotals, b: PossessionTotals) -> PossessionTotals {
        PossessionTotals(byCurrency: a.byCurrency.merging(b.byCurrency, uniquingKeysWith: +),
                         counted: a.counted + b.counted, unpriced: a.unpriced + b.unpriced)
    }

    /// In euros with `rates`; currencies without a rate are listed instead of guessed.
    public func eur(_ rates: FinanceRates?) -> (total: Decimal, missing: [String]) {
        var total: Decimal = 0
        var missing: [String] = []
        for (currency, amount) in byCurrency where amount != 0 {
            if currency == "EUR" {
                total += amount
            } else if let v = rates?.toEUR(amount, currency) {
                total += v
            } else {
                missing.append(currency)
            }
        }
        return (FinanceMath.round(total), missing.sorted())
    }
}

/// Values of objects. Rules (Andrea): an accepted eBay value or a manual value, whichever was set last, wins; else
/// the purchase price as entered, less the category's depreciation only when that category has it switched on.
/// Nothing is ever estimated automatically.
public enum PossessionValuation {
    /// Years between two days (365.25-day years).
    /// Whole years by anniversary (25 Dec 2025 → 25 Dec 2026 is exactly 1), plus the days since the last one / 365.
    public static func years(from start: EventDay, to end: EventDay) -> Double {
        guard end.dayNumber > start.dayNumber else { return 0 }
        var whole = end.year - start.year
        if (end.month, end.day) < (start.month, start.day) { whole -= 1 }
        let anniversary = Self.anniversary(of: start, after: whole)
        return Double(whole) + Double(max(0, end.dayNumber - anniversary.dayNumber)) / 365
    }

    /// `start` moved `years` later; 29 February becomes 28 February in other years.
    private static func anniversary(of start: EventDay, after years: Int) -> EventDay {
        let y = start.year + years
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        return EventDay(y, start.month, start.month == 2 && start.day == 29 && !leap ? 28 : start.day)
    }

    /// `price × (1−first)^min(y,1) × (1−annual)^max(y−1,0)`, at least `price × floor`, rounded to the cent.
    public static func depreciated(_ price: Decimal, _ rule: PossessionDepreciation, years y: Double) -> Decimal {
        guard price > 0, !rule.isNone, y > 0 else { return price }
        let p = NSDecimalNumber(decimal: price).doubleValue
        var factor = pow(1 - rule.firstYear, min(y, 1))
        if y > 1 { factor *= pow(1 - rule.annual, y - 1) }
        let value = max(p * factor, p * rule.floor)
        return FinanceMath.round(Decimal(value))
    }

    public static func worth(_ item: PossessionItem, category: PossessionCategory, today: EventDay,
                             calendar: Calendar) -> PossessionWorth? {
        if let v = item.currentValue {
            return PossessionWorth(amount: v.amount, currency: v.currency, basis: v.source == .ebay ? .ebay : .manual, at: v.at)
        }
        guard let price = item.purchasePrice else { return nil }
        guard category.depreciates, !category.depreciation.isNone else {
            return PossessionWorth(amount: price, currency: item.currency, basis: .purchase)
        }
        let start = item.purchaseDate ?? EventDay(item.createdAt, in: calendar)
        let value = depreciated(price, category.depreciation, years: years(from: start, to: today))
        return PossessionWorth(amount: value, currency: item.currency, basis: value == price ? .purchase : .depreciated)
    }

    public static func worth(_ item: PossessionItem, in file: PossessionFile, today: EventDay, calendar: Calendar) -> PossessionWorth? {
        worth(item, category: file.category(item.category), today: today, calendar: calendar)
    }

    // MARK: Books

    /// A physical book is worth its purchase price (books don't depreciate).
    public static func worth(_ book: Book) -> PossessionWorth? {
        guard let price = PhysicalBooks.price(book) else { return nil }
        return PossessionWorth(amount: price, currency: PhysicalBooks.currency(book), basis: .purchase)
    }

    // MARK: Wardrobe

    /// A piece of clothing: its price, or with the clothing depreciation when Andrea switched it on.
    public static func worth(_ item: WardrobeItem, depreciates: Bool, today: EventDay, calendar: Calendar) -> PossessionWorth? {
        guard let price = item.price else { return nil }
        guard depreciates else { return PossessionWorth(amount: price, currency: item.currency, basis: .purchase) }
        let start = item.purchaseDate ?? EventDay(item.createdAt, in: calendar)
        let value = depreciated(price, .clothing, years: years(from: start, to: today))
        return PossessionWorth(amount: value, currency: item.currency, basis: value == price ? .purchase : .depreciated)
    }

    /// The clothes still owned (archived ones left out).
    public static func wardrobe(_ items: [WardrobeItem], depreciates: Bool, today: EventDay, calendar: Calendar) -> PossessionTotals {
        var t = PossessionTotals()
        for i in items where !i.archived {
            t.add(worth(i, depreciates: depreciates, today: today, calendar: calendar))
        }
        return t
    }

    /// Inventory items counted in net worth plus the physical books not left out.
    public static func physical(_ file: PossessionFile, books: [Book], today: EventDay, calendar: Calendar) -> PossessionTotals {
        var t = PossessionTotals()
        for i in file.items where i.includeInNetWorth {
            t.add(worth(i, in: file, today: today, calendar: calendar))
        }
        for b in books where !file.excludedBooks.contains(b.id) {
            t.add(worth(b))
        }
        return t
    }
}

/// The books of BookFrog that are physical objects on a shelf.
public enum PhysicalBooks {
    static let physicalFormats: Set<String> = ["hardcover", "paperback"]

    /// Not on the wishlist, and a Hardcover/Paperback, tagged "Physical", or in a list called "Physical".
    public static func isPhysical(_ book: Book, physicalLists: Set<String>) -> Bool {
        guard !book.wishlist else { return false }
        if physicalFormats.contains(book.format.trimmingCharacters(in: .whitespaces).lowercased()) { return true }
        if book.tags.contains(where: { isPhysicalName($0) }) { return true }
        return physicalLists.contains(book.id)
    }

    static func isPhysicalName(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).compare("physical", options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// When BookFrog has a list called "Physical", that list alone decides (a book moved out of it leaves the
    /// Inventory even if its format still says Hardcover); without such a list, format and tags decide.
    public static func books(in library: BookLibrary) -> [Book] {
        let lists = library.lists.filter { isPhysicalName($0.name) }
        if !lists.isEmpty {
            let ids = Set(lists.flatMap(\.bookIds))
            return library.books.filter { !$0.wishlist && ids.contains($0.id) }
        }
        return library.books.filter { isPhysical($0, physicalLists: []) }
    }

    /// BookFrog's `purchasePrice` (text, from BookBuddy: "12,50", "€ 12.50", "1.234,50", 12.5).
    public static func price(_ book: Book) -> Decimal? {
        parsePrice(book.text("purchasePrice"))
    }

    public static func currency(_ book: Book) -> String {
        let c = book.text("purchaseCurrency").trimmingCharacters(in: .whitespaces).uppercased()
        switch c {
        case "", "€": return "EUR"
        case "$": return "USD"
        case "£": return "GBP"
        default: return c.count == 3 ? c : "EUR"
        }
    }

    /// A money amount typed by a person, either decimal separator; nil when there is no positive number.
    public static func parsePrice(_ raw: String) -> Decimal? {
        var s = String(raw.filter { $0.isNumber || $0 == "," || $0 == "." || $0 == "-" })
        guard !s.isEmpty, !s.hasPrefix("-") else { return nil }
        let lastComma = s.lastIndex(of: ","), lastDot = s.lastIndex(of: ".")
        switch (lastComma, lastDot) {
        case let (c?, d?):
            // The later one is the decimal separator, the other groups thousands.
            if c > d { s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
            else { s = s.replacingOccurrences(of: ",", with: "") }
        case (_?, nil):
            let parts = s.split(separator: ",", omittingEmptySubsequences: false)
            // "1,234" with exactly three digits after one comma is ambiguous: BookBuddy writes decimals, so a comma
            // is a decimal separator unless there are several of them.
            s = parts.count > 2 ? parts.joined() : s.replacingOccurrences(of: ",", with: ".")
        case (nil, _?):
            let parts = s.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count > 2 { s = parts.joined() }
        case (nil, nil):
            break
        }
        guard let d = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")), d > 0 else { return nil }
        return d
    }
}

extension PossessionValuation {
    /// Finance › Other assets: "Wardrobe" and "Physical items", each only when its section holds something.
    public static func financeRows(_ file: PossessionFile, physicalBooks: [Book], wardrobe: [WardrobeItem],
                                   today: EventDay, calendar: Calendar) -> [FinanceDerivedAsset] {
        var out: [FinanceDerivedAsset] = []
        let w = Self.wardrobe(wardrobe, depreciates: file.wardrobeDepreciates, today: today, calendar: calendar)
        if w.counted + w.unpriced > 0 {
            out.append(FinanceDerivedAsset(id: FinanceDerivedAsset.wardrobeID, name: "Wardrobe", byCurrency: w.byCurrency,
                                           counted: w.counted, unpriced: w.unpriced))
        }
        let p = physical(file, books: physicalBooks, today: today, calendar: calendar)
        if p.counted + p.unpriced > 0 {
            out.append(FinanceDerivedAsset(id: FinanceDerivedAsset.physicalItemsID, name: "Physical items", byCurrency: p.byCurrency,
                                           counted: p.counted, unpriced: p.unpriced))
        }
        return out
    }
}
