import Foundation

// MARK: Colours

public struct WardrobeColor: Equatable, Hashable, Sendable, Identifiable {
    public let name: String
    /// "#RRGGBB"
    public let hex: String
    public var id: String { name }

    var rgb: (r: Double, g: Double, b: Double) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return (Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF))
    }
}

/// A pixel of a cut-out photo (0…255 per channel).
public struct WardrobePixel: Equatable, Sendable {
    public var r: UInt8, g: UInt8, b: UInt8, a: UInt8
    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }
}

/// The colours items are tagged with, and the guess made from a cut-out photo.
public enum WardrobePalette {
    public static let colors: [WardrobeColor] = [
        WardrobeColor(name: "black", hex: "#161616"),
        WardrobeColor(name: "white", hex: "#F5F5F5"),
        WardrobeColor(name: "grey", hex: "#8C8C8C"),
        WardrobeColor(name: "navy", hex: "#1E2855"),
        WardrobeColor(name: "blue", hex: "#3264C8"),
        WardrobeColor(name: "light blue", hex: "#96BEE6"),
        WardrobeColor(name: "green", hex: "#32823C"),
        WardrobeColor(name: "olive", hex: "#6E6E32"),
        WardrobeColor(name: "yellow", hex: "#F0D232"),
        WardrobeColor(name: "orange", hex: "#F08228"),
        WardrobeColor(name: "red", hex: "#C82323"),
        WardrobeColor(name: "burgundy", hex: "#6E1928"),
        WardrobeColor(name: "pink", hex: "#F096B4"),
        WardrobeColor(name: "purple", hex: "#783C96"),
        WardrobeColor(name: "brown", hex: "#6E4628"),
        WardrobeColor(name: "beige", hex: "#D7C3A0"),
    ]

    public static func color(named name: String) -> WardrobeColor? {
        colors.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The palette colour closest to the given one ("redmean" weighted distance, close to how eyes see it).
    public static func nearest(r: Double, g: Double, b: Double) -> String {
        var best = colors[0]
        var bestDistance = Double.infinity
        for c in colors {
            let t = c.rgb
            let rm = (r + t.r) / 2
            let dr = r - t.r, dg = g - t.g, db = b - t.b
            let d = (2 + rm / 256) * dr * dr + 4 * dg * dg + (2 + (255 - rm) / 256) * db * db
            if d < bestDistance {
                bestDistance = d
                best = c
            }
        }
        return best.name
    }

    /// The main colour of the opaque pixels, plus a second one when it covers at least a quarter of them.
    public static func dominant(_ pixels: [WardrobePixel]) -> [String] {
        var counts: [String: Int] = [:]
        var total = 0
        for p in pixels where p.a >= 128 {
            counts[nearest(r: Double(p.r), g: Double(p.g), b: Double(p.b)), default: 0] += 1
            total += 1
        }
        guard total > 0 else { return [] }
        let ranked = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        var out = [ranked[0].key]
        if ranked.count > 1, ranked[1].value * 4 >= total { out.append(ranked[1].key) }
        return out
    }
}

// MARK: Statistics

/// How much an item has been worn: distinct days.
public struct WardrobeUsage: Equatable, Sendable {
    public var count: Int
    public var firstWorn: EventDay
    public var lastWorn: EventDay
}

public struct WardrobeItemCount: Equatable, Sendable {
    public let item: WardrobeItem
    public let count: Int
}

public struct WardrobeItemCost: Equatable, Sendable {
    public let item: WardrobeItem
    public let costPerWear: Decimal
}

public struct WardrobeCategoryCount: Equatable, Sendable {
    public let category: WardrobeCategory
    public let count: Int
}

public struct WardrobeColorCount: Equatable, Sendable {
    public let color: String
    public let count: Int
}

public struct WardrobeMonth: Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let outfits: Int
}

