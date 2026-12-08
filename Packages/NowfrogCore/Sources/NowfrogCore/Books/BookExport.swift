import Foundation

/// The web app's exports: CSV (16 columns, UTF-8 with BOM) and the ZIP backup
/// (`bookfrog-data.json` + `lists.json` + `covers/<file>`), byte-compatible with its importers.
public enum BookExport {
    public static let csvHeaders = ["Title", "Authors", "ISBN", "Publisher", "Year", "Pages", "Rating", "Status", "Format",
                                    "Category", "Tags", "Genre", "Language", "Series", "Volume", "Notes"]

    public static func csv(_ books: [Book]) -> String {
        func cell(_ v: JSONValue?) -> String {
            // `String(v || '')`: zero, false and missing are empty.
            switch v {
            case .int(0), .bool(false), .null, .none: return ""
            case .double(let d) where d == 0: return ""
            default: return bookText(v)
            }
        }
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let rows = books.map { b -> String in
            let values: [String] = [
                cell(b["title"]), b.authors.joined(separator: "; "), cell(b["isbn"]), cell(b["publisher"]),
                cell(b["publishYear"]), cell(b["pageCount"]), cell(b["rating"]), cell(b["status"]), cell(b["format"]),
                cell(b["category"]), b.tags.joined(separator: "; "), cell(b["genre"]), cell(b["language"]),
                cell(b["series"]), cell(b["seriesVolume"]), cell(b["notes"]),
            ]
            return values.map(quote).joined(separator: ",")
        }
        return "\u{FEFF}" + ([csvHeaders.joined(separator: ",")] + rows).joined(separator: "\n")
    }

    /// `api.php?action=export`'s shape.
    public static func exportJSON(books: [Book], lists: [BookList], date: Date) throws -> Data {
        struct Export: Encodable {
            let version = 1
            let exportDate: String
            let source = "BookFrog"
            let books: [Book]
            let lists: [BookList]
        }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let stamp = ISO8601DateFormatter().string(from: date)
        return try e.encode(Export(exportDate: stamp, books: books, lists: lists))
    }

    public static func zipBackup(books: [Book], lists: [BookList], covers: [String: Data], date: Date) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var entries = [
            StoredZip.Entry(name: "bookfrog-data.json", data: try exportJSON(books: books, lists: lists, date: date)),
            StoredZip.Entry(name: "lists.json", data: try e.encode(lists)),
        ]
        for name in covers.keys.sorted() where !name.contains("/") && !name.isEmpty {
            entries.append(StoredZip.Entry(name: "covers/\(name)", data: covers[name]!))
        }
        return StoredZip.write(entries)
    }

    /// `bookfrog-YYYY-MM-DD.csv` / `bookfrog-backup-YYYY-MM-DD.zip`, the web app's file names.
    public static func fileName(_ prefix: String, _ ext: String, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return "\(prefix)-\(f.string(from: date)).\(ext)"
    }
}

/// Reads backups to restore: the BookBuddy import JSON (`import_bookbuddy.py`), a bare array, or a ZIP backup.
public enum BookImport {
    public struct Backup: Equatable, Sendable {
        public var books: [Book]
        public var lists: [BookList]?
        /// Cover files by name (ZIP only).
        public var covers: [String: Data]
    }

    public static func parse(_ data: Data, now: Date) throws -> Backup {
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        var bookValues: [JSONValue]
        var listValue: JSONValue?
        switch root {
        case .array(let a):
            bookValues = a
        case .object(let o):
            guard case .array(let a) = o["books"] else { throw BookError.invalid("No books in this file.") }
            bookValues = a
            listValue = o["lists"]
        default:
            throw BookError.invalid("Not a BookFrog or BookBuddy backup.")
        }
        var books: [Book] = []
        for case .object(var o) in bookValues {
            if bookText(o["id"]).isEmpty { o["id"] = .string(UUID().uuidString.lowercased()) }
            var b = try Book(raw: o)
            if b.added == nil { b.added = now }
            books.append(b)
        }
        var lists: [BookList]?
        if let listValue, case .array = listValue {
            lists = try JSONDecoder().decode([BookList].self, from: JSONEncoder().encode(listValue))
        }
        return Backup(books: books, lists: lists, covers: [:])
    }

    /// The web app's ZIP import: the first `.json` outside `covers/` that is not `lists.json`, then `lists.json`.
    public static func parseZip(_ zip: Data, inflate: StoredZip.Inflate?, now: Date) throws -> Backup {
        let entries = try StoredZip.read(zip, inflate: inflate)
        guard let dataFile = entries.first(where: {
            $0.name.hasSuffix(".json") && !$0.name.hasPrefix("covers/") && $0.name != "lists.json"
        }) else { throw BookError.invalid("No data file found in the ZIP.") }
        var backup = try parse(dataFile.data, now: now)
        if let listsFile = entries.first(where: { $0.name == "lists.json" }) {
            backup.lists = try JSONDecoder().decode([BookList].self, from: listsFile.data)
        }
        for e in entries where e.name.hasPrefix("covers/") {
            let name = String(e.name.dropFirst("covers/".count))
            if !name.isEmpty, !name.contains("/") { backup.covers[name] = e.data }
        }
        return backup
    }
}
