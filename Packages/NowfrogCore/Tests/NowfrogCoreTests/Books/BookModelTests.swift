import XCTest
@testable import NowfrogCore

/// Synthetic books shaped like the BookFrog server's `data/books.json` (no real data).
enum BookFixtures {
    static let importedJSON = """
    {"id":"BA4ECEAC-0000-4F55-BD86-7C3D4CD0AD73","title":"Answer","subtitle":"","authors":["Fredric Brown"],
     "isbn":"","publisher":"","publishYear":0,"pageCount":0,"language":"English","status":"read","format":"",
     "category":"","rating":4,"tags":["Physical"],"genre":"Science Fiction","series":"","seriesVolume":0,
     "synopsis":"","notes":"","coverUrl":"","cover":"cover_41.jpg","favorite":false,"wishlist":false,
     "location":"Shelf 2","edition":"","originalTitle":"","loanedTo":"","lastReadingPage":12}
    """

    static func book(_ id: String, _ title: String, authors: [String] = [], status: ReadingStatus = .notStarted,
                     pages: Int = 0, year: Int = 0, rating: Int = 0, added: Int64? = nil) -> Book {
        var b = Book(id: id)
        b.title = title
        b.authors = authors
        b.status = status
        b.pageCount = pages
        b.publishYear = year
        b.rating = rating
        if let added { b["_added"] = .int(added) }
        return b
    }
}

final class BookModelTests: XCTestCase {
    func testDecodesServerBookAndKeepsUnknownFields() throws {
        let book = try JSONDecoder().decode(Book.self, from: Data(BookFixtures.importedJSON.utf8))
        XCTAssertEqual(book.id, "BA4ECEAC-0000-4F55-BD86-7C3D4CD0AD73")
        XCTAssertEqual(book.title, "Answer")
        XCTAssertEqual(book.authors, ["Fredric Brown"])
        XCTAssertEqual(book.status, .read)
        XCTAssertEqual(book.rating, 4)
        XCTAssertEqual(book.tags, ["Physical"])
        XCTAssertEqual(book.cover, "cover_41.jpg")
        XCTAssertEqual(book.text("location"), "Shelf 2")
        XCTAssertEqual(book.lastReadingPage, 12)
        XCTAssertNil(book.added)

        // Round trip keeps every key, including the legacy ones the web form used to drop.
        let again = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(book))
        XCTAssertEqual(again["location"], .string("Shelf 2"))
        XCTAssertEqual(again["loanedTo"], .string(""))
        XCTAssertEqual(again.count, book.raw.count)
    }

    func testTolerantValues() throws {
        let json = """
        {"id":"x","title":7,"authors":"Solo Author","publishYear":"1999","pageCount":312.0,"rating":3.7,
         "status":"weird","seriesVolume":2.5,"favorite":1,"_added":1781361945375.3171}
        """
        let b = try JSONDecoder().decode(Book.self, from: Data(json.utf8))
        XCTAssertEqual(b.title, "7")
        XCTAssertEqual(b.authors, ["Solo Author"])
        XCTAssertEqual(b.publishYear, 1999)
        XCTAssertEqual(b.pageCount, 312)
        XCTAssertEqual(b.rating, 3)
        XCTAssertEqual(b.status, .notStarted)
        XCTAssertEqual(b.seriesVolume, 2.5)
        XCTAssertTrue(b.favorite)
        XCTAssertEqual(b.added.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }, 1781361945375)
    }

    func testRejectsBookWithoutId() {
        XCTAssertThrowsError(try JSONDecoder().decode(Book.self, from: Data(#"{"title":"No id"}"#.utf8)))
    }

    func testSettersWriteServerShapes() {
        var b = Book(id: "a")
        b.seriesVolume = 3
        XCTAssertEqual(b["seriesVolume"], .int(3))
        b.seriesVolume = 1.5
        XCTAssertEqual(b["seriesVolume"], .double(1.5))
        b.status = .abandoned
        XCTAssertEqual(b["status"], .string("abandoned"))
        b.startedAt = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(b["startedAt"], .int(1_700_000_000_000))
        b.startedAt = nil
        XCTAssertNil(b["startedAt"])
        b.rating = 9
        XCTAssertEqual(b.rating, 5)
    }

    func testDiffAndApply() {
        var old = Book(id: "a")
        old.title = "Old"
        old["location"] = .string("Shelf")
        old["edition"] = .string("1st")
        var new = old
        new.title = "New"
        new["edition"] = nil
        new.notes = "Nice"
        let fields = new.diff(from: old)
        XCTAssertEqual(fields, ["title": .string("New"), "edition": .null, "notes": .string("Nice")])
        XCTAssertEqual(old.applying(fields), new)
        XCTAssertEqual(new.diff(from: new), [:])
        // The id is never part of a patch.
        var renamed = new
        renamed["id"] = .string("b")
        XCTAssertEqual(renamed.diff(from: new), [:])
    }

    func testListDecodesFloatCreatedAndEncodesInt() throws {
        let json = #"[{"id":"l1","name":"Physical","bookIds":["a","b"],"created":1781361945375.3171},{"id":"l2"}]"#
        let lists = try JSONDecoder().decode([BookList].self, from: Data(json.utf8))
        XCTAssertEqual(lists[0].name, "Physical")
        XCTAssertEqual(lists[0].bookIds, ["a", "b"])
        XCTAssertEqual(lists[1].name, "")
        XCTAssertEqual(lists[1].bookIds, [])
        let l = BookList(id: "n", name: "New", bookIds: [], created: 1_781_000_000_000)
        let text = String(decoding: try JSONEncoder().encode(l), as: UTF8.self)
        XCTAssertTrue(text.contains("1781000000000"), text)
        XCTAssertFalse(text.contains("1781000000000.0"), text)
    }

    func testISBNNormalisation() {
        XCTAssertEqual(ISBN.normalize(" 978-0-306-40615 7 "), "9780306406157")
        XCTAssertEqual(ISBN.normalize("0-8044-2957-x"), "080442957X")
        XCTAssertTrue(ISBN.isValid("9780306406157"))
        XCTAssertFalse(ISBN.isValid("9780306406158"))
        XCTAssertTrue(ISBN.isValid("0306406152"))
        XCTAssertTrue(ISBN.isValid("080442957X"))
        XCTAssertFalse(ISBN.isValid("12345"))
    }

    func testFillFromDraftKeepsExistingISBN() {
        var b = Book(id: "a")
        b.isbn = "111"
        b["location"] = .string("Desk")
        let d = BookDraft(title: "T", subtitle: "S", authors: ["A", "B"], publisher: "P", year: 2001, pages: 200,
                          language: "en", genre: "Fiction", synopsis: "Long", isbn: "9780000000002",
                          coverURL: "https://covers.example/x.jpg")
        b.fill(from: d)
        XCTAssertEqual(b.title, "T")
        XCTAssertEqual(b.authors, ["A", "B"])
        XCTAssertEqual(b.publishYear, 2001)
        XCTAssertEqual(b.pageCount, 200)
        XCTAssertEqual(b.isbn, "111")
        XCTAssertEqual(b.coverUrl, "https://covers.example/x.jpg")
        XCTAssertEqual(b.text("location"), "Desk")
        var empty = Book(id: "b")
        empty.fill(from: d)
        XCTAssertEqual(empty.isbn, "9780000000002")
    }
}
