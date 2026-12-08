import Foundation
import XCTest
@testable import NowfrogCore

private final class FileBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private(set) var writes = 0
    init(_ data: Data? = nil) { self.data = data }
    func read() -> Data? { lock.withLock { data } }
    func write(_ d: Data) { lock.withLock { data = d; writes += 1 } }
}

private actor SnapshotBox {
    var value: LibrarySnapshot
    init(_ v: LibrarySnapshot) { value = v }
    func set(_ v: LibrarySnapshot) { value = v }
}

private func library(following names: [String]) -> LibrarySnapshot {
    var s = LibrarySnapshot()
    s.followedArtists = names.enumerated().map { ArtistEntry(id: "UC\($0.offset)", name: $0.element, followedAt: Int64($0.offset)) }
    return s
}

final class LibraryAutoBackupTests: XCTestCase {
    private func make(_ snap: SnapshotBox, _ file: FileBox) -> LibraryAutoBackup {
        LibraryAutoBackup(snapshot: { await snap.value }, write: { file.write($0) },
                          now: { Date(timeIntervalSince1970: 1_765_000_000) })
    }

    func testWritesTheLibraryInSpotifrogFormat() async throws {
        let snap = SnapshotBox(library(following: ["Daft Punk"])), file = FileBox()
        let outcome = try await make(snap, file).save()
        XCTAssertEqual(outcome, .written)
        guard case .success(let parsed) = SpotifrogBackup.parse(try XCTUnwrap(file.read())) else { return XCTFail("unreadable") }
        XCTAssertEqual(parsed.followedArtists.map(\.name), ["Daft Punk"])
    }

    func testAnEmptyLibraryNeverOverwritesTheFile() async throws {
        let old = Data("previous".utf8)
        let snap = SnapshotBox(LibrarySnapshot()), file = FileBox(old)
        let outcome = try await make(snap, file).save()
        XCTAssertEqual(outcome, .skippedEmpty)
        XCTAssertEqual(file.read(), old)
    }

    func testAnUnchangedLibraryIsNotWrittenAgainButAChangeIs() async throws {
        let snap = SnapshotBox(library(following: ["A"])), file = FileBox()
        let backup = make(snap, file)
        _ = try await backup.save()
        let second = try await backup.save()
        XCTAssertEqual(second, .unchanged)
        XCTAssertEqual(file.writes, 1)
        await snap.set(library(following: ["A", "B"]))
        let third = try await backup.save()
        XCTAssertEqual(third, .written)
        XCTAssertEqual(file.writes, 2)
    }

    func testRestoreCandidateOnlyForAnEmptyLibraryAndAReadableNonEmptyFile() {
        let file = SpotifrogBackup.serialize(library(following: ["A"]), createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(LibraryAutoBackup.restoreCandidate(libraryIsEmpty: true, file: file)?.followedArtists.count, 1)
        XCTAssertNil(LibraryAutoBackup.restoreCandidate(libraryIsEmpty: false, file: file))
        XCTAssertNil(LibraryAutoBackup.restoreCandidate(libraryIsEmpty: true, file: nil))
        XCTAssertNil(LibraryAutoBackup.restoreCandidate(libraryIsEmpty: true, file: Data("{".utf8)))
        let empty = SpotifrogBackup.serialize(LibrarySnapshot(), createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertNil(LibraryAutoBackup.restoreCandidate(libraryIsEmpty: true, file: empty))
    }
}
