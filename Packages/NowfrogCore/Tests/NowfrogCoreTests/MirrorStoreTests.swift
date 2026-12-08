import XCTest
@testable import NowfrogCore

final class MirrorStoreTests: XCTestCase {
    struct Game: Codable, Equatable, Sendable { let id: Int; let title: String }

    func testRoundTripAndSavedAt() async throws {
        let m = MirrorStore(store: JSONFileStore(directory: try makeTempDir(self)))
        let none = await m.savedAt(service: .halffrog, collection: "games")
        XCTAssertNil(none)
        try await m.save([Game(id: 1, title: "Hades II")], service: .halffrog, collection: "games")
        let loaded = await m.load([Game].self, service: .halffrog, collection: "games")
        XCTAssertEqual(loaded, [Game(id: 1, title: "Hades II")])
        let saved = await m.savedAt(service: .halffrog, collection: "games")
        XCTAssertNotNil(saved)
    }

    func testMissingIsEmpty() async throws {
        let m = MirrorStore(store: JSONFileStore(directory: try makeTempDir(self)))
        let loaded = await m.load([Game].self, service: .tvfrog, collection: "shows")
        XCTAssertEqual(loaded, [])
    }

    func testCorruptIsEmptyAndMovedAside() async throws {
        let dir = try makeTempDir(self)
        try Data("{oops".utf8).write(to: dir.appendingPathComponent("mirror-bookfrog-books.json"))
        let m = MirrorStore(store: JSONFileStore(directory: dir))
        let loaded = await m.load([Game].self, service: .bookfrog, collection: "books")
        XCTAssertEqual(loaded, [])
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("mirror-bookfrog-books.json.corrupt-") }, "\(names)")
    }
}
