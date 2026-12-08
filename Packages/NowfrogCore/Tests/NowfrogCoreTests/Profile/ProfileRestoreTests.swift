import XCTest
@testable import NowfrogCore

/// Restoring only the profile from the off-phone backup (first launch after a reinstall).
final class ProfileRestoreTests: XCTestCase {
    var server: FakeBackupServer!
    var docs: URL!
    var client: BackupClient!

    override func setUp() async throws {
        server = FakeBackupServer()
        docs = try makeTempDir(self)
        let monitor = ConnectionMonitor(store: JSONFileStore(directory: try makeTempDir(self)))
        let api = APIClient(baseURL: URL(string: "https://nf.example")!, auth: .bearer("t"), transport: server.transport)
        client = BackupClient(api: api, documents: docs, monitor: monitor)
    }

    func gets() -> [String] {
        server.transport.requests.filter { $0.method == "GET" }.map(\.url.absoluteString)
    }

    func testDownloadsOnlyTheRequestedFile() async throws {
        server.put("Profile/profile.json", Data(#"{"x":1}"#.utf8))
        server.put("Journal/2026/12/a.md", Data("hello".utf8))
        let written = try await client.restoreFile(ProfileStore.relativePath, into: docs)
        XCTAssertTrue(written)
        XCTAssertEqual(try Data(contentsOf: docs.appendingPathComponent("Profile/profile.json")), Data(#"{"x":1}"#.utf8))
        XCTAssertFalse(fileExists(docs.appendingPathComponent("Journal/2026/12/a.md")))
        XCTAssertEqual(gets(), ["https://nf.example/backup/manifest", "https://nf.example/backup/files/Profile/profile.json"])
    }

    func testMissingRemotelyWritesNothing() async throws {
        server.put("Journal/2026/12/a.md", Data("hello".utf8))
        let written = try await client.restoreFile(ProfileStore.relativePath, into: docs)
        XCTAssertFalse(written)
        XCTAssertFalse(fileExists(docs.appendingPathComponent("Profile")))
        XCTAssertEqual(gets(), ["https://nf.example/backup/manifest"])
    }

    func testExistingLocalFileIsNeverOverwritten() async throws {
        server.put("Profile/profile.json", Data("remote".utf8))
        let url = docs.appendingPathComponent("Profile/profile.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("local".utf8).write(to: url)
        let written = try await client.restoreFile(ProfileStore.relativePath, into: docs)
        XCTAssertFalse(written)
        XCTAssertEqual(try Data(contentsOf: url), Data("local".utf8))
    }

    func testRejectsUnsafePaths() async throws {
        server.put("../evil.json", Data("x".utf8))
        let written = try await client.restoreFile("../evil.json", into: docs)
        XCTAssertFalse(written)
    }

    func testRestoredProfileLoads() async throws {
        let source = try makeTempDir(self)
        let sourceFolders = LocalFolders(documents: source, support: source)
        let created = ISO8601DateFormatter().date(from: "2026-12-08T09:00:00Z")!
        let p = Profile(birth: created, birthTimeKnown: false, timeZoneId: "Europe/Rome", sex: .unspecified, createdAt: created)
        try ProfileStore(folders: sourceFolders).save(p)
        server.put(ProfileStore.relativePath, try Data(contentsOf: ProfileStore(folders: sourceFolders).fileURL))
        _ = try await client.restoreFile(ProfileStore.relativePath, into: docs)
        XCTAssertEqual(try ProfileStore(folders: LocalFolders(documents: docs, support: docs)).load(), p)
    }
}
