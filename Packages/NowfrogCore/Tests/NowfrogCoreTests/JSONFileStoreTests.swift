import XCTest
@testable import NowfrogCore

final class JSONFileStoreTests: XCTestCase {
    func testRoundTrip() throws {
        let store = JSONFileStore(directory: try makeTempDir(self))
        try store.write(["a": 1], name: "x")
        XCTAssertEqual(try store.read([String: Int].self, name: "x"), ["a": 1])
    }

    func testMissingFileReturnsNil() throws {
        let store = JSONFileStore(directory: try makeTempDir(self))
        XCTAssertNil(try store.read([String: Int].self, name: "nope"))
    }

    func testWriteIsAtomic() throws {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        try store.write(["a": 1], name: "x")
        try store.write(["a": 2], name: "x")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names, ["x.json"])
        XCTAssertEqual(try store.read([String: Int].self, name: "x"), ["a": 2])
    }

    func testCorruptFileIsMovedAside() throws {
        let dir = try makeTempDir(self)
        let store = JSONFileStore(directory: dir)
        let original = Data(#"{"a": 1"#.utf8)
        try original.write(to: dir.appendingPathComponent("x.json"))
        XCTAssertThrowsError(try store.read([String: Int].self, name: "x")) { error in
            guard case JSONFileError.corrupt(let movedTo) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(movedTo.lastPathComponent.hasPrefix("x.json.corrupt-"), movedTo.lastPathComponent)
            XCTAssertEqual(try? Data(contentsOf: movedTo), original)
        }
        XCTAssertFalse(fileExists(dir.appendingPathComponent("x.json")))
    }
}
