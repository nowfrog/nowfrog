import XCTest
@testable import NowfrogCore

final class LocalFoldersTests: XCTestCase {
    func testEnsureCreatedMakesAllFolders() throws {
        let root = try makeTempDir(self)
        let folders = LocalFolders(documents: root.appendingPathComponent("Documents"),
                                   support: root.appendingPathComponent("Support"))
        try folders.ensureCreated()
        for f in UserFolder.allCases {
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: folders.url(f).path, isDirectory: &isDir), f.rawValue)
            XCTAssertTrue(isDir.boolValue, f.rawValue)
        }
        XCTAssertTrue(fileExists(folders.stateDirectory))
        XCTAssertEqual(folders.url(.voiceMemos).lastPathComponent, "Voice Memos")
        XCTAssertEqual(folders.stateDirectory.lastPathComponent, "nowfrog")
        // The TV Shows section keeps its activity log there (episodes watched, follows, lists).
        XCTAssertEqual(folders.url(.tvShows).lastPathComponent, "TV Shows")
    }

    func testDatedURLUsesCalendarTimeZone() throws {
        let root = try makeTempDir(self)
        let folders = LocalFolders(documents: root, support: root)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Rome")!
        let date = ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z")!
        let url = folders.datedURL(.journal, date: date, calendar: cal)
        XCTAssertTrue(url.path.replacingOccurrences(of: "\\", with: "/").hasSuffix("Journal/2027/01"), url.path)
    }
}