public struct WardrobeSummary: Equatable, Sendable {
    /// Items in the closet (not archived).
    public var itemCount: Int
    public var archivedCount: Int
    /// What the closet cost, per currency.
    public var totalValue: [String: Decimal]
    public var outfitDaysThisMonth: Int
    public var outfitsThisYear: Int
    /// Consecutive days with an outfit logged, ending today (or yesterday when today is not logged yet).
    public var currentStreak: Int
    public var bestStreak: Int
    public var neverWorn: [WardrobeItem]
    /// Worn before, but not in the last 90 days.
    public var notWornLately: [WardrobeItem]
    public var mostWorn: [WardrobeItemCount]
    /// Lowest cost per wear first.
    public var bestValue: [WardrobeItemCost]
    public var byCategory: [WardrobeCategoryCount]
    public var byColor: [WardrobeColorCount]
    public var laundry: [LaundryState: Int]
    /// The last 12 months, oldest first.
    public var monthly: [WardrobeMonth]
}

public enum WardrobeSort: String, CaseIterable, Sendable, Identifiable {
    case recent, name, mostWorn, leastWorn, lastWorn, price
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .recent: return "Recently Added"
        case .name: return "Name"
        case .mostWorn: return "Most Worn"
        case .leastWorn: return "Least Worn"
        case .lastWorn: return "Last Worn"
        case .price: return "Price"
        }
    }
}

public struct WardrobeFilter: Equatable, Sendable {
    public var text = ""
    public var category: WardrobeCategory?
    public var color: String?
    /// Items for this season (items without seasons fit every season).
    public var season: Season?
    public var laundry: LaundryState?
    public var favoritesOnly = false
    public var includeArchived = false
    public var sort: WardrobeSort = .recent

    public init() {}
}

public enum WardrobeStats {
    public static let notWornLatelyDays = 90

    /// Distinct days each item was worn.
    public static func usage(_ wears: [WardrobeWear]) -> [UUID: WardrobeUsage] {
        var days: [UUID: Set<EventDay>] = [:]
        for w in wears {
            for id in w.itemIds { days[id, default: []].insert(w.day) }
        }
        return days.mapValues { set in
            WardrobeUsage(count: set.count, firstWorn: set.min()!, lastWorn: set.max()!)
        }
    }

    /// Price divided by the days worn (the full price before the first wear), to the cent.
    public static func costPerWear(_ item: WardrobeItem, usage: [UUID: WardrobeUsage]) -> Decimal? {
        guard let price = item.price else { return nil }
        let count = max(usage[item.id]?.count ?? 0, 1)
        var value = price / Decimal(count)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return rounded
    }

