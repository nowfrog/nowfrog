import XCTest
@testable import NowfrogCore

final class BookExportTests: XCTestCase {
    private typealias F = BookFixtures

    func testCSVMatchesTheWebExport() {
        var b = F.book("a", "Say \"hi\"", authors: ["A", "B"], status: .read, pages: 10, year: 2001, rating: 4)
        b.tags = ["x", "y"]
        b.seriesVolume = 2
        let csv = BookExport.csv([b])
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}Title,Authors,ISBN,Publisher,Year,Pages,Rating,Status,Format,Category,Tags,Genre,Language,Series,Volume,Notes\n"))
        let row = csv.split(separator: "\n").last.map(String.init)
        XCTAssertEqual(row, #""Say ""hi""","A; B","","","2001","10","4","read","","","x; y","","","","2","""#)
        // Zeros are written empty, like the web app's `String(v || '')`.
        let zero = BookExport.csv([F.book("z", "Z")]).split(separator: "\n").last.map(String.init)
        XCTAssertEqual(zero, #""Z","","","","","","","not-started","","","","","","","","""#)
    }

    func testExportJSONShape() throws {
        let data = try BookExport.exportJSON(books: [F.book("a", "A")], lists: [BookList(id: "l", name: "L", bookIds: ["a"], created: 1)],
                                             date: Date(timeIntervalSince1970: 0))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["version"] as? Int, 1)
        XCTAssertEqual(obj["source"] as? String, "BookFrog")
        XCTAssertEqual(obj["exportDate"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertEqual((obj["books"] as? [Any])?.count, 1)
        XCTAssertEqual((obj["lists"] as? [Any])?.count, 1)
    }

    func testImportAcceptsObjectOrArrayAndFillsIds() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let obj = #"{"version":1,"source":"BookBuddy","books":[{"id":"x","title":"X","coverData":"data:image/jpeg;base64,AA=="},{"title":"No id"}],"lists":[{"id":"l","name":"L","bookIds":["x"]}]}"#
        let a = try BookImport.parse(Data(obj.utf8), now: now)
        XCTAssertEqual(a.books.count, 2)
        XCTAssertEqual(a.books[0].id, "x")
        XCTAssertEqual(a.books[0]["coverData"], .string("data:image/jpeg;base64,AA=="))
        XCTAssertFalse(a.books[1].id.isEmpty)
        XCTAssertEqual(a.books[1].id, a.books[1].id.lowercased())
        XCTAssertEqual(a.books[1].added, now)
        XCTAssertEqual(a.lists?.map(\.name), ["L"])
        let arr = try BookImport.parse(Data(#"[{"id":"y","title":"Y"}]"#.utf8), now: now)
        XCTAssertEqual(arr.books.map(\.id), ["y"])
        XCTAssertNil(arr.lists)
        XCTAssertThrowsError(try BookImport.parse(Data(#"{"nope":1}"#.utf8), now: now))
    }

    func testZipBackupRoundTrip() throws {
        let books = [F.book("a", "A")]
        var withCover = books[0]
        withCover.cover = "cover_a.jpg"
        let zip = try BookExport.zipBackup(books: [withCover], lists: [BookList(id: "l", name: "L", bookIds: ["a"], created: 1)],
                                           covers: ["cover_a.jpg": Data([9, 9, 9])], date: Date(timeIntervalSince1970: 0))
        let entries = try StoredZip.read(zip, inflate: nil)
        XCTAssertEqual(entries.map(\.name).sorted(), ["bookfrog-data.json", "covers/cover_a.jpg", "lists.json"])
        let backup = try BookImport.parseZip(zip, inflate: nil, now: Date())
        XCTAssertEqual(backup.books.map(\.id), ["a"])
        XCTAssertEqual(backup.lists?.map(\.id), ["l"])
        XCTAssertEqual(backup.covers["cover_a.jpg"], Data([9, 9, 9]))
    }

    func testZipFormat() throws {
        let zip = StoredZip.write([StoredZip.Entry(name: "hello.txt", data: Data("hello".utf8))])
        XCTAssertEqual(Array(zip.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertEqual(StoredZip.crc32(Data("hello".utf8)), 0x3610A686)
        XCTAssertEqual(try StoredZip.read(zip, inflate: nil).first?.data, Data("hello".utf8))
        XCTAssertThrowsError(try StoredZip.read(Data("not a zip".utf8), inflate: nil))
    }

    func testDeflatedEntriesUseTheInflater() throws {
        // A minimal zip with one deflated entry "a.txt"; the inflater is a stand-in.
        var zip = StoredZip.write([StoredZip.Entry(name: "a.txt", data: Data("xyz".utf8))])
        // Patch the method fields (local header offset 8, central header offset found by signature) to 8 = deflate.
        zip[8] = 8
        if let c = zip.firstRange(of: Data([0x50, 0x4B, 0x01, 0x02])) { zip[c.lowerBound + 10] = 8 }
        let entries = try StoredZip.read(zip, inflate: { _, _ in Data("inflated".utf8) })
        XCTAssertEqual(entries.first?.data, Data("inflated".utf8))
        XCTAssertThrowsError(try StoredZip.read(zip, inflate: nil))
    }
}
