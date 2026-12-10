import XCTest
@testable import NowfrogCore

final class BookQueryTests: XCTestCase {
    private typealias F = BookFixtures

    private var library: [Book] {
        var dune = F.book("1", "Dune", authors: ["Frank Herbert"], status: .read, pages: 600, year: 1965, rating: 5, added: 3)
        dune.isbn = "978-0-441-17271-9"
        dune.publisher = "Ace"
        var emma = F.book("2", "Émile", authors: ["Jean-Jacques Rousseau"], status: .reading, pages: 500, year: 1762, rating: 3, added: 1)
        emma.favorite = true
        var zero = F.book("3", "zebra", authors: [], status: .notStarted, pages: 0, year: 0, rating: 0)
        zero.wishlist = true
        let quit = F.book("4", "Abandoned one", authors: ["Zed"], status: .abandoned, pages: 120, year: 2000, rating: 1, added: 2)
        return [dune, emma, zero, quit]
    }

    func testFilters() {
        XCTAssertEqual(BookQuery.filter(library, .all).map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(BookQuery.filter(library, .reading).map(\.id), ["2"])
        XCTAssertEqual(BookQuery.filter(library, .read).map(\.id), ["1"])
        XCTAssertEqual(BookQuery.filter(library, .unread).map(\.id), ["3"])
        XCTAssertEqual(BookQuery.filter(library, .abandoned).map(\.id), ["4"])
        XCTAssertEqual(BookQuery.filter(library, .favorites).map(\.id), ["2"])
        XCTAssertEqual(BookQuery.filter(library, .wishlist).map(\.id), ["3"])
    }

    func testSearchMatchesTitleAuthorPublisherAndISBNIgnoringCaseAccentsAndDashes() {
        XCTAssertEqual(BookQuery.search(library, "dune").map(\.id), ["1"])
        XCTAssertEqual(BookQuery.search(library, "emile").map(\.id), ["2"])
        XCTAssertEqual(BookQuery.search(library, "ROUSSEAU").map(\.id), ["2"])
        XCTAssertEqual(BookQuery.search(library, "ace").map(\.id), ["1"])
        XCTAssertEqual(BookQuery.search(library, "9780441").map(\.id), ["1"])
        XCTAssertEqual(BookQuery.search(library, "978-0-441").map(\.id), ["1"])
        XCTAssertEqual(BookQuery.search(library, "  ").count, 4)
    }

    func testSorts() {
        XCTAssertEqual(BookQuery.sort(library, .title).map(\.id), ["4", "1", "2", "3"])
        // Books without an author go last.
        XCTAssertEqual(BookQuery.sort(library, .author).map(\.id), ["1", "2", "4", "3"])
        XCTAssertEqual(BookQuery.sort(library, .year).map(\.id), ["4", "1", "2", "3"])
        XCTAssertEqual(BookQuery.sort(library, .rating).map(\.id), ["1", "2", "4", "3"])
        XCTAssertEqual(BookQuery.sort(library, .recent).map(\.id), ["1", "4", "2", "3"])
        XCTAssertEqual(BookSort.title.next, .author)
        XCTAssertEqual(BookSort.recent.next, .finished)
        XCTAssertEqual(BookSort.finished.next, .title)
    }

    func testSortByDateFinishedPutsTheLatestReadFirstAndUnreadLast() {
        func book(_ id: String, _ title: String, finished: String?) -> Book {
            var b = try! Book(raw: ["id": .string(id), "title": .string(title)])
            if let finished { b.finishedAt = ISO8601DateFormatter().date(from: finished) }
            return b
        }
        let books = [book("a", "Alpha", finished: nil),
                     book("b", "Beta", finished: "2025-03-01T10:00:00Z"),
                     book("c", "Gamma", finished: "2026-11-20T10:00:00Z"),
                     book("d", "Delta", finished: nil)]
        XCTAssertEqual(BookQuery.sort(books, .finished).map(\.id), ["c", "b", "a", "d"])
        XCTAssertEqual(BookSort.finished.label, "Date Read")
    }

    func testStatsAreOnTheWholeLibrary() {
        let s = LibraryStats(books: library)
        XCTAssertEqual(s.total, 4)
        XCTAssertEqual(s.read, 1)
        XCTAssertEqual(s.reading, 1)
        XCTAssertEqual(s.pages, 1220)
        XCTAssertEqual(s.pagesLabel, "1.2k")
        XCTAssertEqual(LibraryStats(books: []).pagesLabel, "0")
        XCTAssertEqual(LibraryStats(books: [F.book("x", "x", pages: 999)]).pagesLabel, "999")
    }

    func testResultsCombineFilterSearchAndSort() {
        let r = BookQuery.results(library, filter: .all, search: "e", sort: .rating)
        XCTAssertEqual(r.map(\.id), ["1", "2", "4", "3"])
    }
}

final class BookLookupTests: XCTestCase {
    func testGoogleItems() throws {
        let json = """
        {"source":"google","items":[{"volumeInfo":{"title":"Dune","subtitle":"Deluxe","authors":["Frank Herbert"],
          "publisher":"Ace","publishedDate":"2005-08-02","pageCount":617,"language":"en","categories":["Fiction","Classics"],
          "description":"Desert planet","industryIdentifiers":[{"type":"ISBN_10","identifier":"0441013597"},
          {"type":"ISBN_13","identifier":"9780441013593"}],"imageLinks":{"thumbnail":"http://books.google.com/x?id=1&zoom=1"}}},
          {"volumeInfo":{"title":"Dune Messiah"}}]}
        """
        let drafts = try BookLookup.parse(Data(json.utf8))
        XCTAssertEqual(drafts.count, 2)
        let d = drafts[0]
        XCTAssertEqual(d.title, "Dune")
        XCTAssertEqual(d.subtitle, "Deluxe")
        XCTAssertEqual(d.authors, ["Frank Herbert"])
        XCTAssertEqual(d.year, 2005)
        XCTAssertEqual(d.pages, 617)
        XCTAssertEqual(d.genre, "Fiction, Classics")
        XCTAssertEqual(d.isbn, "9780441013593")
        XCTAssertEqual(d.coverURL, "https://books.google.com/x?id=1&zoom=1")
        XCTAssertEqual(drafts[1].title, "Dune Messiah")
        XCTAssertNil(drafts[1].year)
    }