    public static func byDay(_ wears: [WardrobeWear]) -> [EventDay: [WardrobeWear]] {
        Dictionary(grouping: wears, by: \.day).mapValues { $0.sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) } }
    }

    public static func summary(items: [WardrobeItem], wears: [WardrobeWear], today: EventDay) -> WardrobeSummary {
        let active = items.filter { !$0.archived }
        let use = usage(wears)
        var value: [String: Decimal] = [:]
        for i in active { if let p = i.price { value[i.currency, default: 0] += p } }

        let days = Set(wears.map(\.day))
        let thisMonth = days.filter { $0.year == today.year && $0.month == today.month }.count
        let thisYear = wears.filter { $0.day.year == today.year }.count

        var streakDay = days.contains(today) ? today : today.adding(days: -1)
        var current = 0
        while days.contains(streakDay) {
            current += 1
            streakDay = streakDay.adding(days: -1)
        }
        var best = 0, run = 0
        var previous: EventDay?
        for d in days.sorted() {
            run = (previous.map { $0.adding(days: 1) == d } ?? false) ? run + 1 : 1
            best = max(best, run)
            previous = d
        }

        let byName: (WardrobeItem, WardrobeItem) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let never = active.filter { use[$0.id] == nil }.sorted(by: byName)
        let cutoff = today.adding(days: -notWornLatelyDays)
        let lately = active.filter { use[$0.id].map { $0.lastWorn < cutoff } ?? false }
            .sorted { use[$0.id]!.lastWorn < use[$1.id]!.lastWorn }
        let most = active.compactMap { i in use[i.id].map { WardrobeItemCount(item: i, count: $0.count) } }
            .sorted { $0.count != $1.count ? $0.count > $1.count : byName($0.item, $1.item) }
        let value2 = active.filter { use[$0.id] != nil }
            .compactMap { i in costPerWear(i, usage: use).map { WardrobeItemCost(item: i, costPerWear: $0) } }
            .sorted { $0.costPerWear != $1.costPerWear ? $0.costPerWear < $1.costPerWear : byName($0.item, $1.item) }

        var categories: [WardrobeCategory: Int] = [:]
        var colors: [String: Int] = [:]
        var laundry: [LaundryState: Int] = [:]
        for i in active {
            categories[i.category, default: 0] += 1
            for c in Set(i.colors) { colors[c, default: 0] += 1 }
            laundry[i.laundry, default: 0] += 1
        }
        let byCategory = categories.map { WardrobeCategoryCount(category: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : ($0.category.order, $0.category.rawValue) < ($1.category.order, $1.category.rawValue) }
        let byColor = colors.map { WardrobeColorCount(color: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.color < $1.color }

        var perMonth: [Int: Int] = [:]
        for w in wears { perMonth[w.day.year * 12 + w.day.month - 1, default: 0] += 1 }
        let last = today.year * 12 + today.month - 1
        let monthly = (last - 11...last).map { key in
            WardrobeMonth(year: key / 12, month: key % 12 + 1, outfits: perMonth[key] ?? 0)
        }

        return WardrobeSummary(
            itemCount: active.count, archivedCount: items.count - active.count, totalValue: value,
            outfitDaysThisMonth: thisMonth, outfitsThisYear: thisYear, currentStreak: current, bestStreak: best,
            neverWorn: never, notWornLately: lately, mostWorn: Array(most.prefix(10)), bestValue: Array(value2.prefix(10)),
            byCategory: byCategory, byColor: byColor, laundry: laundry, monthly: monthly)
    }

    public static func filter(_ items: [WardrobeItem], _ f: WardrobeFilter, usage: [UUID: WardrobeUsage]) -> [WardrobeItem] {
        let terms = SearchIndex.words(SearchIndex.fold(f.text)).map(String.init)
        let kept = items.filter { i in
            if !f.includeArchived && i.archived { return false }
            if let c = f.category, i.category != c { return false }
            if let c = f.color, !i.colors.contains(where: { $0.caseInsensitiveCompare(c) == .orderedSame }) { return false }
            if let s = f.season, !i.seasons.isEmpty, !i.seasons.contains(s) { return false }
            if let l = f.laundry, i.laundry != l { return false }
            if f.favoritesOnly && !i.favorite { return false }
            if !terms.isEmpty {
                let text = SearchIndex.fold(searchText(i))
                if !terms.allSatisfy({ text.contains($0) }) { return false }
            }
            return true
        }
        let byName: (WardrobeItem, WardrobeItem) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let recent: (WardrobeItem, WardrobeItem) -> Bool = {
            ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString)
        }
        switch f.sort {
        case .recent:
            return kept.sorted(by: recent)
        case .name:
            return kept.sorted(by: byName)
        case .mostWorn, .leastWorn:
            let most = f.sort == .mostWorn
            return kept.sorted {
                let a = usage[$0.id]?.count ?? 0, b = usage[$1.id]?.count ?? 0
                if a != b { return most ? a > b : a < b }
                return byName($0, $1)
            }
        case .lastWorn:
            return kept.sorted {
                let a = usage[$0.id]?.lastWorn, b = usage[$1.id]?.lastWorn
                if a != b {
                    guard let a else { return false }
                    guard let b else { return true }
                    return a > b
                }
                return byName($0, $1)
            }
        case .price:
            return kept.sorted {
                let a = $0.price, b = $1.price
                if a != b {
                    guard let a else { return false }
                    guard let b else { return true }
                    return a > b
                }
                return byName($0, $1)
            }
        }
    }

    static func searchText(_ i: WardrobeItem) -> String {
        ([i.name, i.category.title, i.subcategory ?? "", i.brand ?? "", i.size ?? "", i.store ?? "", i.notes]
            + i.colors + i.tags).joined(separator: " ")
    }
}

