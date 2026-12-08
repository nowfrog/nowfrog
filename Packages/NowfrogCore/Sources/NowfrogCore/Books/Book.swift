import Foundation

/// BookFrog's reading status (`status` in `data/books.json`).
public enum ReadingStatus: String, CaseIterable, Codable, Sendable {
    case notStarted = "not-started"
    case reading
    case read
    case abandoned

    /// The web app's labels.
    public var label: String {
        switch self {
        case .notStarted: return "Unread"
        case .reading: return "Reading"
        case .read: return "Read"
        case .abandoned: return "Abandoned"
        }
    }
}

/// One book exactly as the BookFrog server stores it. Every key is kept, including the BookBuddy legacy fields
/// that the web form used to drop (dossier bug 1): the typed properties read and write the raw object.
public struct Book: Codable, Equatable, Sendable, Identifiable {
    public private(set) var raw: [String: JSONValue]

    public var id: String { bookText(raw["id"]) }

    public init(id: String) {
        raw = ["id": .string(id)]
    }

    public init(raw: [String: JSONValue]) throws {
        guard let idValue = raw["id"], !bookText(idValue).isEmpty else { throw BookError.missingId }
        var r = raw
        r["id"] = .string(bookText(idValue))
        self.raw = r
    }

    public init(from decoder: Decoder) throws {
        try self.init(raw: try [String: JSONValue](from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try raw.encode(to: encoder)
    }

    /// Raw access to any key (legacy fields, `_added`, …). `nil` removes the key. The id cannot be changed.
    public subscript(key: String) -> JSONValue? {
        get { raw[key] }
        set {
            guard key != "id" else { return }
            raw[key] = newValue
        }
    }

    /// A text field, whatever its stored type ("" when missing).
    public func text(_ key: String) -> String { bookText(raw[key]) }

    public mutating func setText(_ key: String, _ value: String) { self[key] = .string(value) }

    // MARK: Typed fields

    public var title: String { get { text("title") } set { setText("title", newValue) } }
    public var subtitle: String { get { text("subtitle") } set { setText("subtitle", newValue) } }
    public var isbn: String { get { text("isbn") } set { setText("isbn", newValue) } }
    public var publisher: String { get { text("publisher") } set { setText("publisher", newValue) } }
    public var language: String { get { text("language") } set { setText("language", newValue) } }
    public var format: String { get { text("format") } set { setText("format", newValue) } }
    public var category: String { get { text("category") } set { setText("category", newValue) } }
    public var genre: String { get { text("genre") } set { setText("genre", newValue) } }
    public var series: String { get { text("series") } set { setText("series", newValue) } }
    public var synopsis: String { get { text("synopsis") } set { setText("synopsis", newValue) } }
    public var notes: String { get { text("notes") } set { setText("notes", newValue) } }
    /// File name in `/bookfrog/covers/`; wins over `coverUrl`.
    public var cover: String { get { text("cover") } set { setText("cover", newValue) } }
    /// External cover link, used when `cover` is empty.
    public var coverUrl: String { get { text("coverUrl") } set { setText("coverUrl", newValue) } }

    public var authors: [String] {
        get { bookStrings(raw["authors"]) }
        set { raw["authors"] = .array(newValue.map { .string($0) }) }
    }

    public var tags: [String] {
        get { bookStrings(raw["tags"]) }
        set { raw["tags"] = .array(newValue.map { .string($0) }) }
    }

    /// 0 = unknown.
    public var publishYear: Int { get { bookInt(raw["publishYear"]) } set { raw["publishYear"] = .int(Int64(max(0, newValue))) } }
    /// 0 = unknown.
    public var pageCount: Int { get { bookInt(raw["pageCount"]) } set { raw["pageCount"] = .int(Int64(max(0, newValue))) } }
    /// 0 = unrated, otherwise 1…5.
    public var rating: Int {
        get { min(5, max(0, bookInt(raw["rating"]))) }
        set { raw["rating"] = .int(Int64(min(5, max(0, newValue)))) }
    }
    /// The page reached (BookBuddy's field, now used for reading progress).
    public var lastReadingPage: Int {
        get { bookInt(raw["lastReadingPage"]) }
        set { raw["lastReadingPage"] = .int(Int64(max(0, newValue))) }
    }

    public var seriesVolume: Double {
        get { bookDouble(raw["seriesVolume"]) ?? 0 }
        set {
            if newValue.isFinite, newValue == newValue.rounded(), abs(newValue) < 1e15 {
                raw["seriesVolume"] = .int(Int64(newValue))
            } else {
                raw["seriesVolume"] = .double(newValue.isFinite ? newValue : 0)
            }
        }
    }

    public var status: ReadingStatus {
        get { ReadingStatus(rawValue: text("status")) ?? .notStarted }
        set { setText("status", newValue.rawValue) }
    }

    public var favorite: Bool { get { bookBool(raw["favorite"]) } set { raw["favorite"] = .bool(newValue) } }
    public var wishlist: Bool { get { bookBool(raw["wishlist"]) } set { raw["wishlist"] = .bool(newValue) } }

    /// `_added`: creation time in epoch milliseconds (missing on BookBuddy imports).
    public var added: Date? { get { bookDate(raw["_added"]) } set { setDate("_added", newValue) } }
    /// When reading started / ended (added by the nowfrog bridge, epoch ms).
    public var startedAt: Date? { get { bookDate(raw["startedAt"]) } set { setDate("startedAt", newValue) } }
    public var finishedAt: Date? { get { bookDate(raw["finishedAt"]) } set { setDate("finishedAt", newValue) } }
    /// Stamped by the server on every write through the bridge.
    public var updatedAt: Date? { bookDate(raw["updatedAt"]) }

    private mutating func setDate(_ key: String, _ date: Date?) {
        raw[key] = date.map { .int(Int64(($0.timeIntervalSince1970 * 1000).rounded())) }
    }

    /// 0…1 when the page count is known.
    public var progress: Double? {
        guard pageCount > 0 else { return nil }
        return min(1, Double(lastReadingPage) / Double(pageCount))
    }

    public var firstAuthor: String { authors.first ?? "" }

    // MARK: Patches

    /// The keys whose values differ from `old` (removed keys map to `.null`); never the id.
    public func diff(from old: Book) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        for (key, value) in raw where key != "id" && old.raw[key] != value { fields[key] = value }
        for key in old.raw.keys where key != "id" && raw[key] == nil { fields[key] = .null }
        return fields
    }

    /// Sets each field; `.null` removes the key (the server does the same).
    public func applying(_ fields: [String: JSONValue]) -> Book {
        var b = self
        for (key, value) in fields where key != "id" {
            b.raw[key] = value == .null ? nil : value
        }
        return b
    }

    /// The web app's lookup fill: overwrites the bibliographic fields, keeps the ISBN when one is set.
    public mutating func fill(from d: BookDraft) {
        title = d.title
        subtitle = d.subtitle
        authors = d.authors
        publisher = d.publisher
        publishYear = d.year ?? 0
        pageCount = d.pages ?? 0
        if !d.language.isEmpty { language = d.language }
        if !d.genre.isEmpty { genre = d.genre }
        if !d.synopsis.isEmpty { synopsis = d.synopsis }
        if isbn.trimmingCharacters(in: .whitespaces).isEmpty, !d.isbn.isEmpty { isbn = d.isbn }
        if !d.coverURL.isEmpty { coverUrl = d.coverURL }
    }

    /// The BookBuddy legacy text fields the detail and editor show (key, label).
    public static let extraTextFields: [(key: String, label: String)] = [
        ("location", "Location"), ("edition", "Edition"), ("originalTitle", "Original Title"),
        ("originalLanguage", "Original Language"), ("translator", "Translator"), ("illustrator", "Illustrator"),
        ("condition", "Condition"), ("purchasePrice", "Purchase Price"), ("purchaseCurrency", "Currency"),
        ("loanedTo", "Loaned To"), ("borrowedFrom", "Borrowed From"), ("ddc", "DDC"), ("lcc", "LCC"), ("oclc", "OCLC"),
    ]

    public static let formats = ["", "Hardcover", "Paperback", "eBook", "Audiobook"]
}

public enum BookError: Error, Equatable, LocalizedError {
    case missingId
    case notFound
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .missingId: return "A book without an id."
        case .notFound: return "That book or list no longer exists."
        case .invalid(let why): return why
        }
    }
}

