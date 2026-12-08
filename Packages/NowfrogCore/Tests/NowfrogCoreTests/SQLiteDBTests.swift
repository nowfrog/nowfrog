import XCTest
@testable import NowfrogCore

final class SQLiteDBTests: XCTestCase {
    func db() throws -> SQLiteDB { try SQLiteDB(path: ":memory:") }

    func testRoundTripTypes() async throws {
        let d = try db()
        try await d.execute("CREATE TABLE t (i INTEGER, r REAL, s TEXT, b BLOB, n TEXT)")
        try await d.execute("INSERT INTO t VALUES (?, ?, ?, ?, ?)", [.int(42), .real(7.5), .text("ciao"), .blob(Data([1, 2])), .null])
        let rows = try await d.query("SELECT * FROM t")
        XCTAssertEqual(rows, [["i": .int(42), "r": .real(7.5), "s": .text("ciao"), "b": .blob(Data([1, 2])), "n": .null]])
    }

    func testUnicodeText() async throws {
        let d = try db()
        try await d.execute("CREATE TABLE t (s TEXT)")
        try await d.execute("INSERT INTO t VALUES (?)", [.text("città 🐸")])
        let rows = try await d.query("SELECT s FROM t WHERE s = ?", [.text("città 🐸")])
        XCTAssertEqual(rows.first?["s"], .text("città 🐸"))
    }

    func testTransactionRollsBackOnThrow() async throws {
        struct Boom: Error {}
        let d = try db()
        try await d.execute("CREATE TABLE t (i INTEGER)")
        do {
            try await d.transaction { db in
                try db.execute("INSERT INTO t VALUES (1)")
                throw Boom()
            }
            XCTFail("expected throw")
        } catch is Boom {}
        let rows = try await d.query("SELECT COUNT(*) AS c FROM t")
        XCTAssertEqual(rows.first?["c"], .int(0))
    }

    func testNestedTransactionRejected() async throws {
        let d = try db()
        do {
            try await d.transaction { db in
                try db.transaction { _ in }
            }
            XCTFail("expected throw")
        } catch let e as SQLiteError {
            XCTAssertEqual(e, .nested)
        }
    }

    func testUserVersion() async throws {
        let d = try db()
        let v0 = try await d.userVersion()
        XCTAssertEqual(v0, 0)
        try await d.setUserVersion(11)
        let v1 = try await d.userVersion()
        XCTAssertEqual(v1, 11)
    }

    func testForeignKeysOn() async throws {
        let d = try db()
        try await d.execute("CREATE TABLE p (id INTEGER PRIMARY KEY)")
        try await d.execute("CREATE TABLE c (pid INTEGER REFERENCES p(id))")
        do {
            try await d.execute("INSERT INTO c VALUES (99)")
            XCTFail("expected FK failure")
        } catch is SQLiteError {}
    }

    func testLastInsertRowID() async throws {
        let d = try db()
        try await d.execute("CREATE TABLE t (id INTEGER PRIMARY KEY AUTOINCREMENT, s TEXT)")
        try await d.execute("INSERT INTO t (s) VALUES ('a')")
        try await d.execute("INSERT INTO t (s) VALUES ('b')")
        let id = await d.lastInsertRowID
        XCTAssertEqual(id, 2)
    }
}
