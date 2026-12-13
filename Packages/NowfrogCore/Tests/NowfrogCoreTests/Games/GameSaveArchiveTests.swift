import XCTest
@testable import NowfrogCore

final class GameSaveArchiveTests: XCTestCase {
    func testAZipGoesUpAsItIs() throws {
        let zip = StoredZip.write([StoredZip.Entry(name: "Pokemon.sav", data: Data([1, 2, 3]))])
        XCTAssertTrue(GameSaveArchive.isZip(zip))
        XCTAssertEqual(try GameSaveArchive.zip(zip, filename: "whatever.zip"), zip)
        let empty = StoredZip.write([])
        XCTAssertTrue(GameSaveArchive.isZip(empty), "an empty archive starts with its end record")
    }

    func testAnyOtherFileIsWrappedUnderItsOwnName() throws {
        let raw = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x01])
        for name in ["Pokemon Emerald.sav", "zelda.srm", "game.state", "slot.dat", "backup.7z"] {
            let out = try GameSaveArchive.zip(raw, filename: name)
            XCTAssertTrue(GameSaveArchive.isZip(out))
            let entries = try StoredZip.read(out, inflate: nil)
            XCTAssertEqual(entries, [StoredZip.Entry(name: name, data: raw)], name)
        }
        let nested = try StoredZip.read(try GameSaveArchive.zip(raw, filename: "Saves/GBA/x.sav"), inflate: nil)
        XCTAssertEqual(nested.first?.name, "x.sav", "folders are dropped")
        let unnamed = try StoredZip.read(try GameSaveArchive.zip(raw, filename: "  "), inflate: nil)
        XCTAssertEqual(unnamed.first?.name, "save.dat")
    }

    func testNotZipLookalikes() {
        XCTAssertFalse(GameSaveArchive.isZip(Data("PK".utf8)))
        XCTAssertFalse(GameSaveArchive.isZip(Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])), "7z is not a zip")
    }

    func testEmptyIsRefused() {
        XCTAssertThrowsError(try GameSaveArchive.zip(Data(), filename: "a.sav")) { error in
            XCTAssertEqual(error as? GameSaveArchive.ArchiveError, .empty)
        }
    }
}