/// A list (`data/lists.json`): an ordered set of book ids.
public struct BookList: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var bookIds: [String]
    /// Epoch milliseconds (a float on imported lists).
    public var created: Double

    public init(id: String, name: String, bookIds: [String], created: Double) {
        self.id = id
        self.name = name
        self.bookIds = bookIds
        self.created = created
    }

    private enum Keys: String, CodingKey { case id, name, bookIds, created }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let raw = try c.decode(JSONValue.self, forKey: .id)
        id = bookText(raw)
        guard !id.isEmpty else { throw BookError.missingId }
        name = bookText(try c.decodeIfPresent(JSONValue.self, forKey: .name))
        bookIds = bookStrings(try c.decodeIfPresent(JSONValue.self, forKey: .bookIds))
        created = bookDouble(try c.decodeIfPresent(JSONValue.self, forKey: .created)) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(bookIds, forKey: .bookIds)
        if created == created.rounded(), abs(created) < 1e15 {
            try c.encode(Int64(created), forKey: .created)
        } else {
            try c.encode(created, forKey: .created)
        }
    }
}

/// The library as the app shows it.
public struct BookLibrary: Codable, Equatable, Sendable {
    public var books: [Book]
    public var lists: [BookList]

    public init(books: [Book] = [], lists: [BookList] = []) {
        self.books = books
        self.lists = lists
    }

