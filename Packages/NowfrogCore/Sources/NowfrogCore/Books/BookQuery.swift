import Foundation

/// The library's filter pills (the web app's five plus Favorites and Wishlist, which it could not edit).
public enum BookFilter: String, CaseIterable, Sendable {
    case all, reading, read, unread, abandoned, favorites, wishlist

    public var label: String {
        switch self {
        case .all: return "All"
        case .reading: return "Reading"
        case .read: return "Read"
        case .unread: return "Unread"
        case .abandoned: return "Abandoned"
        case .favorites: return "Favorites"
        case .wishlist: return "Wishlist"
        }
    }

    func matches(_ b: Book) -> Bool {
        switch self {
        case .all: return true
        case .reading: return b.status == .reading
        case .read: return b.status == .read
        case .unread: return b.status == .notStarted
        case .abandoned: return b.status == .abandoned
        case .favorites: return b.favorite
        case .wishlist: return b.wishlist
        }
    }
}

/// The web app's sort cycle: title → author → year → rating → recent, then the date each book was finished.
public enum BookSort: String, CaseIterable, Sendable {
    case title, author, year, rating, recent, finished

    public var label: String {
        switch self {
        case .title: return "Title"
        case .author: return "Author"
        case .year: return "Year"
        case .rating: return "Rating"
        case .recent: return "Recently Added"
        case .finished: return "Date Read"
        }
    }

    public var next: BookSort {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

public enum BookQuery {
    public static func filter(_ books: [Book], _ filter: BookFilter) -> [Book] {
        books.filter { filter.matches($0) }
    }

    /// Title, subtitle, authors, publisher, series and ISBN; case-, accent- and dash-insensitive.
    public static func search(_ books: [Book], _ query: String) -> [Book] {
        let q = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return books }
        let digits = ISBN.normalize(query)
        let isbnQuery = digits.count >= 3 && digits.count * 2 >= q.filter { !$0.isWhitespace }.count
        return books.filter { b in
            if isbnQuery, ISBN.normalize(b.isbn).contains(digits) { return true }
            let hay = fold(([b.title, b.subtitle, b.publisher, b.series, b.isbn] + b.authors).joined(separator: "\n"))
            return hay.contains(q)
        }
    }

    public static func sort(_ books: [Book], _ sort: BookSort) -> [Book] {
        books.enumerated().sorted { l, r in
            let a = l.element, b = r.element
            switch sort {
            case .title:
                break
            case .author:
                let x = a.firstAuthor, y = b.firstAuthor
                if x.isEmpty != y.isEmpty { return !x.isEmpty }
                let c = compare(x, y)
                if c != .orderedSame { return c == .orderedAscending }
            case .year:
                if a.publishYear != b.publishYear { return a.publishYear > b.publishYear }
            case .rating:
                if a.rating != b.rating { return a.rating > b.rating }
            case .recent:
                let x = a.added ?? .distantPast, y = b.added ?? .distantPast
                if x != y { return x > y }
            case .finished:
                // Latest finished first; books never finished go last.
                let x = a.finishedAt ?? .distantPast, y = b.finishedAt ?? .distantPast
                if x != y { return x > y }
            }
            let c = compare(a.title, b.title)
            if c != .orderedSame { return c == .orderedAscending }
            return l.offset < r.offset
        }.map(\.element)
    }

    public static func results(_ books: [Book], filter f: BookFilter, search q: String, sort s: BookSort) -> [Book] {
        sort(search(filter(books, f), q), s)
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric])
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}

/// The stats bar on top of the library (always on the whole library, like the web app).
public struct LibraryStats: Equatable, Sendable {
    public let total: Int
    public let read: Int
    public let reading: Int
    public let pages: Int

    public init(books: [Book]) {
        total = books.count
        read = books.filter { $0.status == .read }.count
        reading = books.filter { $0.status == .reading }.count
        pages = books.reduce(0) { $0 + $1.pageCount }
    }

    /// "1.2k" above 999, like the web app.
    public var pagesLabel: String {
        guard pages > 999 else { return String(pages) }
        let k = (Double(pages) / 100).rounded() / 10
        return k == k.rounded() ? "\(Int(k))k" : "\(k)k"
    }
}

/// The global search entries for the library.
public enum BookSearch {
    public static func items(_ books: [Book]) -> [SearchItem] {
        books.map { b in
            let body = [b.subtitle, b.series, b.isbn, b.publisher, b.genre, b.synopsis, b.notes]
                .filter { !$0.isEmpty }.joined(separator: "\n")
            return SearchItem(id: "books:\(b.id)", section: .books, title: b.title,
                              subtitle: b.authors.joined(separator: ", "), body: body, date: b.added)
        }
    }
}
