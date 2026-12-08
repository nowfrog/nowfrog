import Foundation

/// A lookup result ready to fill the editor (Google Books volume or Open Library book).
public struct BookDraft: Equatable, Sendable, Identifiable {
    public var id: String { [title, publisher, year.map(String.init) ?? "", isbn, coverURL].joined(separator: "|") }
    public var title: String
    public var subtitle: String
    public var authors: [String]
    public var publisher: String
    public var year: Int?
    public var pages: Int?
    public var language: String
    public var genre: String
    public var synopsis: String
    public var isbn: String
    public var coverURL: String

    public init(title: String, subtitle: String = "", authors: [String] = [], publisher: String = "", year: Int? = nil,
                pages: Int? = nil, language: String = "", genre: String = "", synopsis: String = "", isbn: String = "",
                coverURL: String = "") {
        self.title = title
        self.subtitle = subtitle
        self.authors = authors
        self.publisher = publisher
        self.year = year
        self.pages = pages
        self.language = language
        self.genre = genre
        self.synopsis = synopsis
        self.isbn = isbn
        self.coverURL = coverURL
    }
}

/// Reads the answers of `lookupISBN` / `lookupTitle` (same shapes on `api.php` and `bridge.php`).
public enum BookLookup {
    public static func parse(_ data: Data) throws -> [BookDraft] {
        guard case .object(let root) = try JSONDecoder().decode(JSONValue.self, from: data) else { return [] }
        if case .array(let items) = root["items"] {
            return items.compactMap { item in
                guard case .object(let o) = item, case .object(let v) = o["volumeInfo"] else { return nil }
                return volume(v)
            }
        }
        if case .object(let b) = root["book"] {
            return [openLibrary(b)]
        }
        return []
    }

    static func volume(_ v: [String: JSONValue]) -> BookDraft {
        var isbn = ""
        if case .array(let ids) = v["industryIdentifiers"] {
            var found: [String: String] = [:]
            for case .object(let i) in ids { found[bookText(i["type"])] = bookText(i["identifier"]) }
            isbn = found["ISBN_13"] ?? found["ISBN_10"] ?? ""
        }
        var cover = ""
        if case .object(let links) = v["imageLinks"] {
            cover = bookText(links["thumbnail"] ?? links["smallThumbnail"])
            if cover.hasPrefix("http:") { cover = "https:" + cover.dropFirst(5) }
        }
        let pages = bookInt(v["pageCount"])
        return BookDraft(title: bookText(v["title"]), subtitle: bookText(v["subtitle"]), authors: bookStrings(v["authors"]),
                         publisher: bookText(v["publisher"]), year: year(bookText(v["publishedDate"])),
                         pages: pages > 0 ? pages : nil, language: bookText(v["language"]),
                         genre: bookStrings(v["categories"]).joined(separator: ", "), synopsis: bookText(v["description"]),
                         isbn: isbn, coverURL: cover)
    }

    static func openLibrary(_ b: [String: JSONValue]) -> BookDraft {
        let pages = bookInt(b["pages"])
        return BookDraft(title: bookText(b["title"]), subtitle: bookText(b["subtitle"]), authors: bookStrings(b["authors"]),
                         publisher: bookStrings(b["publishers"]).joined(separator: ", "), year: year(bookText(b["publish_date"])),
                         pages: pages > 0 ? pages : nil, coverURL: bookText(b["cover"]))
    }

    /// The first run of four digits ("May 1980" → 1980, "2005-08-02" → 2005).
    static func year(_ s: String) -> Int? {
        var run = ""
        for ch in s {
            if ch.isASCII, ch.isNumber {
                run.append(ch)
                if run.count == 4 { return Int(run) }
            } else {
                run = ""
            }
        }
        return nil
    }
}

/// Covers from Open Library, which needs no key (the web app called it straight from the browser).
public enum OpenLibraryCovers {
    public static func isbnURL(_ isbn: String) -> URL? {
        let n = ISBN.normalize(isbn)
        guard !n.isEmpty else { return nil }
        return URL(string: "https://covers.openlibrary.org/b/isbn/\(n)-L.jpg?default=false")
    }

    public static func searchURL(title: String, author: String) -> URL {
        var c = URLComponents(string: "https://openlibrary.org/search.json")!
        let q = [title, author].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "limit", value: "20"),
                        URLQueryItem(name: "fields", value: "cover_i,title")]
        return c.url!
    }

    /// Large cover URLs of the editions found, without duplicates.
    public static func parseSearch(_ data: Data) throws -> [URL] {
        guard case .object(let root) = try JSONDecoder().decode(JSONValue.self, from: data),
              case .array(let docs) = root["docs"] else { return [] }
        var seen = Set<Int>()
        var urls: [URL] = []
        for case .object(let d) in docs {
            let id = bookInt(d["cover_i"])
            guard id > 0, seen.insert(id).inserted,
                  let u = URL(string: "https://covers.openlibrary.org/b/id/\(id)-L.jpg") else { continue }
            urls.append(u)
        }
        return urls
    }

    /// The web app's manual cover hunt: Google Images for "<title> <author> book cover".
    public static func imageSearchURL(title: String, author: String) -> URL {
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "tbm", value: "isch"),
                        URLQueryItem(name: "q", value: "\(title) \(author) book cover".trimmingCharacters(in: .whitespaces))]
        return c.url!
    }
}