    func testOpenLibraryBook() throws {
        let json = """
        {"source":"openlibrary","book":{"title":"Il nome della rosa","subtitle":"","authors":["Umberto Eco"],
         "publishers":["Bompiani","Other"],"publish_date":"May 1980","pages":503,"cover":"https://covers.openlibrary.org/b/id/1-L.jpg"}}
        """
        let drafts = try BookLookup.parse(Data(json.utf8))
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts[0].publisher, "Bompiani, Other")
        XCTAssertEqual(drafts[0].year, 1980)
        XCTAssertEqual(drafts[0].pages, 503)
        XCTAssertEqual(drafts[0].coverURL, "https://covers.openlibrary.org/b/id/1-L.jpg")
    }

    func testNoneIsEmpty() throws {
        XCTAssertEqual(try BookLookup.parse(Data(#"{"source":"none","error":"Book not found"}"#.utf8)), [])
    }

    func testOpenLibraryCoverSearch() throws {
        let url = OpenLibraryCovers.searchURL(title: "Il nome della rosa", author: "Eco")
        XCTAssertEqual(url.host, "openlibrary.org")
        XCTAssertTrue(url.absoluteString.contains("q=Il%20nome%20della%20rosa%20Eco"), url.absoluteString)
        let json = #"{"docs":[{"title":"a"},{"cover_i":12},{"cover_i":34},{"cover_i":12}]}"#
        XCTAssertEqual(try OpenLibraryCovers.parseSearch(Data(json.utf8)).map(\.absoluteString),
                       ["https://covers.openlibrary.org/b/id/12-L.jpg", "https://covers.openlibrary.org/b/id/34-L.jpg"])
        XCTAssertEqual(OpenLibraryCovers.isbnURL("978-0-306-40615-7")?.absoluteString,
                       "https://covers.openlibrary.org/b/isbn/9780306406157-L.jpg?default=false")
        XCTAssertNil(OpenLibraryCovers.isbnURL(""))
    }
}
