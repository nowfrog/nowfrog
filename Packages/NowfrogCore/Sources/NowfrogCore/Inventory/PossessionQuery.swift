import Foundation

/// One row of the Inventory: an object of its own or a physical book (read-only here, it lives in Books).
public struct PossessionEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case item(PossessionItem)
        case book(Book)
    }

    public static let booksCategoryID = "books"

    public let id: String
    public let kind: Kind
    public let name: String
    public let subtitle: String
    /// A category id, or `booksCategoryID` for books.
    public let categoryId: String
    public let placeId: UUID?
    /// The whole item's worth (one piece's times the quantity).
    public let worth: PossessionWorth?
    /// How many objects the row stands for: an item's quantity, 1 for a book.
    public let pieces: Int
    /// Purchase day (or when it was added).
    public let date: Date?
    public let included: Bool
    /// Lower-cased, accent-folded text the search looks in.
    let haystack: String

    public var item: PossessionItem? {
        if case .item(let i) = kind { return i }
        return nil
    }

    public var book: Book? {
        if case .book(let b) = kind { return b }
        return nil
    }
}

public struct PossessionGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String?
    public let entries: [PossessionEntry]
    public let totals: PossessionTotals
}

public enum PossessionSort: String, CaseIterable, Sendable, Identifiable {
    case value, date, name

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .value: return "Value"
        case .date: return "Date"
        case .name: return "Name"
        }
    }
}

public enum PossessionGrouping: String, CaseIterable, Sendable, Identifiable {
    case category, place, none

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .category: return "Category"
        case .place: return "Place"
        case .none: return "None"
        }
    }
}

public struct PossessionFilter: Equatable, Sendable {
    /// A category id (or `PossessionEntry.booksCategoryID`); nil: all.
    public var category: String?
    /// A place: the items in it and in the places inside it. nil: anywhere.
    public var place: UUID?
    /// Only the objects with no place.
    public var unplaced = false
    public var search = ""
    public var sort: PossessionSort = .value
    public var grouping: PossessionGrouping = .category

    public init(category: String? = nil, place: UUID? = nil, unplaced: Bool = false, search: String = "",
                sort: PossessionSort = .value, grouping: PossessionGrouping = .category) {
        self.category = category
        self.place = place
        self.unplaced = unplaced
        self.search = search
        self.sort = sort
        self.grouping = grouping
    }
}

public enum PossessionQuery {
    /// Every row: the items, then the physical books.
    public static func entries(_ file: PossessionFile, books: [Book], today: EventDay, calendar: Calendar) -> [PossessionEntry] {
        var out: [PossessionEntry] = []
        for i in file.items {
            let category = file.category(i.category)
            let place = file.path(of: i.placeId)
            let subtitle = [[i.brand, i.model].compactMap { $0 }.joined(separator: " "), place]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            let text = [i.name, i.brand ?? "", i.model ?? "", i.notes, i.serial ?? "", i.barcode ?? "", i.store ?? "", category.name, place]
            out.append(PossessionEntry(id: "item:\(i.id.uuidString)", kind: .item(i), name: i.name, subtitle: subtitle,
                                       categoryId: category.id, placeId: file.place(i.placeId)?.id,
                                       worth: PossessionValuation.worth(i, category: category, today: today, calendar: calendar),
                                       pieces: i.quantity, date: i.purchaseDate?.start(in: calendar) ?? i.createdAt,
                                       included: i.includeInNetWorth, haystack: fold(text.joined(separator: " "))))
        }
        for b in books {
            let placeId = file.place(file.bookPlaces[b.id])?.id
            let place = file.path(of: placeId)
            let subtitle = [b.authors.joined(separator: ", "), place].filter { !$0.isEmpty }.joined(separator: " · ")
            let text = [b.title, b.subtitle, b.authors.joined(separator: " "), b.publisher, b.isbn, "books", place]
            out.append(PossessionEntry(id: "book:\(b.id)", kind: .book(b), name: b.title.isEmpty ? "Untitled" : b.title,
                                       subtitle: subtitle, categoryId: PossessionEntry.booksCategoryID, placeId: placeId,
                                       worth: PossessionValuation.worth(b, in: file), pieces: 1, date: b.added,
                                       included: !file.excludedBooks.contains(b.id), haystack: fold(text.joined(separator: " "))))
        }
        return out
    }

    public static func filter(_ entries: [PossessionEntry], _ f: PossessionFilter, in file: PossessionFile) -> [PossessionEntry] {
        let words = fold(f.search).split(separator: " ").map(String.init)
        let places = f.place.map { file.subtree(of: $0) }
        let kept = entries.filter { e in
            if let c = f.category, e.categoryId != c { return false }
            if f.unplaced, e.placeId != nil { return false }
            if let places, !(e.placeId.map(places.contains) ?? false) { return false }
            return words.allSatisfy { e.haystack.contains($0) }
        }
        return sorted(kept, by: f.sort)
    }

    public static func sorted(_ entries: [PossessionEntry], by sort: PossessionSort) -> [PossessionEntry] {
        entries.sorted { a, b in
            switch sort {
            case .value:
                let va = a.worth?.amount ?? -1, vb = b.worth?.amount ?? -1
                if va != vb { return va > vb }
            case .date:
                let da = a.date ?? .distantPast, db = b.date ?? .distantPast
                if da != db { return da > db }
            case .name:
                break
            }
            let n = a.name.localizedCaseInsensitiveCompare(b.name)
            return n != .orderedSame ? n == .orderedAscending : a.id < b.id
        }
    }

    /// Groups in Andrea's order (categories, then Books; places depth-first, then "No place"); empty groups dropped.
    public static func groups(_ entries: [PossessionEntry], by grouping: PossessionGrouping, in file: PossessionFile) -> [PossessionGroup] {
        func group(_ id: String, _ title: String, _ symbol: String?, _ list: [PossessionEntry]) -> PossessionGroup? {
            guard !list.isEmpty else { return nil }
            var t = PossessionTotals()
            for e in list { t.add(e.worth, pieces: e.pieces) }
            return PossessionGroup(id: id, title: title, symbol: symbol, entries: list, totals: t)
        }
        switch grouping {
        case .none:
            return [group("all", "All", nil, entries)].compactMap { $0 }
        case .category:
            let by = Dictionary(grouping: entries, by: \.categoryId)
            var out = file.categories.compactMap { c in group("category:\(c.id)", c.name, c.symbol, by[c.id] ?? []) }
            if let books = group("category:\(PossessionEntry.booksCategoryID)", "Books", "books.vertical",
                                 by[PossessionEntry.booksCategoryID] ?? []) {
                out.append(books)
            }
            return out
        case .place:
            let by = Dictionary(grouping: entries, by: { $0.placeId })
            var out = file.placeTree().compactMap { p in
                group("place:\(p.place.id.uuidString)", file.path(of: p.place.id), "mappin.and.ellipse", by[p.place.id] ?? [])
            }
            if let none = group("place:none", "No Place", "questionmark.circle", by[nil] ?? []) { out.append(none) }
            return out
        }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }
}
