import Foundation

/// The types the editor offers for each category ("T-shirt", "Jeans"…): an item is named by its type, so nobody
/// has to type one. Any other text is accepted as a custom type and offered again for that category, because
/// the items that use it keep it. The Worker mirrors this list in `worker/src/mcp/tools/wardrobe-types.ts`.
public enum WardrobeTypes {
    public static let catalogue: [WardrobeCategory: [String]] = [
        .tops: ["T-shirt", "Long-sleeve", "Shirt", "Polo", "Tank top", "Sweater", "Cardigan", "Hoodie", "Sweatshirt",
                "Turtleneck", "Blouse"],
        .bottoms: ["Jeans", "Trousers", "Chinos", "Shorts", "Joggers", "Skirt", "Leggings"],
        .dresses: ["Dress", "Mini dress", "Midi dress", "Maxi dress", "Shirt dress", "Jumpsuit", "Playsuit"],
        .outerwear: ["Jacket", "Coat", "Blazer", "Puffer", "Raincoat", "Gilet", "Denim jacket", "Leather jacket",
                     "Trench coat", "Parka"],
        .shoes: ["Sneakers", "Boots", "Loafers", "Dress shoes", "Sandals", "Slides", "Espadrilles", "Slippers"],
        .bags: ["Backpack", "Tote", "Shoulder bag", "Crossbody bag", "Belt bag", "Clutch", "Duffel bag"],
        .accessories: ["Belt", "Hat", "Cap", "Beanie", "Scarf", "Gloves", "Watch", "Sunglasses", "Tie", "Wallet",
                       "Jewellery"],
        .activewear: ["Training top", "Running shorts", "Leggings", "Track pants", "Track jacket", "Tracksuit",
                      "Sports bra", "Jersey"],
        .sleepwear: ["Pyjamas", "Pyjama top", "Pyjama bottoms", "Nightshirt", "Nightdress", "Robe", "Lounge pants"],
        .swimwear: ["Swim shorts", "Swim trunks", "Swimsuit", "Bikini", "Rash guard", "Cover-up"],
        .underwear: ["Boxers", "Briefs", "Trunks", "Undershirt", "Socks", "Bra", "Thermals"],
        .other: ["Suit", "Uniform", "Costume", "Umbrella"],
    ]

    /// The built-in types of a category, in the editor's order (none for a category written by hand).
    public static func builtIn(_ category: WardrobeCategory) -> [String] {
        catalogue[category] ?? []
    }

    /// What the type picker lists: the built-in types, then the custom ones items of this category use
    /// (most used first). Each type once, whatever its case.
    public static func options(for category: WardrobeCategory, items: [WardrobeItem]) -> [String] {
        var out = builtIn(category)
        for t in usage(category, items).map(\.type) where !contains(out, t) { out.append(t) }
        return out
    }

    /// The type a new item of this category starts with: the one most used in the category, else the first
    /// built-in one (nil for a category with neither).
    public static func defaultType(for category: WardrobeCategory, items: [WardrobeItem]) -> String? {
        usage(category, items).first?.type ?? builtIn(category).first
    }

    /// The spelling to keep for a typed type: the built-in one, else the one items of the category already use,
    /// else the text itself (trimmed). Nil when empty.
    public static func canonical(_ text: String?, in category: WardrobeCategory, items: [WardrobeItem] = []) -> String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if let known = builtIn(category).first(where: { same($0, t) }) { return known }
        if let used = items.first(where: { $0.category == category && same($0.subcategory ?? "", t) })?.subcategory {
            return used.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    /// The built-in type a free-text name mentions ("Grey hoodie" → "Hoodie"), the longest when several do.
    public static func infer(from name: String, in category: WardrobeCategory) -> String? {
        let words = " " + fold(name) + " "
        return builtIn(category)
            .filter { words.contains(" " + fold($0) + " ") }
            .max { fold($0).count < fold($1).count }
    }

    // MARK: Helpers

    /// The types items of the category use, most used first (ties: built-in order, then alphabetical).
    static func usage(_ category: WardrobeCategory, _ items: [WardrobeItem]) -> [(type: String, count: Int)] {
        var counts: [String: (type: String, count: Int)] = [:]
        for i in items where i.category == category {
            guard let raw = i.subcategory?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            let spelled = builtIn(category).first { same($0, raw) } ?? raw
            let key = spelled.lowercased()
            counts[key] = (counts[key]?.type ?? spelled, (counts[key]?.count ?? 0) + 1)
        }
        let order = builtIn(category).map { $0.lowercased() }
        return counts.values.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            let ia = order.firstIndex(of: a.type.lowercased()) ?? order.count
            let ib = order.firstIndex(of: b.type.lowercased()) ?? order.count
            if ia != ib { return ia < ib }
            return a.type.localizedStandardCompare(b.type) == .orderedAscending
        }
    }

    static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    private static func contains(_ list: [String], _ t: String) -> Bool { list.contains { same($0, t) } }

    /// Lowercased, accents and punctuation gone, single spaces: "T-Shirt!" → "t shirt".
    private static func fold(_ s: String) -> String {
        let plain = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return plain.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }
}

extension WardrobeItem {
    /// What the item is called on screen: its type, else (items from before types were picked) its old name,
    /// else its category.
    public var displayTitle: String {
        WardrobeStore.clean(subcategory) ?? WardrobeStore.clean(name) ?? category.title
    }

    /// The line under the title: brand and colours, when there are any. Never the type again.
    public var displaySubtitle: String? {
        let title = displayTitle
        let colours = colors.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: ", ")
        let parts = [WardrobeStore.clean(brand), WardrobeStore.clean(colours)].compactMap { $0 }
            .filter { !WardrobeTypes.same($0, title) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
