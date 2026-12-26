import Foundation

// MARK: Inventory valuation (for Finance)

/// What the shop stock is worth, for the Finance section (net worth). Implemented by `ShopStore`.
public protocol InventoryValuation: Sendable {
    func inventoryValue() async throws -> InventoryValue
}

public struct InventoryCategoryValue: Equatable, Sendable, Codable {
    public var category: String
    public var value: Decimal
    public var items: Int

    public init(category: String, value: Decimal, items: Int) {
        self.category = category
        self.value = value
        self.items = items
    }
}

public struct InventoryValue: Equatable, Sendable, Codable {
    public var total: Decimal
    public var currency: String
    /// Richest category first.
    public var byCategory: [InventoryCategoryValue]
    /// When the figures were last confirmed by the server.
    public var asOf: Date
    /// Owned items left out because none of their open listings has a price (counted, never guessed).
    public var unpriced: Int

    public init(total: Decimal, currency: String = "EUR", byCategory: [InventoryCategoryValue], asOf: Date, unpriced: Int) {
        self.total = total
        self.currency = currency
        self.byCategory = byCategory
        self.asOf = asOf
        self.unpriced = unpriced
    }
}

/// The shop's statistics, ported from the Surface (`statistiche.py`, `stanza.valore`) onto the phone's mirror.
/// Columns the cloud doesn't carry are replaced: categories come from titles only (no `categoria`), and "listed since"
/// is the listing's first-seen date (`visto_il`, not `pubblicato_il`).
public enum ShopStats {
    /// Container labels that are a catalogue, not stock ("On demand" 3D prints): out of every figure.
    public static let noStockContainers: Set<String> = ["OD"]

    // MARK: Stock value (stanza.valore)

    public struct Holding: Equatable, Sendable {
        public let item: ShopItem
        /// The highest price among its open (active or draft) listings.
        public let price: Decimal
        /// `price × lots`.
        public let value: Decimal
        public let listing: ShopListing
    }

    /// Owned stock: not merged, not in the trash, in a container that holds stock. Each with its value when priced.
    public static func holdings(_ catalog: ShopCatalog) -> (priced: [Holding], unpriced: [ShopItem]) {
        var priced: [Holding] = []
        var unpriced: [ShopItem] = []
        for item in catalog.snapshot.items.values.sorted(by: { $0.id < $1.id }) {
            guard !item.isMerged, !item.isTrashed, let c = catalog.container(item.containerId),
                  !noStockContainers.contains(c.number) else { continue }
            let best = catalog.listings(of: item.id).filter { catalog.isOpen($0) && $0.price != nil }
                .max { ($0.price!, -$0.id) < ($1.price!, -$1.id) }
            if let best, let price = best.price {
                priced.append(Holding(item: item, price: price, value: price * Decimal(max(item.lots, 1)), listing: best))
            } else {
                unpriced.append(item)
            }
        }
        return (priced, unpriced)
    }

    public struct StockValue: Equatable, Sendable {
        /// Everything to sell at home (published and drafts with a price).
        public var all: Decimal
        /// Only what is for sale right now.
        public var forSale: Decimal
        public var forSaleItems: Int
        public var pricedItems: Int
        public var unpricedItems: Int
    }

    public static func stockValue(_ catalog: ShopCatalog) -> StockValue {
        let (priced, unpriced) = holdings(catalog)
        let selling = priced.filter { $0.item.status == .forSale }
        return StockValue(all: ShopMoney.cents(priced.reduce(0) { $0 + $1.value }),
                          forSale: ShopMoney.cents(selling.reduce(0) { $0 + $1.value }),
                          forSaleItems: selling.count, pricedItems: priced.count, unpricedItems: unpriced.count)
    }

    /// How much the stock is worth, category by category, richest first (statistiche.composizione).
    public static func composition(_ catalog: ShopCatalog) -> [InventoryCategoryValue] {
        var table: [String: InventoryCategoryValue] = [:]
        for h in holdings(catalog).priced {
            let name = category(title: h.listing.title ?? h.item.title)
            var v = table[name] ?? InventoryCategoryValue(category: name, value: 0, items: 0)
            v.value += h.value
            v.items += 1
            table[name] = v
        }
        return table.values.map { InventoryCategoryValue(category: $0.category, value: ShopMoney.cents($0.value), items: $0.items) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.category < $1.category }
    }

    /// Finance's figure: current asking prices of owned stock (there is no purchase price in FrogShop).
    public static func valuation(_ catalog: ShopCatalog, asOf: Date) -> InventoryValue {
        let stock = stockValue(catalog)
        return InventoryValue(total: stock.all, byCategory: composition(catalog), asOf: asOf, unpriced: stock.unpricedItems)
    }

    // MARK: Categories (statistiche.TIPOLOGIE, title words only)

    public static let other = "Other"