    public func book(_ id: String) -> Book? { books.first { $0.id == id } }

    /// The books of a list in list order (ids with no book are skipped).
    public func books(in list: BookList) -> [Book] {
        let byId = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return list.bookIds.compactMap { byId[$0] }
    }

    public func lists(containing bookId: String) -> [BookList] {
        lists.filter { $0.bookIds.contains(bookId) }
    }
}

public enum ISBN {
    /// Digits and a final X only.
    public static func normalize(_ s: String) -> String {
        String(s.uppercased().filter { $0.isASCII && ($0.isNumber || $0 == "X") })
    }

    public static func isValid(_ s: String) -> Bool {
        let n = Array(normalize(s))
        if n.count == 13 {
            guard n.allSatisfy(\.isNumber) else { return false }
            let sum = n.enumerated().reduce(0) { acc, p in acc + Int(String(p.element))! * (p.offset % 2 == 0 ? 1 : 3) }
            return sum % 10 == 0
        }
        if n.count == 10 {
            var sum = 0
            for (i, ch) in n.enumerated() {
                let v: Int
                if ch == "X" {
                    guard i == 9 else { return false }
                    v = 10
                } else {
                    v = Int(String(ch))!
                }
                sum += v * (10 - i)
            }
            return sum % 11 == 0
        }
        return false
    }
}

// MARK: Tolerant readers (free functions: no extension on JSONValue that another section could duplicate)

func bookText(_ v: JSONValue?) -> String {
    switch v {
    case .string(let s): return s
    case .int(let i): return String(i)
    case .double(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
    case .bool(let b): return b ? "true" : "false"
    default: return ""
    }
}

func bookDouble(_ v: JSONValue?) -> Double? {
    switch v {
    case .int(let i): return Double(i)
    case .double(let d): return d.isFinite ? d : nil
    case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
    case .bool(let b): return b ? 1 : 0
    default: return nil
    }
}

func bookInt(_ v: JSONValue?) -> Int {
    guard let d = bookDouble(v), d.isFinite, abs(d) < 1e15 else { return 0 }
    return Int(d.rounded(.down))
}

func bookBool(_ v: JSONValue?) -> Bool {
    switch v {
    case .bool(let b): return b
    case .int(let i): return i != 0
    case .double(let d): return d != 0
    case .string(let s): return ["true", "1", "yes"].contains(s.lowercased())
    default: return false
    }
}

func bookStrings(_ v: JSONValue?) -> [String] {
    switch v {
    case .array(let a): return a.map { bookText($0) }.filter { !$0.isEmpty }
    case .string(let s): return s.isEmpty ? [] : [s]
    default: return []
    }
}

func bookDate(_ v: JSONValue?) -> Date? {
    guard let ms = bookDouble(v), ms > 0 else { return nil }
    return Date(timeIntervalSince1970: ms.rounded(.down) / 1000)
}