// MARK: Looks

/// Puts items on a look's canvas the way an outfit is laid flat: tops above bottoms above shoes, bags and
/// accessories on the side.
public enum LookLayout {
    private struct Slot {
        let x: Double, y: Double, scale: Double, layer: Int
    }

    private static func slot(_ c: WardrobeCategory) -> Slot {
        switch c {
        case .outerwear: return Slot(x: 0.34, y: 0.30, scale: 0.46, layer: 3)
        case .tops, .activewear, .sleepwear, .swimwear, .underwear: return Slot(x: 0.48, y: 0.27, scale: 0.42, layer: 2)
        case .dresses: return Slot(x: 0.45, y: 0.42, scale: 0.55, layer: 2)
        case .bottoms: return Slot(x: 0.45, y: 0.62, scale: 0.42, layer: 1)
        case .shoes: return Slot(x: 0.45, y: 0.88, scale: 0.30, layer: 0)
        case .bags: return Slot(x: 0.82, y: 0.58, scale: 0.28, layer: 4)
        default: return Slot(x: 0.82, y: 0.22, scale: 0.22, layer: 4)
        }
    }

    public static func arrange(_ items: [WardrobeItem]) -> [LookPiece] {
        var used: [Int: Int] = [:]
        var pieces: [LookPiece] = []
        // Same slot, several items: each one shifted a little, the later ones on top.
        for item in items.sorted(by: { slot($0.category).layer < slot($1.category).layer }) {
            let s = slot(item.category)
            let key = Int(s.x * 100) * 1000 + Int(s.y * 100)
            let k = used[key, default: 0]
            used[key] = k + 1
            let side = s.x > 0.7
            pieces.append(LookPiece(itemId: item.id,
                                    x: s.x + (side ? 0 : Double(k) * 0.08),
                                    y: s.y + Double(k) * (side ? 0.2 : 0.04),
                                    scale: s.scale, z: s.layer * 10 + k).clamped())
        }
        return pieces
    }
}

// MARK: Search

public enum WardrobeSearch {
    public static func items(_ snapshot: WardrobeSnapshot) -> [SearchItem] {
        var out: [SearchItem] = []
        for i in snapshot.items {
            let subtitle = [i.category.title, i.brand ?? "", i.colors.joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            let body = [i.subcategory ?? "", i.size ?? "", i.store ?? "", i.notes, i.tags.joined(separator: " ")]
                .filter { !$0.isEmpty }.joined(separator: " ")
            out.append(SearchItem(id: "wardrobe:item:\(i.id.uuidString)", section: .wardrobe, title: i.name,
                                  subtitle: subtitle, body: body, date: i.createdAt))
        }
        let names = Dictionary(snapshot.items.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for l in snapshot.looks {
            let parts = l.itemIds.compactMap { names[$0] }
            out.append(SearchItem(id: "wardrobe:look:\(l.id.uuidString)", section: .wardrobe,
                                  title: l.name.isEmpty ? "Look" : l.name,
                                  subtitle: (["Look"] + [parts.joined(separator: ", ")].filter { !$0.isEmpty }).joined(separator: " · "),
                                  body: ([l.notes] + l.tags).filter { !$0.isEmpty }.joined(separator: " "),
                                  date: l.createdAt))
        }
        return out
    }
}