    static let categories: [(name: String, words: [String])] = [
        ("Pokémon cards", ["pokémon", "pokemon"]),
        ("Stickers", ["panini", "figurin", "calciatori"]),
        ("LEGO", ["lego", "technic", "bionicle", "duplo", "ninjago", "mattoncin"]),
        ("3D prints", ["stampa 3d", "stampato 3d", "stampa3d"]),
        ("Books & magazines", ["libro", "romanzo", "rivista", "dizionario", "enciclopedia", "silloge", "manuale"]),
        ("Comics", ["fumetto", "tex ", "topolino", "diabolik", "albo ", "manga"]),
        ("Film & music", ["vhs", "dvd", "blu ray", "blu-ray", "vinile", "musicassetta", "cofanetto"]),
        ("Clothing", ["blazer", "cappotto", "gilet", "panciotto", "maglia", "maglione", "camicia", "camicetta", "pantalon",
                      "giacca", "giubbotto", "felpa", "scarpe", "scarpa", "stivali", "borsa", "borsetta", "cintura",
                      "sciarpa", "cravatta", "cappello", "guanti", "vestito", "gonna", "jeans", "canotta", "t-shirt", "polo "]),
        ("Electronics", ["docking", "caricabatterie", "cavo usb", "auricolari", "cuffie", "hard disk", "stampante",
                         "monitor", "tastiera"]),
        ("Art & collectibles", ["litografia", "quadro", "gagliardetto", "stendardo", "crocifisso", "statuetta", "miniatura"]),
    ]

    public static func category(title: String) -> String {
        let text = title.lowercased()
        for c in categories where c.words.contains(where: { text.contains($0) }) { return c.name }
        return other
    }

    // MARK: Ageing (statistiche.invecchiamento)

    public struct AgeBand: Equatable, Sendable {
        public var label: String
        public var listings: Int
        public var value: Decimal
    }

    static let bands: [(String, Int?)] = [
        ("Under 30 days", 30), ("30–90 days", 90), ("90–180 days", 180), ("180–365 days", 365), ("Over a year", nil),
    ]

    /// Active listings by how long they've been up, by count and value; every band present even when empty.
    /// Listings without a date are left out and counted in `undated`.
    public static func ageing(_ catalog: ShopCatalog, now: Date) -> (bands: [AgeBand], undated: Int, undatedValue: Decimal) {
        var out = bands.map { AgeBand(label: $0.0, listings: 0, value: 0) }
        var undated = 0
        var undatedValue: Decimal = 0
        for l in activeStockListings(catalog) {
            guard let price = l.price else { continue }
            guard let seen = ShopDate.parse(l.seenAt) else {
                undated += 1
                undatedValue += price
                continue
            }
            let days = now.timeIntervalSince(seen) / 86_400
            let index = bands.firstIndex { $0.1.map { days < Double($0) } ?? true } ?? bands.count - 1
            out[index].listings += 1
            out[index].value += price
        }
        return (out.map { AgeBand(label: $0.label, listings: $0.listings, value: ShopMoney.cents($0.value)) },
                undated, ShopMoney.cents(undatedValue))
    }

    /// The oldest active listings, longest-waiting first (statistiche.da_ribassare): what to reduce or withdraw.
    public static func toReduce(_ catalog: ShopCatalog, limit: Int = 30) -> [ShopListing] {
        activeStockListings(catalog).filter { $0.seenAt != nil }
            .sorted { ($0.seenAt ?? "", $0.id) < ($1.seenAt ?? "", $1.id) }
            .prefix(limit).map { $0 }
    }

    /// Active listings, minus those only linked to "on demand" items. "Active" is the catalog's reading
    /// (`ShopCatalog.isOpen`): the listing of an item sold and waiting in the trash is still `attivo` on the server,
    /// and used to show up here as stock to reduce.
    static func activeStockListings(_ catalog: ShopCatalog) -> [ShopListing] {
        catalog.snapshot.listings.values.filter { l in
            guard l.state == "attivo", l.id > 0, catalog.isOpen(l) else { return false }
            let owners = catalog.items(sharing: l.id)
            return !owners.contains { catalog.container($0.containerId).map { noStockContainers.contains($0.number) } ?? false }
        }
    }

    // MARK: Sales (from the activity log, like the Surface's diary)

    public struct SalesSummary: Equatable, Sendable {
        public var sales: Int
        /// Sum of the known amounts.
        public var revenue: Decimal
        /// Sales with an amount.
        public var pricedSales: Int
        public var averagePrice: Decimal?
        /// Days the figures actually cover: from the first sale in the period (if later) to its end or today.
        public var coveredDays: Int
        public var piecesPerDay: Double
        public var revenuePerDay: Decimal
        /// Days until the stock for sale runs out at this pace, by pieces and by value (nil without sales).
        public var depletionDaysByPieces: Int?
        public var depletionDaysByValue: Int?
    }

    public static func sales(_ events: [ActivityEvent], in period: DateInterval, stock: StockValue, now: Date,
                             calendar: Calendar) -> SalesSummary {
        let sold = events.filter { $0.section == .shop && $0.kind == .sold && period.contains($0.at) }
        let revenue = ShopMoney.cents(sold.compactMap(\.value).reduce(0, +))
        let priced = sold.filter { $0.value != nil }.count
        var covered = 0
        if let first = sold.map(\.at).min() {
            let start = calendar.startOfDay(for: max(first, period.start))
            let end = min(now, period.end)
            let days = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: end)).day ?? 0
            covered = max(days, 0) + 1
        }
        let perDay = covered > 0 ? Double(sold.count) / Double(covered) : 0
        let revenuePerDay = covered > 0 ? ShopMoney.cents(revenue / Decimal(covered)) : 0
        var byPieces: Int?
        var byValue: Int?
        if perDay > 0 { byPieces = Int((Double(stock.forSaleItems) / perDay).rounded()) }
        if covered > 0, revenue > 0 {
            let days = NSDecimalNumber(decimal: stock.forSale * Decimal(covered) / revenue).doubleValue
            byValue = Int(days.rounded())
        }
        return SalesSummary(sales: sold.count, revenue: revenue, pricedSales: priced,
                            averagePrice: priced > 0 ? ShopMoney.cents(revenue / Decimal(priced)) : nil,
                            coveredDays: covered, piecesPerDay: perDay, revenuePerDay: revenuePerDay,
                            depletionDaysByPieces: byPieces, depletionDaysByValue: byValue)
    }

    public struct Month: Equatable, Sendable, Identifiable {
        /// First day of the month (calendar's zone).
        public var start: Date
        public var sold: Int
        public var revenue: Decimal
        public var added: Int
        public var discarded: Int
        public var id: Date { start }
    }

    /// Month by month: items sold (and the money), added and thrown away; the last `months` months up to `now`,
    /// empty months included.
    public static func months(_ events: [ActivityEvent], months count: Int, now: Date, calendar: Calendar) -> [Month] {
        guard count > 0, let thisMonth = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        var starts: [Date] = []
        for back in stride(from: count - 1, through: 0, by: -1) {
            if let d = calendar.date(byAdding: .month, value: -back, to: thisMonth) { starts.append(d) }
        }
        var table = Dictionary(uniqueKeysWithValues: starts.map { ($0, Month(start: $0, sold: 0, revenue: 0, added: 0, discarded: 0)) })
        for e in events where e.section == .shop {
            guard let m = calendar.dateInterval(of: .month, for: e.at)?.start, var row = table[m] else { continue }
            switch e.kind {
            case .sold:
                row.sold += 1
                row.revenue += e.value ?? 0
            case .created: row.added += 1
            case .discarded: row.discarded += 1
            default: continue
            }
            table[m] = row
        }
        return starts.compactMap { table[$0] }
    }

    /// Obtained ÷ asked over sold listings that have both prices (the Surface's "realizzo").
    public static func realization(_ catalog: ShopCatalog) -> Decimal? {
        var asked: Decimal = 0
        var got: Decimal = 0
        for l in catalog.snapshot.listings.values {
            guard let p = l.price, let f = l.finalPrice, p > 0 else { continue }
            asked += p
            got += f
        }
        guard asked > 0 else { return nil }
        var ratio = got / asked
        var rounded = Decimal()
        NSDecimalRound(&rounded, &ratio, 3, .plain)
        return rounded
    }

    /// Count and value of active listings per platform.
    public static func platforms(_ catalog: ShopCatalog) -> [(platform: ShopPlatform, listings: Int, value: Decimal)] {
        var table: [ShopPlatform: (Int, Decimal)] = [:]
        for l in activeStockListings(catalog) {
            var row = table[l.platformKind] ?? (0, 0)
            row.0 += 1
            row.1 += l.price ?? 0
            table[l.platformKind] = row
        }
        return table.map { (platform: $0.key, listings: $0.value.0, value: ShopMoney.cents($0.value.1)) }
            .sorted { $0.listings != $1.listings ? $0.listings > $1.listings : $0.platform.rawValue < $1.platform.rawValue }
    }

    /// Items per status (merged excluded; trashed items counted by their trash meaning).
    public static func statusCounts(_ catalog: ShopCatalog) -> [(label: String, count: Int)] {
        var forSale = 0, notListed = 0, missing = 0, sold = 0, discarded = 0, other = 0
        for item in catalog.snapshot.items.values where !item.isMerged {
            if item.isSold { sold += 1; continue }
            if item.isDiscarded { discarded += 1; continue }
            switch item.status {
            case .forSale: forSale += 1
            case .notListed: notListed += 1
            case .missing: missing += 1
            default: other += 1
            }
        }
        var out: [(String, Int)] = [("For sale", forSale), ("Not listed", notListed), ("Missing", missing),
                                    ("Sold, in the trash", sold), ("Thrown away, in the trash", discarded)]
        if other > 0 { out.append(("Other", other)) }
        return out.map { (label: $0.0, count: $0.1) }
    }
}
